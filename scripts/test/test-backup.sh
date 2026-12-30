#!/usr/bin/env bash
# Pruebas aisladas de scripts/backup.sh y scripts/verificar-respaldo.sh.
# Usa un docker y un gpg simulados; no requiere root, Docker, CA ni respaldos
# reales. Valida que el estado del panel (pki-admin-data) y su secreto entren
# al respaldo cifrado y que la verificación detecte una base SQLite corrupta.
# Uso: bash scripts/test/test-backup.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP="${SCRIPT_DIR}/../backup.sh"
VERIFY="${SCRIPT_DIR}/../verificar-respaldo.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL: $1"; }

FIX="${WORK}/fixtures"
BIN="${FIX}/bin"
mkdir -p "${FIX}/step/config" "${FIX}/step/secrets" \
         "${FIX}/admin-data" "${FIX}/authelia/secrets" \
         "${FIX}/etc-gamea-pki" "${BIN}"

# Fixtures de CA, Authelia, panel y configuración del host.
printf '{"crl":{"enabled":true,"generateOnRevoke":true,"idpURL":"https://ssl.ca.elalto.gob.bo:9000/1.0/crl"},"authority":{"enableAdmin":true}}\n' \
  > "${FIX}/step/config/ca.json"
printf 'fixture-password\n' > "${FIX}/step/secrets/password"
printf 'fixture-intermediate-key\n' > "${FIX}/step/secrets/intermediate_ca_key"
printf 'PGDMP-fake-dump\n' > "${FIX}/stepca.dump"

printf 'server: {}\n' > "${FIX}/authelia/configuration.yml"
printf 'users: {}\n' > "${FIX}/authelia/users.yml"
printf 'TZ=UTC\n' > "${FIX}/authelia/.env"
printf 'fixture-storage-key\n' > "${FIX}/authelia/secrets/storage_encryption_key"
printf 'sqlite-placeholder\n' > "${FIX}/authelia/db.sqlite3"

printf '{"hosts":[{"id":"srv-sslpanel","fqdn":"ssl.ca.elalto.gob.bo"}]}\n' \
  > "${FIX}/admin-data/hosts-inventario.json"
printf 'fixture-csrf-key-0123456789abcdef\n' > "${FIX}/admin-data/.csrf_key"
printf '{"timestamp":"2026-12-29T00:00:00Z","action":"PANEL_VIEW"}\n' \
  > "${FIX}/admin-data/audit.log"
printf 'fixture-admin-db-pass\n' > "${FIX}/etc-gamea-pki/admin-db.pass"
printf '%s\n' '-----BEGIN CERTIFICATE-----' 'fixture' '-----END CERTIFICATE-----' \
  > "${FIX}/etc-gamea-pki/root_ca.crt"

# Python disponible (en Git Bash de Windows puede faltar el alias python3).
PYTHON_BIN="$(command -v python3 || true)"
if [[ -z "${PYTHON_BIN}" ]] || ! "${PYTHON_BIN}" -c 'import sqlite3' >/dev/null 2>&1; then
  PYTHON_BIN="$(command -v python)"
fi
"${PYTHON_BIN}" - "${FIX}/admin-data/admin-requests.db" <<'PY'
import sqlite3
import sys

con = sqlite3.connect(sys.argv[1])
con.execute('''CREATE TABLE cert_requests (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    fqdn TEXT NOT NULL,
    csr TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'pending'
)''')
con.execute("INSERT INTO cert_requests (fqdn) VALUES ('srv-sslpanel.elalto.gob.bo')")
con.commit()
con.close()
PY
if ! command -v python3 >/dev/null 2>&1 || ! python3 -c 'import sqlite3' >/dev/null 2>&1; then
  cat > "${BIN}/python3" <<EOF
#!/usr/bin/env bash
exec "${PYTHON_BIN}" "\$@"
EOF
  chmod +x "${BIN}/python3"
fi

