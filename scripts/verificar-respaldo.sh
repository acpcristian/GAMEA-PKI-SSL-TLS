#!/usr/bin/env bash
# Verifica un respaldo cifrado de GAMEA PKI sin dejar plaintext en disco.
# - Descifra en /dev/shm (tmpfs) y valida el contenido esperado.
# - Rechaza respaldos que contengan root_ca_key.
# - Valida el pg_dump con pg_restore -l.
# - Si incluye admin-data/, verifica la base SQLite de solicitudes y la
#   presencia de los archivos de estado del panel (hosts, CSRF, auditoría).
# - Con --restore-test, restaura en un PostgreSQL 16 temporal y cuenta provisioners
#   y filas de authority_policies (política de emisión en PostgreSQL).
#
# Uso:
#   BACKUP_PASSPHRASE_FILE=/ruta/pass ./scripts/verificar-respaldo.sh <respaldo.tar.gz.gpg> [--restore-test]
#   ./scripts/verificar-respaldo.sh <respaldo.tar.gz.gpg>   # pide la passphrase
set -euo pipefail
umask 077

BACKUP="${1:-}"
RESTORE_TEST=0
if [[ "${2:-}" == "--restore-test" ]]; then
  RESTORE_TEST=1
fi

if [[ -z "${BACKUP}" || ! -f "${BACKUP}" ]]; then
  echo "Uso: $0 <respaldo.tar.gz.gpg> [--restore-test]" >&2
  exit 1
fi

PASS_TMP=""
if [[ -z "${BACKUP_PASSPHRASE_FILE:-}" ]]; then
  PASS_TMP=$(mktemp)
  read -rsp 'Passphrase del respaldo: ' PW
  echo
  printf '%s' "${PW}" > "${PASS_TMP}"
  unset PW
  BACKUP_PASSPHRASE_FILE="${PASS_TMP}"
fi

if [[ ! -r "${BACKUP_PASSPHRASE_FILE}" ]]; then
  echo "ERROR: no se puede leer BACKUP_PASSPHRASE_FILE=${BACKUP_PASSPHRASE_FILE}" >&2
  exit 1
fi

WORK=$(mktemp -d /dev/shm/gamea-verify.XXXXXX 2>/dev/null || mktemp -d)
TEST_CONT=""

