#!/usr/bin/env bash
# Renueva el certificado TLS del portal GAMEA PKI (ssl.ca.elalto.gob.bo).
#
# - Reemite con el provisioner `clientes` solo si al certificado le quedan
#   <= RENEW_BEFORE_DAYS días (15 por defecto) o si se pasa --force.
# - Verifica SAN DNS-only, cadena, coincidencia clave/certificado y que
#   Traefik sirva realmente el certificado nuevo.
# - Reemplazo atómico + touch del YAML dinámico; rollback automático si falla.
# - No reinicia la CA ni el proxy.
#
# Uso:
#   sudo bash ./scripts/renovar-certificado-portal.sh
#   sudo bash ./scripts/renovar-certificado-portal.sh --force
set -euo pipefail
umask 077

DOMAIN="${DOMAIN:-ssl.ca.elalto.gob.bo}"
RENEW_BEFORE_DAYS="${RENEW_BEFORE_DAYS:-15}"
CERT_DIR="${CERT_DIR:-/data/coolify/proxy/certs}"
DYNAMIC_YAML="${DYNAMIC_YAML:-/data/coolify/proxy/dynamic/custom-certificates.yaml}"
CERT_FILE="${CERT_DIR}/${DOMAIN}.crt"
KEY_FILE="${CERT_DIR}/${DOMAIN}.key"
WORK_ROOT="${WORK_ROOT:-/root/gamea-pki/tls}"
BACKUP_DIR="${BACKUP_DIR:-${WORK_ROOT}/backup}"
LOCK_FILE="${LOCK_FILE:-/run/gamea-pki-portal-tls.lock}"
CA_URL="${CA_URL:-https://ssl.ca.elalto.gob.bo:9000}"
CA_FILTER="${CA_FILTER:-gamea-step-ca}"
PROVISIONER="${PROVISIONER:-clientes}"
PASSWORD_FILE="${PASSWORD_FILE:-/home/step/secrets/clientes-password}"

FORCE=0
if [[ "${1:-}" == "--force" ]]; then
  FORCE=1