cat > "${BIN}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
fix="${FAKE_FIX:?}"
cmd="${1:?}"; shift
case "${cmd}" in
  ps)
    echo "gamea-step-db"
    ;;
  inspect)
    printf '["fake-container"]\n'
    ;;
  cp)
    src="${1:?}"; dst="${2:?}"
    rel="${src#*:}"
    case "${rel}" in
      /home/step)
        cp -a "${fix}/step" "${dst}"
        ;;
      /data/.)
        mkdir -p "${dst}"
        cp -a "${fix}/admin-data/." "${dst}/"
        ;;
      /data/db.sqlite3)
        cp -a "${fix}/authelia/db.sqlite3" "${dst}"
        ;;
      /data/db.sqlite3-wal|/data/db.sqlite3-shm|/data/notifications.txt)
        exit 1
        ;;
      *)
        echo "fake-docker: cp no soportado: ${src}" >&2
        exit 1
        ;;
    esac
    ;;
  exec)
    if [[ "${1:-}" == "-i" ]]; then shift; fi
    shift # contenedor
    case "${1:-}" in
      pg_dump|pg_restore)
        cat "${fix}/stepca.dump"
        ;;
      *)
        echo "fake-docker: exec no soportado: ${1:-}" >&2
        exit 1
        ;;
    esac
    ;;
  *)
    echo "fake-docker: comando no soportado: ${cmd}" >&2
    exit 1
    ;;
esac
EOF

cat > "${BIN}/gpg" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
out=""
input=""
prev=""
for arg in "$@"; do
  if [[ "${prev}" == "-o" ]]; then out="${arg}"; fi
  prev="${arg}"
  input="${arg}"
done
[[ -n "${out}" && -f "${input}" ]] || { echo "fake-gpg: argumentos inválidos" >&2; exit 1; }
cp -- "${input}" "${out}"
EOF
chmod +x "${BIN}/docker" "${BIN}/gpg"

printf 'fixture-passphrase\n' > "${WORK}/pass"

RC=0
OUT=""
run_backup() {
  local backup_dir="$1"
  local host_config_dir="$2"
  set +e
  OUT="$(env -i PATH="${BIN}:${PATH}" HOME="${HOME:-/tmp}" \
    FAKE_FIX="${FIX}" \
    CA_CONTAINER=gamea-step-ca \
    DB_CONTAINER=gamea-step-db \
    AUTHELIA_CONTAINER=gamea-authelia \
    AUTH_DIR="${FIX}/authelia" \
    PANEL_CONTAINER=gamea-pki-admin \
    HOST_CONFIG_DIR="${host_config_dir}" \
    BACKUP_DIR="${backup_dir}" \
    BACKUP_PASSPHRASE_FILE="${WORK}/pass" \
    bash "${BACKUP}" 2>&1)"
  RC=$?
  set -e
}

run_verify() {
  local archive="$1"
  set +e
  OUT="$(env -i PATH="${BIN}:${PATH}" HOME="${HOME:-/tmp}" \
    FAKE_FIX="${FIX}" \
    BACKUP_PASSPHRASE_FILE="${WORK}/pass" \
    bash "${VERIFY}" "${archive}" 2>&1)"
  RC=$?
  set -e
}

echo "== respaldo con panel administrativo =="
BACKUP_DIR="${WORK}/backups"
run_backup "${BACKUP_DIR}" "${FIX}/etc-gamea-pki"
if [[ ${RC} -eq 0 ]]; then
  pass "backup.sh termina con 0"
else
  fail "backup.sh falló (rc=${RC}): ${OUT}"
fi
ARCHIVE="$(find "${BACKUP_DIR}" -maxdepth 1 -name 'gamea-stepca-*.tar.gz.gpg' | head -n1 || true)"
if [[ -n "${ARCHIVE}" && -s "${ARCHIVE}" && -s "${ARCHIVE}.sha256" ]]; then
  pass "genera archivo cifrado y .sha256"
else
  fail "no generó respaldo o .sha256"
fi
if [[ -n "${ARCHIVE}" ]]; then
  tar -tzf "${ARCHIVE}" > "${WORK}/list.txt"
  for expected in \
    step/config/ca.json \
    step/secrets/password \
    stepca.dump \
    docker-inspect.json \
    authelia/configuration.yml \
    admin-data/hosts-inventario.json \
    admin-data/admin-requests.db \
    admin-data/.csrf_key \
    admin-data/audit.log \
    host-config/admin-db.pass \
    host-config/root_ca.crt; do
    if grep -qx "${expected}" "${WORK}/list.txt"; then
      pass "incluye ${expected}"
    else
      fail "falta ${expected} en el respaldo"
    fi
  done
