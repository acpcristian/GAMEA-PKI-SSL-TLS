#!/usr/bin/env bash
set -euo pipefail

CONTAINER_NAME="${CONTAINER_NAME:-$(docker ps --filter 'name=gamea-step-ca' --format '{{.Names}}' | head -n1)}"
CA_URL="${CA_URL:-https://ssl.ca.elalto.gob.bo:9000}"

if [[ -z "${CONTAINER_NAME}" ]]; then
  echo "ERROR: no se encontro un contenedor activo que coincida con 'gamea-step-ca'." >&2
  exit 1
fi

echo "=== Estado del contenedor ${CONTAINER_NAME} ==="
docker ps --filter "name=${CONTAINER_NAME}" --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"

echo "=== Healthcheck interno step-ca ==="
docker exec "${CONTAINER_NAME}" step ca health --ca-url "${CA_URL}" --root /home/step/certs/root_ca.crt

echo "=== Huella digital de Root CA ==="
docker exec "${CONTAINER_NAME}" step certificate fingerprint /home/step/certs/root_ca.crt
