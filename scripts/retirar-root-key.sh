#!/usr/bin/env bash
set -euo pipefail

# Retira root_ca_key del contenedor de produccion para custodia offline.
# Ejecutar UNA VEZ verificada la inicializacion y la firma de intermediate_ca.

CONTAINER_NAME="${CONTAINER_NAME:-$(docker ps --filter 'name=gamea-step-ca' --format '{{.Names}}' | head -n1)}"
OFFLINE_DIR="${1:-/root/gamea-root-ca-offline}"

if [[ -z "${CONTAINER_NAME}" ]]; then
  echo "ERROR: no se encontro un contenedor activo que coincida con 'gamea-step-ca'." >&2
  exit 1
fi

if ! docker exec "${CONTAINER_NAME}" sh -c 'test -f /home/step/secrets/root_ca_key'; then
  echo "root_ca_key no esta presente en ${CONTAINER_NAME}; no hay nada que retirar."
  exit 0
fi

mkdir -p "${OFFLINE_DIR}"
chmod 700 "${OFFLINE_DIR}"

echo "Copiando root_ca_key y root_ca.crt hacia ${OFFLINE_DIR}..."
docker cp "${CONTAINER_NAME}:/home/step/secrets/root_ca_key" "${OFFLINE_DIR}/root_ca_key"
docker cp "${CONTAINER_NAME}:/home/step/certs/root_ca.crt" "${OFFLINE_DIR}/root_ca.crt"
chmod 600 "${OFFLINE_DIR}/root_ca_key"
chmod 644 "${OFFLINE_DIR}/root_ca.crt"
sha256sum "${OFFLINE_DIR}/root_ca_key" "${OFFLINE_DIR}/root_ca.crt" > "${OFFLINE_DIR}/SHA256SUMS"
chmod 600 "${OFFLINE_DIR}/SHA256SUMS"

echo "Eliminando root_ca_key del contenedor de produccion..."
docker exec "${CONTAINER_NAME}" rm -f /home/step/secrets/root_ca_key

echo "Verificando salud de step-ca tras retirar root_ca_key..."
docker restart "${CONTAINER_NAME}"
sleep 5
docker exec "${CONTAINER_NAME}" step ca health --ca-url https://127.0.0.1:9000 --root /home/step/certs/root_ca.crt

echo "COMPLETADO. Traslade ${OFFLINE_DIR}/root_ca_key a un medio offline cifrado y elimine la copia temporal del servidor."
