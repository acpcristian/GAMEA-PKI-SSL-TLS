#!/usr/bin/env bash
# Respaldo cifrado de Smallstep CA + PostgreSQL.
# - Copia /home/step (certificados, configuracion y claves de la CA intermedia).
# - Genera un pg_dump consistente de la base stepca (provisioners, revocaciones, historial).
# - Incluye docker inspect (entorno) para reconstruccion; todo el archivo se cifra.
# - Falla si root_ca_key sigue en /home/step; la raiz debe estar en custodia offline.
#   Para un respaldo de contingencia, definir ALLOW_ROOT_KEY_IN_BACKUP=1.
set -euo pipefail
umask 077

CA_CONTAINER="${CA_CONTAINER:-$(docker ps --filter 'name=gamea-step-ca' --format '{{.Names}}' | head -n1)}"
DB_CONTAINER="${DB_CONTAINER:-$(docker ps --filter 'name=gamea-step-db' --format '{{.Names}}' | head -n1)}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/gamea-pki}"
RETENTION_DAYS="${RETENTION_DAYS:-30}"
TIMESTAMP=$(date +%Y%m%d-%H%M%S)
ARCHIVE="${BACKUP_DIR}/gamea-stepca-${TIMESTAMP}.tar.gz"

if [[ -z "${CA_CONTAINER}" || -z "${DB_CONTAINER}" ]]; then
  echo "ERROR: no se encontraron los contenedores activos de la CA o PostgreSQL." >&2
  echo "  CA_CONTAINER=${CA_CONTAINER:-<vacio>}" >&2
  echo "  DB_CONTAINER=${DB_CONTAINER:-<vacio>}" >&2
  exit 1
fi

if [[ -z "${BACKUP_PASSPHRASE_FILE:-}" && -z "${BACKUP_PASSPHRASE:-}" ]]; then
  echo "ERROR: defina BACKUP_PASSPHRASE_FILE (recomendado) o BACKUP_PASSPHRASE." >&2
  exit 1
fi

if [[ -n "${BACKUP_PASSPHRASE_FILE:-}" && ! -r "${BACKUP_PASSPHRASE_FILE}" ]]; then
  echo "ERROR: no se puede leer BACKUP_PASSPHRASE_FILE=${BACKUP_PASSPHRASE_FILE}" >&2
  exit 1
fi

mkdir -p "${BACKUP_DIR}"
chmod 700 "${BACKUP_DIR}"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "${TMP_DIR}"' EXIT

echo "==> Copiando /home/step desde ${CA_CONTAINER}"
docker cp "${CA_CONTAINER}:/home/step" "${TMP_DIR}/step"

if [[ -f "${TMP_DIR}/step/secrets/root_ca_key" ]]; then
  if [[ "${ALLOW_ROOT_KEY_IN_BACKUP:-0}" != "1" ]]; then
    echo "ERROR: root_ca_key presente en /home/step." >&2
    echo "       Retírela a custodia offline antes de respaldar (scripts/retirar-root-key.sh)." >&2
    echo "       Para un respaldo de contingencia, defina ALLOW_ROOT_KEY_IN_BACKUP=1." >&2
    exit 1
  fi
  echo "ADVERTENCIA: incluyendo root_ca_key por ALLOW_ROOT_KEY_IN_BACKUP=1." >&2
fi

echo "==> Generando pg_dump de stepca desde ${DB_CONTAINER}"
docker exec "${DB_CONTAINER}" pg_dump -U stepca -d stepca -Fc > "${TMP_DIR}/stepca.dump"
if [[ ! -s "${TMP_DIR}/stepca.dump" ]]; then
  echo "ERROR: pg_dump genero un archivo vacio." >&2
  exit 1
fi

echo "==> Capturando metadatos de contenedores"
docker inspect "${CA_CONTAINER}" "${DB_CONTAINER}" > "${TMP_DIR}/docker-inspect.json" 2>/dev/null || true

echo "==> Empaquetando"
tar -C "${TMP_DIR}" -czf "${ARCHIVE}" step stepca.dump docker-inspect.json
rm -f "${TMP_DIR}/stepca.dump"

echo "==> Cifrando con AES256"
GPG_ARGS=(--batch --yes --symmetric --cipher-algo AES256)
if [[ -n "${BACKUP_PASSPHRASE_FILE:-}" ]]; then
  GPG_ARGS+=(--passphrase-file "${BACKUP_PASSPHRASE_FILE}")
else
  echo "ADVERTENCIA: BACKUP_PASSPHRASE en variable de entorno puede quedar visible en la lista de procesos." >&2
  GPG_ARGS+=(--passphrase "${BACKUP_PASSPHRASE}")
fi
gpg "${GPG_ARGS[@]}" -o "${ARCHIVE}.gpg" "${ARCHIVE}"
rm -f "${ARCHIVE}"

sha256sum "${ARCHIVE}.gpg" > "${ARCHIVE}.gpg.sha256"
chmod 600 "${ARCHIVE}.gpg" "${ARCHIVE}.gpg.sha256"

find "${BACKUP_DIR}" -name "gamea-stepca-*.tar.gz.gpg*" -mtime +"${RETENTION_DAYS}" -delete
echo "Respaldo cifrado generado: ${ARCHIVE}.gpg"
echo "Verifique: sha256sum -c ${ARCHIVE}.gpg.sha256"
