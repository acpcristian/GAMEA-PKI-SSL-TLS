#!/usr/bin/env bash
set -euo pipefail

DNS_INTERNO="${DNS_INTERNO:-172.16.100.2}"
FQDN_CA="${FQDN_CA:-ssl.ca.elalto.gob.bo}"
IP_ESPERADA="${IP_ESPERADA:-172.16.100.120}"

echo "=== Verificando DNS interno (${DNS_INTERNO}) ==="
RESULTADO=$(dig +short @"${DNS_INTERNO}" "${FQDN_CA}" A | head -n1)
echo "Respuesta: ${FQDN_CA} -> ${RESULTADO}"

if [[ "${RESULTADO}" != "${IP_ESPERADA}" ]]; then
  echo "ERROR: Se esperaba ${IP_ESPERADA}, se obtuvo '${RESULTADO}'" >&2
  exit 1
fi

echo "=== Verificando resolucion local del sistema ==="
getent hosts "${FQDN_CA}"
echo "OK: Resolucion DNS verificada."
