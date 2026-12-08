#!/usr/bin/env bash
set -euo pipefail

# Respaldo cifrado de Smallstep CA (sin incluir root_ca_key si ya fue retirada offline)
CONTAINER_NAME="${CONTAINER_NAME:-gamea-step-ca}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/gamea-pki}"
RETENTION_DAYS="${RETENTION_DAYS:-30}"
TIMESTAMP=$(date +%Y%m%d-%H%M%S)
ARCHIVE="${BACKUP_DIR}/gamea-stepca-${TIMESTAMP}.tar.gz"

mkdir -p "${BACKUP_DIR}"
chmod 700 "${BACKUP_DIR}"

if [[ -z "${BACKUP_PASSPHRASE:-}" ]]; then
  echo "ERROR: Defina BACKUP_PASSPHRASE en el entorno antes de ejecutar el respaldo." >&2
  exit 1
fi

TMP_DIR=$(mktemp -d)
trap 'rm -rf "${TMP_DIR}"' EXIT

docker cp "${CONTAINER_NAME}:/home/step" "${TMP_DIR}/step"
tar -C "${TMP_DIR}" -czf "${ARCHIVE}" step
gpg --batch --yes --passphrase "${BACKUP_PASSPHRASE}" --symmetric --cipher-algo AES256 -o "${ARCHIVE}.gpg" "${ARCHIVE}"
rm -f "${ARCHIVE}"
sha256sum "${ARCHIVE}.gpg" > "${ARCHIVE}.gpg.sha256"
chmod 600 "${ARCHIVE}.gpg" "${ARCHIVE}.gpg.sha256"

find "${BACKUP_DIR}" -name "gamea-stepca-*.tar.gz.gpg*" -mtime +"${RETENTION_DAYS}" -delete
echo "Respaldo cifrado generado: ${ARCHIVE}.gpg"
