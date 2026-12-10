#!/usr/bin/env bash
set -euo pipefail

CERT_PATH="${1:-}"
if [[ -z "${CERT_PATH}" ]]; then
  echo "Uso: $0 <ruta-al-certificado.crt|host:puerto>" >&2
  exit 1
fi

if [[ -f "${CERT_PATH}" ]]; then
  openssl x509 -in "${CERT_PATH}" -noout -subject -issuer -dates -ext subjectAltName
else
  HOST="${CERT_PATH%%:*}"
  PORT="${CERT_PATH##*:}"
  [[ "${HOST}" == "${PORT}" ]] && PORT=443
  echo | openssl s_client -servername "${HOST}" -connect "${HOST}:${PORT}" 2>/dev/null \
    | openssl x509 -noout -subject -issuer -dates -ext subjectAltName
fi