cleanup() {
  rm -rf "${WORK}"
  if [[ -n "${PASS_TMP}" ]]; then
    shred -u "${PASS_TMP}" 2>/dev/null || rm -f "${PASS_TMP}"
  fi
  if [[ -n "${TEST_CONT}" ]]; then
    docker rm -f "${TEST_CONT}" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

echo "==> Descifrando en ${WORK}"
gpg --batch --yes --pinentry-mode loopback --passphrase-file "${BACKUP_PASSPHRASE_FILE}" \
  -o "${WORK}/backup.tar.gz" -d "${BACKUP}"

echo "==> Validando contenido"
tar -tzf "${WORK}/backup.tar.gz" > "${WORK}/list.txt"
grep -q '^step/config/ca.json$' "${WORK}/list.txt" || { echo "ERROR: falta step/config/ca.json" >&2; exit 1; }
grep -q '^step/secrets/password$' "${WORK}/list.txt" || { echo "ERROR: falta step/secrets/password" >&2; exit 1; }
grep -q '^step/secrets/intermediate_ca_key$' "${WORK}/list.txt" || { echo "ERROR: falta step/secrets/intermediate_ca_key" >&2; exit 1; }
grep -q '^stepca.dump$' "${WORK}/list.txt" || { echo "ERROR: falta stepca.dump" >&2; exit 1; }
if grep -q 'step/secrets/root_ca_key' "${WORK}/list.txt"; then
  echo "ERROR: el respaldo contiene root_ca_key; no es un respaldo operativo válido." >&2
  exit 1
fi
if grep -q '^authelia/' "${WORK}/list.txt"; then
  for f in authelia/configuration.yml authelia/users.yml \
           authelia/secrets/storage_encryption_key authelia/db.sqlite3; do
    if ! grep -qx "${f}" "${WORK}/list.txt"; then
      echo "ERROR: el respaldo incluye authelia/ pero falta ${f}." >&2
      exit 1
    fi
  done
  if grep -qx 'authelia/db.sqlite3-wal' "${WORK}/list.txt"; then
    echo "OK: Authelia incluido (config, usuarios, secretos, base + WAL)."
  else
    echo "ADVERTENCIA: Authelia incluido sin db.sqlite3-wal; puede faltar el último estado (TOTP/sesiones)." >&2
  fi
fi
if grep -q '^admin-data/' "${WORK}/list.txt"; then
  state_found=0
  for f in admin-data/hosts-inventario.json admin-data/admin-requests.db \
           admin-data/.csrf_key admin-data/audit.log; do
    if grep -qx "${f}" "${WORK}/list.txt"; then
      state_found=1
    else
      echo "ADVERTENCIA: respaldo del panel sin ${f}; puede ser estado inicial o incompleto." >&2
    fi
  done
  if [[ "${state_found}" -ne 1 ]]; then
    echo "ERROR: admin-data incluido pero sin archivos de estado reconocibles." >&2
    exit 1
  fi
  if ! grep -qx 'host-config/admin-db.pass' "${WORK}/list.txt"; then
    echo "ADVERTENCIA: admin-data incluido sin host-config/admin-db.pass; el panel restaurado no podrá autenticarse en PostgreSQL." >&2
  fi
  if grep -qx 'admin-data/admin-requests.db' "${WORK}/list.txt"; then
    panel_db_paths=(admin-data/admin-requests.db)
    for suffix in -wal -shm; do
      if grep -qx "admin-data/admin-requests.db${suffix}" "${WORK}/list.txt"; then
        panel_db_paths+=("admin-data/admin-requests.db${suffix}")
      fi
    done
    tar -C "${WORK}" -xzf "${WORK}/backup.tar.gz" "${panel_db_paths[@]}"
    if command -v python3 >/dev/null 2>&1; then
      if python3 - "${WORK}/admin-data/admin-requests.db" <<'PY'
import sqlite3
import sys

con = sqlite3.connect(sys.argv[1])
try:
    integrity = con.execute('PRAGMA integrity_check').fetchone()[0]
    tables = {row[0] for row in con.execute(
        "SELECT name FROM sqlite_master WHERE type='table'"
    )}
finally:
    con.close()
if integrity != 'ok':
    raise SystemExit(f'integrity_check={integrity}')
if 'cert_requests' not in tables:
    raise SystemExit('falta tabla cert_requests')
PY
      then
        echo "OK: admin-requests.db íntegra (sqlite integrity_check=ok, tabla cert_requests)."
      else
        echo "ERROR: admin-requests.db no superó la verificación de integridad." >&2
        exit 1
      fi
    else
      echo "ADVERTENCIA: python3 no disponible; no se verificó admin-requests.db." >&2
    fi
  fi
  if grep -qx 'host-config/admin-db.pass' "${WORK}/list.txt"; then
    tar -C "${WORK}" -xzf "${WORK}/backup.tar.gz" host-config/admin-db.pass
    if [[ ! -s "${WORK}/host-config/admin-db.pass" ]]; then
      echo "ERROR: host-config/admin-db.pass está vacío en el respaldo." >&2
      exit 1
    fi
    rm -f "${WORK}/host-config/admin-db.pass"
    echo "OK: secreto del panel presente en host-config/."
  fi
  echo "OK: estado del panel administrativo incluido (pki-admin-data)."
fi
echo "OK: contenido esperado y sin root_ca_key."

tar -C "${WORK}" -xzf "${WORK}/backup.tar.gz" stepca.dump step/config/ca.json
if command -v python3 >/dev/null 2>&1; then
  CRL_INFO=$(python3 - "${WORK}/step/config/ca.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
crl = cfg.get("crl") or {}
authority = cfg.get("authority") or {}
enabled = "true" if crl.get("enabled") else "false"
on_revoke = "true" if crl.get("generateOnRevoke") else "false"
idp = crl.get("idpURL") or "<none>"
admin = "true" if authority.get("enableAdmin") else "false"
print(f"crl.enabled={enabled} crl.generateOnRevoke={on_revoke} crl.idpURL={idp} authority.enableAdmin={admin}")
PY
)
  echo "OK: ca.json ${CRL_INFO}."
  if [[ "${CRL_INFO}" != *"crl.enabled=true"* ]]; then
    echo "ADVERTENCIA: el respaldo no tiene CRL habilitada en ca.json." >&2
  fi
else
  echo "ADVERTENCIA: python3 no disponible; no se inspeccionó ca.json (CRL/admin)." >&2
fi
DB_CONT=$(docker ps --filter 'name=gamea-step-db' --format '{{.Names}}' | head -n1)
if [[ -z "${DB_CONT}" ]]; then
  echo "ERROR: no se encontró el contenedor gamea-step-db." >&2
  exit 1
fi
docker exec -i "${DB_CONT}" pg_restore -l < "${WORK}/stepca.dump" > "${WORK}/toc.txt"
echo "OK: pg_restore -l ($(wc -l < "${WORK}/toc.txt") líneas)."

if [[ "${RESTORE_TEST}" -eq 1 ]]; then
  echo "==> Prueba de restauración en PostgreSQL temporal"
  TEST_CONT="gamea-pki-restore-test-$$"
  TMP_PW=$(openssl rand -hex 16)
  docker run -d --rm --name "${TEST_CONT}" \
    -e POSTGRES_USER=stepca -e POSTGRES_PASSWORD="${TMP_PW}" -e POSTGRES_DB=stepca \
    --tmpfs /var/lib/postgresql/data \
    postgres:16-alpine >/dev/null

  READY=0
  for _ in $(seq 1 45); do
    if docker exec "${TEST_CONT}" psql -U stepca -d stepca -tAc 'SELECT 1' >/dev/null 2>&1; then
      sleep 3
      if docker exec "${TEST_CONT}" psql -U stepca -d stepca -tAc 'SELECT 1' >/dev/null 2>&1; then
        READY=1
        break
      fi
    fi
    sleep 2
  done
  if [[ "${READY}" -ne 1 ]]; then
    echo "ERROR: PostgreSQL temporal no respondió de forma estable." >&2
    exit 1
  fi

  docker cp "${WORK}/stepca.dump" "${TEST_CONT}:/tmp/stepca.dump" >/dev/null
  docker exec "${TEST_CONT}" pg_restore -U stepca -d stepca --no-owner --no-privileges /tmp/stepca.dump
  COUNT=$(docker exec "${TEST_CONT}" psql -U stepca -d stepca -tAc 'SELECT count(*) FROM provisioners;')
  POLICY_COUNT=$(docker exec "${TEST_CONT}" psql -U stepca -d stepca -tAc 'SELECT count(*) FROM authority_policies;' 2>/dev/null || echo 'n/a')
  echo "OK: restauración temporal completada; provisioners=${COUNT}; authority_policies=${POLICY_COUNT}."
fi

echo "==> Verificación completada: ${BACKUP}"
