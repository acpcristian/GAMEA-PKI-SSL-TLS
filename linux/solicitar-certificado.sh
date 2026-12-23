#!/usr/bin/env bash
set -euo pipefail

# Solicita un certificado SSL/TLS generando la clave privada localmente.
# Uso: sudo ./solicitar-certificado.sh <fqdn> [san_extra]
#
# Requiere ejecucion como root para escribir en CERT_DIR con permisos correctos
# y dejar la clave privada en 0600. El certificado y la clave se validan antes
# de considerarse emitidos.

FQDN="${1:-}"
SAN_EXTRA="${2:-}"
CA_URL="${CA_URL:-https://ssl.ca.elalto.gob.bo:9000}"
ROOT_CRT="${ROOT_CRT:-/usr/local/share/ca-certificates/gamea-root-ca.crt}"
CERT_DIR="${CERT_DIR:-/etc/ssl/gamea}"

if [[ -z "${FQDN}" ]]; then
  echo "Uso: sudo $0 <fqdn> [san_extra]" >&2
  exit 1
fi

if [[ ! "${FQDN}" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ || "${FQDN}" == *..* ]]; then
  echo "ERROR: FQDN invalido: ${FQDN}" >&2
  exit 1
fi

if [[ -n "${SAN_EXTRA}" && ! "${SAN_EXTRA}" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
  echo "ERROR: SAN invalido: ${SAN_EXTRA}" >&2
  exit 1
fi

if [[ "$(id -u)" -ne 0 ]]; then
  echo "ERROR: ejecutar como root (sudo $0 <fqdn> [san_extra])." >&2
  exit 1
fi

for bin in step openssl; do
  if ! command -v "${bin}" >/dev/null 2>&1; then
    echo "ERROR: falta comando requerido: ${bin}" >&2
    exit 1
  fi
done

if [[ ! -r "${ROOT_CRT}" ]]; then
  echo "ERROR: no se encuentra Root CA: ${ROOT_CRT}" >&2
  echo "Instale primero la CA con: sudo ./instalar-ca.sh <FINGERPRINT>" >&2
  exit 1
fi

CERT="${CERT_DIR}/${FQDN}.crt"
KEY="${CERT_DIR}/${FQDN}.key"

if [[ -e "${CERT}" || -e "${KEY}" ]]; then
  echo "ERROR: ya existen ${CERT} o ${KEY}; use renovar-certificado.sh para renovar." >&2
  exit 1
fi

install -d -m 750 "${CERT_DIR}"

SAN_ARGS=(--san "${FQDN}")
if [[ -n "${SAN_EXTRA}" ]]; then
  SAN_ARGS+=(--san "${SAN_EXTRA}")
fi

step ca certificate "${FQDN}" "${CERT}" "${KEY}" \
  "${SAN_ARGS[@]}" \
  --ca-url "${CA_URL}" \
  --root "${ROOT_CRT}"

chmod 600 "${KEY}"
chmod 644 "${CERT}"

if ! openssl x509 -in "${CERT}" -noout -checkend 0 >/dev/null 2>&1; then
  rm -f "${CERT}" "${KEY}"
  echo "ERROR: el certificado emitido no es valido o ya vencio." >&2
  exit 1
fi

if ! openssl x509 -in "${CERT}" -noout -checkhost "${FQDN}" 2>/dev/null | grep -q "does match certificate"; then
  rm -f "${CERT}" "${KEY}"
  echo "ERROR: el certificado emitido no cubre ${FQDN}." >&2
  exit 1
fi

CERT_PUB="$(openssl x509 -in "${CERT}" -noout -pubkey 2>/dev/null | openssl sha256 2>/dev/null)"
KEY_PUB="$(openssl pkey -in "${KEY}" -pubout 2>/dev/null | openssl sha256 2>/dev/null)"
if [[ -z "${CERT_PUB}" || "${CERT_PUB}" != "${KEY_PUB}" ]]; then
  rm -f "${CERT}" "${KEY}"
  echo "ERROR: la clave privada generada no corresponde al certificado." >&2
  exit 1
fi

if ! openssl verify -CAfile "${ROOT_CRT}" -untrusted "${CERT}" "${CERT}" >/dev/null 2>&1; then
  rm -f "${CERT}" "${KEY}"
  echo "ERROR: la cadena del certificado no valida contra ${ROOT_CRT}." >&2
  exit 1
fi

echo "Certificado emitido y validado en ${CERT}"
echo "Clave privada en ${KEY} (modo 600)."
echo "Siguiente paso: configurar renovacion automatica con instalar-renovacion.sh."
