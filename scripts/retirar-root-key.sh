#!/usr/bin/env bash
set -euo pipefail
umask 077

# Retira root_ca_key del contenedor de produccion para custodia offline.
# Flujo seguro:
#   1. Copia root_ca_key y root_ca.crt a un directorio temporal.
#   2. Verifica que la clave publica coincida con el certificado raiz.
#   3. Cifra la copia con AES256 y genera SHA256.
#   4. Exige confirmacion de que la copia cifrada ya esta en un medio offline.
#   5. Elimina el material plaintext del servidor y la clave del contenedor.
#   6. Reinicia y verifica salud y ausencia de la clave.
#
# Uso:
#   ./scripts/retirar-root-key.sh [directorio-temporal]
# Variables:
#   CONTAINER_NAME  Nombre del contenedor de la CA (autodetectado).
#   ROOT_CERT       Ruta del certificado raiz dentro del contenedor.
#   CA_URL          URL de salud (por defecto el nombre canonico).

CONTAINER_NAME="${CONTAINER_NAME:-$(docker ps --filter 'name=gamea-step-ca' --format '{{.Names}}' | head -n1)}"
OFFLINE_DIR="${1:-/root/gamea-root-ca-offline}"
ROOT_CERT="${ROOT_CERT:-/home/step/certs/root_ca.crt}"
CA_URL="${CA_URL:-https://ssl.ca.elalto.gob.bo:9000}"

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

echo "==> Copiando root_ca_key y root_ca.crt hacia ${OFFLINE_DIR}"
docker cp "${CONTAINER_NAME}:/home/step/secrets/root_ca_key" "${OFFLINE_DIR}/root_ca_key"
docker cp "${CONTAINER_NAME}:${ROOT_CERT}" "${OFFLINE_DIR}/root_ca.crt"
chmod 600 "${OFFLINE_DIR}/root_ca_key" "${OFFLINE_DIR}/root_ca.crt"

echo "==> Verificando que la clave publica coincida con el certificado raiz"
TMP_PUB=$(mktemp)
KEY_PASS_TMP=""
KEY_PASS_FILE="${ROOT_KEY_PASS_FILE:-}"
if [[ -z "${KEY_PASS_FILE}" ]]; then
  KEY_PASS_FILE=$(mktemp)
  KEY_PASS_TMP="${KEY_PASS_FILE}"
  read -rsp 'Passphrase de root_ca_key: ' KEY_PASS < /dev/tty
  echo
  printf '%s' "${KEY_PASS}" > "${KEY_PASS_FILE}"
  unset KEY_PASS
  chmod 600 "${KEY_PASS_FILE}"
fi

cleanup_verify() {
  rm -f "${TMP_PUB}.key" "${TMP_PUB}.crt" "${TMP_PUB}"
  if [[ -n "${KEY_PASS_TMP}" ]]; then
    shred -u "${KEY_PASS_TMP}" 2>/dev/null || rm -f "${KEY_PASS_TMP}"
  fi
}
trap cleanup_verify EXIT

if ! openssl pkey -in "${OFFLINE_DIR}/root_ca_key" -passin "file:${KEY_PASS_FILE}" -pubout -out "${TMP_PUB}.key"; then
  echo "ERROR: no se pudo descifrar root_ca_key con la passphrase indicada." >&2
  exit 1
fi
openssl x509 -in "${OFFLINE_DIR}/root_ca.crt" -pubkey -noout > "${TMP_PUB}.crt"
if ! cmp -s "${TMP_PUB}.key" "${TMP_PUB}.crt"; then
  echo "ERROR: la clave publica no coincide con el certificado raiz. No se retira nada." >&2
  exit 1
fi
echo "OK: la clave corresponde al certificado raiz."
trap - EXIT
cleanup_verify

PASS_FILE=$(mktemp)
tar -C "${OFFLINE_DIR}" -czf "${OFFLINE_DIR}/root-ca-offline.tar.gz" root_ca_key root_ca.crt
read -rsp 'Passphrase para la copia offline: ' PASS < /dev/tty
echo
printf '%s' "${PASS}" > "${PASS_FILE}"
unset PASS
chmod 600 "${PASS_FILE}"

echo "==> Cifrando copia offline con AES256"
gpg --batch --yes --passphrase-file "${PASS_FILE}" --symmetric --cipher-algo AES256 \
  -o "${OFFLINE_DIR}/root-ca-offline.tar.gz.gpg" \
  "${OFFLINE_DIR}/root-ca-offline.tar.gz"
shred -u "${PASS_FILE}" 2>/dev/null || rm -f "${PASS_FILE}"
shred -u "${OFFLINE_DIR}/root-ca-offline.tar.gz" 2>/dev/null || rm -f "${OFFLINE_DIR}/root-ca-offline.tar.gz"
sha256sum "${OFFLINE_DIR}/root-ca-offline.tar.gz.gpg" > "${OFFLINE_DIR}/SHA256SUMS"
chmod 600 "${OFFLINE_DIR}/root-ca-offline.tar.gz.gpg" "${OFFLINE_DIR}/SHA256SUMS"

echo
echo "Copia cifrada: ${OFFLINE_DIR}/root-ca-offline.tar.gz.gpg"
echo "Hash:          ${OFFLINE_DIR}/SHA256SUMS"
echo "Copie AMBOS archivos a un medio offline y verifique el hash ALLI."
read -rp '¿Copia cifrada verificada en el medio offline? escriba SI: ' OK < /dev/tty
if [[ "${OK}" != "SI" ]]; then
  echo "Detenido: no se elimina la clave raiz sin copia offline verificada."
  exit 1
fi

echo "==> Eliminando material plaintext del servidor"
shred -u "${OFFLINE_DIR}/root_ca_key" 2>/dev/null || rm -f "${OFFLINE_DIR}/root_ca_key"
rm -f "${OFFLINE_DIR}/root_ca.crt"

echo "==> Eliminando root_ca_key del contenedor de produccion"
docker exec "${CONTAINER_NAME}" rm -f /home/step/secrets/root_ca_key

echo "==> Reiniciando step-ca y verificando salud"
docker restart "${CONTAINER_NAME}"
if ! docker exec "${CONTAINER_NAME}" sh -c 'test ! -e /home/step/secrets/root_ca_key'; then
  echo "ERROR: root_ca_key sigue presente en el contenedor." >&2
  exit 1
fi
HEALTH_OK=0
for _ in $(seq 1 10); do
  if docker exec "${CONTAINER_NAME}" step ca health --ca-url "${CA_URL}" --root "${ROOT_CERT}"; then
    HEALTH_OK=1
    break
  fi
  sleep 3
done
if [[ "${HEALTH_OK}" -ne 1 ]]; then
  echo "ERROR: la CA no respondio al healthcheck tras el reinicio." >&2
  exit 1
fi

echo
echo "COMPLETADO: root_ca_key ya no esta en produccion."
echo "Conserve el archivo cifrado y su hash en custodia offline."
