#!/usr/bin/env bash
set -euo pipefail

# Renueva un certificado y recarga el servicio web (nginx o apache2)
# Uso: ./renovar-certificado.sh <fqdn> [nginx|apache2]

FQDN="${1:-}"
SERVICIO="${2:-nginx}"
CA_URL="${CA_URL:-https://ssl.ca.elalto.gob.bo:9000}"
ROOT_CRT="${ROOT_CRT:-/usr/local/share/ca-certificates/gamea-root-ca.crt}"
CERT_DIR="${CERT_DIR:-/etc/ssl/gamea}"

if [[ -z "${FQDN}" ]]; then
  echo "Uso: $0 <fqdn> [nginx|apache2]" >&2
  exit 1
fi

step ca renew --force "${CERT_DIR}/${FQDN}.crt" "${CERT_DIR}/${FQDN}.key" \
  --ca-url "${CA_URL}" \
  --root "${ROOT_CRT}"

if systemctl is-active --quiet "${SERVICIO}"; then
  systemctl reload "${SERVICIO}"
  echo "Servicio ${SERVICIO} recargado tras renovacion de ${FQDN}."
fi