elif [[ $# -gt 0 ]]; then
  echo "Uso: $0 [--force]" >&2
  exit 2
fi

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }

[[ "${EUID}" -eq 0 ]] || die "ejecutar como root"
for cmd in docker openssl flock; do
  command -v "${cmd}" >/dev/null 2>&1 || die "falta el comando ${cmd}"
done

CA=""
TMP_REMOTE=""
TMP_REMOTE_KEY=""
WORK=""
cleanup() {
  if [[ -n "${CA}" && -n "${TMP_REMOTE}" ]]; then
    docker exec "${CA}" rm -f "${TMP_REMOTE}" "${TMP_REMOTE_KEY}" >/dev/null 2>&1 || true
  fi
  if [[ -n "${WORK}" ]]; then
    rm -rf "${WORK}"
  fi
}
# Preservar el código de salida: el trap no debe convertir un "no se renueva"
# (exit 0) en fallo por el último [[ ... ]] del cleanup.
rc=0
trap 'rc=$?; cleanup || true; exit "$rc"' EXIT

exec 9>"${LOCK_FILE}"
flock -n 9 || { log "Otra ejecución en curso; salgo."; exit 0; }

# Sin --force, si el certificado actual sigue vigente más allá del umbral, no
# se toca nada. Así el timer diario es inocuo y no depende de la CA.
if [[ "${FORCE}" -ne 1 && -s "${CERT_FILE}" && -s "${KEY_FILE}" ]] && \
   openssl x509 -in "${CERT_FILE}" -noout -checkend $((RENEW_BEFORE_DAYS * 86400)) >/dev/null 2>&1; then
  log "Certificado vigente por más de ${RENEW_BEFORE_DAYS} días; no se renueva."
  exit 0
fi

[[ -f "${DYNAMIC_YAML}" ]] || die "no existe ${DYNAMIC_YAML}"
if [[ -s "${CERT_FILE}" && -s "${KEY_FILE}" ]]; then
  log "Certificado por vencer o renovación forzada; renovando."
else
  log "Certificado ausente; emitiendo."
fi

CA="$(docker ps --filter "name=${CA_FILTER}" --format '{{.Names}}' | head -n1)"
if [[ -z "${CA}" ]]; then
  # Coolify puede renombrar el contenedor; el CA es el que publica 9000.
  CA="$(docker ps --filter 'publish=9000' --format '{{.Names}}' | head -n1)"
fi
[[ -n "${CA}" ]] || die "no se encontró un contenedor activo que coincida con ${CA_FILTER} ni publique 9000"
docker exec "${CA}" step ca health --ca-url "${CA_URL}" --root /home/step/certs/root_ca.crt >/dev/null 2>&1 \
  || die "la CA no responde al healthcheck"

install -d -m 700 "${WORK_ROOT}" "${BACKUP_DIR}"
WORK="$(mktemp -d "${WORK_ROOT}/renew.XXXXXX")"
chmod 700 "${WORK}"

TMP_REMOTE="/tmp/gamea-portal-$$.crt"
TMP_REMOTE_KEY="/tmp/gamea-portal-$$.key"

log "Emitiendo certificado para ${DOMAIN} con provisioner ${PROVISIONER}"
docker exec "${CA}" step ca certificate "${DOMAIN}" "${TMP_REMOTE}" "${TMP_REMOTE_KEY}" \
  --ca-url "${CA_URL}" \
  --root /home/step/certs/root_ca.crt \
  --provisioner "${PROVISIONER}" \
  --password-file "${PASSWORD_FILE}"

docker cp "${CA}:${TMP_REMOTE}" "${WORK}/leaf.crt"
docker cp "${CA}:${TMP_REMOTE_KEY}" "${WORK}/leaf.key"
docker exec "${CA}" rm -f "${TMP_REMOTE}" "${TMP_REMOTE_KEY}"
TMP_REMOTE=""
TMP_REMOTE_KEY=""
chmod 600 "${WORK}/leaf.key"

CHAIN_COUNT="$(grep -c 'BEGIN CERTIFICATE' "${WORK}/leaf.crt" || true)"
if [[ "${CHAIN_COUNT}" -lt 2 ]]; then
  log "La cadena vino incompleta; agregando el intermedio."
  docker exec "${CA}" cat /home/step/certs/intermediate_ca.crt >> "${WORK}/leaf.crt"
fi

docker exec "${CA}" cat /home/step/certs/root_ca.crt > "${WORK}/root.crt"
docker exec "${CA}" cat /home/step/certs/intermediate_ca.crt > "${WORK}/intermediate.crt"

SAN="$(openssl x509 -in "${WORK}/leaf.crt" -noout -ext subjectAltName)"
grep -Fq "DNS:${DOMAIN}" <<<"${SAN}" || die "el certificado no contiene SAN DNS:${DOMAIN}"
if grep -q 'IP Address' <<<"${SAN}"; then
  die "el certificado contiene SAN de IP; no se instala"
fi

openssl x509 -in "${WORK}/leaf.crt" -out "${WORK}/leaf-only.crt"
openssl verify -CAfile "${WORK}/root.crt" -untrusted "${WORK}/intermediate.crt" "${WORK}/leaf-only.crt" >/dev/null \
  || die "la cadena del certificado nuevo no verifica contra la raíz"

CERT_PUB="$(openssl x509 -in "${WORK}/leaf.crt" -pubkey -noout | openssl pkey -pubin -outform DER | openssl sha256)"
KEY_PUB="$(openssl pkey -in "${WORK}/leaf.key" -pubout -outform DER | openssl sha256)"
[[ "${CERT_PUB}" == "${KEY_PUB}" ]] || die "la clave privada no coincide con el certificado"

openssl x509 -in "${WORK}/leaf.crt" -noout -checkend 86400 >/dev/null \
  || die "el certificado nuevo vence en menos de 1 día"

if [[ -s "${CERT_FILE}" && -s "${KEY_FILE}" ]]; then
  cp -a "${CERT_FILE}" "${WORK}/prev.crt"
  cp -a "${KEY_FILE}" "${WORK}/prev.key"
  STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
  install -m 644 "${CERT_FILE}" "${BACKUP_DIR}/${DOMAIN}.crt.${STAMP}"
  install -m 600 "${KEY_FILE}" "${BACKUP_DIR}/${DOMAIN}.key.${STAMP}"
  ls -1t "${BACKUP_DIR}/${DOMAIN}.crt."* 2>/dev/null | tail -n +6 | xargs -r rm -f || true
  ls -1t "${BACKUP_DIR}/${DOMAIN}.key."* 2>/dev/null | tail -n +6 | xargs -r rm -f || true
fi

install -m 644 "${WORK}/leaf.crt" "${CERT_FILE}.new"
install -m 600 "${WORK}/leaf.key" "${KEY_FILE}.new"
mv -f "${CERT_FILE}.new" "${CERT_FILE}"
mv -f "${KEY_FILE}.new" "${KEY_FILE}"
touch "${DYNAMIC_YAML}"

NEW_FP="$(openssl x509 -in "${WORK}/leaf.crt" -noout -fingerprint -sha256 | cut -d= -f2)"
OK=0
for _ in $(seq 1 30); do
  SERVED_FP="$(openssl s_client -connect 127.0.0.1:443 -servername "${DOMAIN}" -CAfile "${WORK}/root.crt" -verify_return_error </dev/null 2>/dev/null \
    | openssl x509 -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2 || true)"
  if [[ "${SERVED_FP}" == "${NEW_FP}" ]]; then
    if openssl s_client -connect 127.0.0.1:443 -servername "${DOMAIN}" -CAfile "${WORK}/root.crt" -verify_return_error </dev/null >/dev/null 2>&1; then
      OK=1
      break
    fi
  fi
  sleep 1
done

if [[ "${OK}" -ne 1 ]]; then
  log "ERROR: Traefik no sirve el certificado nuevo; rollback."
  if [[ -s "${WORK}/prev.crt" && -s "${WORK}/prev.key" ]]; then
    install -m 644 "${WORK}/prev.crt" "${CERT_FILE}"
    install -m 600 "${WORK}/prev.key" "${KEY_FILE}"
    touch "${DYNAMIC_YAML}"
  else
    rm -f "${CERT_FILE}" "${KEY_FILE}"
    touch "${DYNAMIC_YAML}"
  fi
  die "rollback completado"
fi

log "OK: certificado renovado; notAfter=$(openssl x509 -in "${WORK}/leaf.crt" -noout -enddate | cut -d= -f2); SHA256=${NEW_FP}"
