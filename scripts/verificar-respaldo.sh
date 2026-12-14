#!/usr/bin/env bash
# Verifica un respaldo cifrado de GAMEA PKI sin dejar plaintext en disco.
# - Descifra en /dev/shm (tmpfs) y valida el contenido esperado.
# - Rechaza respaldos que contengan root_ca_key.
# - Valida el pg_dump con pg_restore -l.
# - Con --restore-test, restaura en un PostgreSQL 16 temporal y cuenta provisioners.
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
echo "OK: contenido esperado y sin root_ca_key."

tar -C "${WORK}" -xzf "${WORK}/backup.tar.gz" stepca.dump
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
  echo "OK: restauración temporal completada; provisioners=${COUNT}."
fi

echo "==> Verificación completada: ${BACKUP}"
