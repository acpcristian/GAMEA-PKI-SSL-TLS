#!/usr/bin/env bash
set -euo pipefail

# Solicita un certificado SSL/TLS generando la clave privada localmente
# Uso: ./solicitar-certificado.sh <fqdn> [san_extra]

FQDN="${1:-}"
SAN_EXTRA="${2:-}"
CA_URL="${CA_URL:-https://ssl.ca.elalto.gob.bo:9000}"
ROOT_CRT="${ROOT_CRT:-/usr/local/share/ca-certificates/gamea-root-ca.crt}"
CERT_DIR="${CERT_DIR:-/etc/ssl/gamea}"

if [[ -z "${FQDN}" ]]; then
  echo "Uso: $0 <fqdn> [san_extra]" >&2
  exit 1
fi

sudo mkdir -p "${CERT_DIR}"
sudo chmod 750 "${CERT_DIR}"

SAN_ARGS=(--san "${FQDN}")
if [[ -n "${SAN_EXTRA}" ]]; then
  SAN_ARGS+=(--san "${SAN_EXTRA}")
fi

step ca certificate "${FQDN}" "${CERT_DIR}/${FQDN}.crt" "${CERT_DIR}/${FQDN}.key" \
  "${SAN_ARGS[@]}" \
  --ca-url "${CA_URL}" \
  --root "${ROOT_CRT}"

sudo chmod 600 "${CERT_DIR}/${FQDN}.key"
sudo chmod 644 "${CERT_DIR}/${FQDN}.crt"

echo "Certificado emitido en ${CERT_DIR}/${FQDN}.crt"