fi

echo "== verificación del respaldo con panel =="
run_verify "${ARCHIVE}"
if [[ ${RC} -eq 0 && "${OUT}" == *"sqlite integrity_check=ok"* && "${OUT}" == *"pki-admin-data"* ]]; then
  pass "verificar-respaldo.sh valida el estado del panel"
else
  fail "verificación del panel falló (rc=${RC}): ${OUT}"
fi
if [[ ${RC} -eq 0 && "${OUT}" == *"secreto del panel presente"* ]]; then
  pass "verificar-respaldo.sh valida host-config/admin-db.pass"
else
  fail "no validó host-config/admin-db.pass (rc=${RC}): ${OUT}"
fi

echo "== respaldo con panel pero sin secreto =="
EMPTY_CONFIG="${WORK}/config-vacia"
mkdir -p "${EMPTY_CONFIG}"
run_backup "${WORK}/backups-fail" "${EMPTY_CONFIG}"
if [[ ${RC} -ne 0 && "${OUT}" == *"admin-db.pass"* ]]; then
  pass "rechaza respaldo incompleto si falta el secreto del panel"
else
  fail "no rechazó la falta de admin-db.pass (rc=${RC}): ${OUT}"
fi
if ! find "${WORK}/backups-fail" -maxdepth 1 -name 'gamea-stepca-*.tar.gz.gpg' 2>/dev/null | grep -q .; then
  pass "no genera archivo si falta el secreto del panel"
else
  fail "generó un respaldo incompleto sin admin-db.pass"
fi

echo "== respaldo anterior sin panel (compatibilidad) =="
LEGACY_SRC="${WORK}/legacy-src"
mkdir -p "${LEGACY_SRC}"
cp -a "${FIX}/step" "${LEGACY_SRC}/step"
cp -a "${FIX}/authelia" "${LEGACY_SRC}/authelia"
cp "${FIX}/stepca.dump" "${LEGACY_SRC}/stepca.dump"
printf '[]\n' > "${LEGACY_SRC}/docker-inspect.json"
tar -C "${LEGACY_SRC}" -czf "${WORK}/legacy.tar.gz" \
  step authelia stepca.dump docker-inspect.json
cp "${WORK}/legacy.tar.gz" "${WORK}/legacy.tar.gz.gpg"
run_verify "${WORK}/legacy.tar.gz.gpg"
if [[ ${RC} -eq 0 && "${OUT}" == *"contenido esperado y sin root_ca_key"* ]]; then
  pass "verificar-respaldo.sh sigue aceptando respaldos sin panel"
else
  fail "verificación de respaldo legado falló (rc=${RC}): ${OUT}"
fi

echo "== SQLite corrupta en admin-data =="
BAD_SRC="${WORK}/bad-src"
mkdir -p "${BAD_SRC}/admin-data"
cp -a "${FIX}/step" "${BAD_SRC}/step"
cp "${FIX}/stepca.dump" "${BAD_SRC}/stepca.dump"
printf '[]\n' > "${BAD_SRC}/docker-inspect.json"
printf 'esto no es una base sqlite\n' > "${BAD_SRC}/admin-data/admin-requests.db"
printf '{}\n' > "${BAD_SRC}/admin-data/hosts-inventario.json"
tar -C "${BAD_SRC}" -czf "${WORK}/bad.tar.gz" \
  step admin-data stepca.dump docker-inspect.json
cp "${WORK}/bad.tar.gz" "${WORK}/bad.tar.gz.gpg"
run_verify "${WORK}/bad.tar.gz.gpg"
if [[ ${RC} -ne 0 && "${OUT}" == *"no superó la verificación de integridad"* ]]; then
  pass "rechaza admin-requests.db corrupta"
else
  fail "no rechazó SQLite corrupta (rc=${RC}): ${OUT}"
fi

echo
echo "Resultado: PASS=${PASS} FAIL=${FAIL}"
[[ ${FAIL} -eq 0 ]]
