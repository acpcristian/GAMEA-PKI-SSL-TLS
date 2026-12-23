#!/usr/bin/env bash
set -euo pipefail

# Renueva un certificado emitido por GAMEA-PKI con validacion, respaldo y
# rollback automatico. Pensado para ejecutarse desde systemd timer cada 12 h.
#
# Uso: sudo ./renovar-certificado.sh <fqdn> [nginx|apache2]
#
# Variables opcionales:
#   CA_URL      URL de la CA (def. https://ssl.ca.elalto.gob.bo:9000)
#   ROOT_CRT    Root CA confiada (def. /usr/local/share/ca-certificates/gamea-root-ca.crt)
#   CERT_DIR    Directorio de certificados (def. /etc/ssl/gamea)
#   EXPIRES_IN  Umbral para renovar; "auto" = 1/3 de la vigencia del certificado
#               (def. auto; para 30 dias renueva cuando quedan <= 10 dias)
#   FORCE=1     Fuerza la renovacion aunque no este por vencer
#   DRY_RUN=1   Muestra la accion sin ejecutarla
#   LOCK_FILE   Archivo de bloqueo (def. /run/lock/gamea-pki-renew-<fqdn>.lock)
#   SKIP_LOCK=1 Omite flock (solo pruebas locales)

FQDN="${1:-}"
SERVICIO="${2:-nginx}"
CA_URL="${CA_URL:-https://ssl.ca.elalto.gob.bo:9000}"
ROOT_CRT="${ROOT_CRT:-/usr/local/share/ca-certificates/gamea-root-ca.crt}"
CERT_DIR="${CERT_DIR:-/etc/ssl/gamea}"
EXPIRES_IN="${EXPIRES_IN:-auto}"
FORCE="${FORCE:-0}"
DRY_RUN="${DRY_RUN:-0}"
LOCK_FILE="${LOCK_FILE:-/run/lock/gamea-pki-renew-${FQDN:-unknown}.lock}"

log() {
  printf '%s [gamea-pki-renew] %s\n' "$(date -u +%FT%TZ)" "$*"
}

die() {
  printf '%s [gamea-pki-renew] ERROR: %s\n' "$(date -u +%FT%TZ)" "$*" >&2
  exit 1
}

usage() {
  echo "Uso: $0 <fqdn> [nginx|apache2]" >&2
}

if [[ -z "${FQDN}" ]]; then
  usage
  exit 1
fi

if [[ ! "${FQDN}" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ || "${FQDN}" == *..* ]]; then
  die "FQDN invalido: ${FQDN}"
fi

case "${SERVICIO}" in
  nginx|apache2) ;;
  *)
    usage
    die "Servicio no soportado: ${SERVICIO} (use nginx o apache2)"
    ;;
esac

CERT="${CERT_DIR}/${FQDN}.crt"
KEY="${CERT_DIR}/${FQDN}.key"

for bin in step openssl sha256sum; do
  command -v "${bin}" >/dev/null 2>&1 || die "Falta comando requerido: ${bin}"
done

[[ -r "${ROOT_CRT}" ]] || die "No se encuentra Root CA: ${ROOT_CRT}"
[[ -r "${CERT}" && -r "${KEY}" ]] || die "No existen certificado/clave para ${FQDN} en ${CERT_DIR}"

if [[ "${SKIP_LOCK:-0}" != "1" ]] && command -v flock >/dev/null 2>&1; then
  exec 9>"${LOCK_FILE}" || die "No se puede abrir el bloqueo: ${LOCK_FILE}"
  if ! flock -n 9; then
    log "Otra renovacion de ${FQDN} esta en curso; se omite esta ejecucion."
    exit 0
  fi
fi

TMP_DIR="$(mktemp -d)" || die "No se pudo crear directorio temporal"
cleanup() {
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

cp -p "${CERT}" "${TMP_DIR}/cert.bak"
cp -p "${KEY}" "${TMP_DIR}/key.bak"
CERT_BEFORE="$(sha256sum "${CERT}" | awk '{print $1}')"

restore_backup() {
  cp -p "${TMP_DIR}/cert.bak" "${CERT}" 2>/dev/null || true
  cp -p "${TMP_DIR}/key.bak" "${KEY}" 2>/dev/null || true
  chmod 644 "${CERT}" 2>/dev/null || true
  chmod 600 "${KEY}" 2>/dev/null || true
}

# Calcula el umbral de renovacion a 1/3 de la vigencia restante (2/3 de vida util).
resolve_expires_in() {
  if [[ "${EXPIRES_IN}" != "auto" ]]; then
    printf '%s' "${EXPIRES_IN}"
    return 0
  fi

  local not_before not_after nb_epoch na_epoch lifetime threshold
  not_before="$(openssl x509 -in "${CERT}" -noout -startdate 2>/dev/null | cut -d= -f2-)" || return 1
  not_after="$(openssl x509 -in "${CERT}" -noout -enddate 2>/dev/null | cut -d= -f2-)" || return 1
  nb_epoch="$(date -u -d "${not_before}" +%s 2>/dev/null)" || return 1
  na_epoch="$(date -u -d "${not_after}" +%s 2>/dev/null)" || return 1
  lifetime=$((na_epoch - nb_epoch))
  if (( lifetime <= 0 )); then
    return 1
  fi
  threshold=$((lifetime / 3))
  printf '%ss' "${threshold}"
}

# --force solo evita la pregunta de sobrescritura, que falla sin terminal (systemd).
# Quien decide si toca renovar es --expires-in; FORCE=1 lo omite.
STEP_ARGS=(ca renew --force)
if [[ "${FORCE}" != "1" ]]; then
  if ! EXPIRES_VALUE="$(resolve_expires_in)"; then
    die "No se pudo calcular el umbral de renovacion; defina EXPIRES_IN (p. ej. 240h)"
  fi
  STEP_ARGS+=(--expires-in "${EXPIRES_VALUE}")
fi
STEP_ARGS+=(--ca-url "${CA_URL}" --root "${ROOT_CRT}" "${CERT}" "${KEY}")

if [[ "${DRY_RUN}" == "1" ]]; then
  log "DRY-RUN: step ${STEP_ARGS[*]}"
  log "DRY-RUN: validaria PEM/SAN/clave/cadena y recargaria ${SERVICIO} solo si el certificado cambio"
  exit 0
fi

log "Renovando ${FQDN} (servicio=${SERVICIO}, force=${FORCE})..."
if ! step "${STEP_ARGS[@]}"; then
  restore_backup
  die "step ca renew fallo para ${FQDN}; se conservo el certificado previo"
fi

CERT_AFTER="$(sha256sum "${CERT}" | awk '{print $1}')"
if [[ "${CERT_AFTER}" == "${CERT_BEFORE}" ]]; then
  log "El certificado de ${FQDN} sigue vigente; no requiere renovacion (sin recarga)."
  exit 0
fi

# step ca renew escribe el certificado con modo 0600; normalizar permisos.
chmod 644 "${CERT}"
chmod 600 "${KEY}"

validate_cert() {
  openssl x509 -in "${CERT}" -noout >/dev/null 2>&1 || { log "Certificado PEM invalido"; return 1; }
  openssl x509 -in "${CERT}" -noout -checkend 0 >/dev/null 2>&1 || { log "Certificado vencido"; return 1; }
  local host_check
  host_check="$(openssl x509 -in "${CERT}" -noout -checkhost "${FQDN}" 2>/dev/null || true)"
  if [[ "${host_check}" != *"does match certificate"* ]]; then
    log "El certificado no cubre ${FQDN}"
    return 1
  fi

  local cert_pub key_pub
  cert_pub="$(openssl x509 -in "${CERT}" -noout -pubkey 2>/dev/null | openssl sha256 2>/dev/null)"
  key_pub="$(openssl pkey -in "${KEY}" -pubout 2>/dev/null | openssl sha256 2>/dev/null)"
  if [[ -z "${cert_pub}" || "${cert_pub}" != "${key_pub}" ]]; then
    log "La clave privada no corresponde al certificado renovado"
    return 1
  fi

  if ! openssl verify -CAfile "${ROOT_CRT}" -untrusted "${CERT}" "${CERT}" >/dev/null 2>&1; then
    log "La cadena del certificado no valida contra ${ROOT_CRT}"
    return 1
  fi
  return 0
}

test_service_config() {
  case "${SERVICIO}" in
    nginx)
      if ! command -v nginx >/dev/null 2>&1; then
        log "nginx no esta instalado"
        return 1
      fi
      if ! nginx -t >/dev/null 2>&1; then
        log "nginx -t fallo"
        return 1
      fi
      ;;
    apache2)
      if command -v apache2ctl >/dev/null 2>&1; then
        if ! apache2ctl configtest >/dev/null 2>&1; then
          log "apache2ctl configtest fallo"
          return 1
        fi
      elif command -v apachectl >/dev/null 2>&1; then
        if ! apachectl configtest >/dev/null 2>&1; then
          log "apachectl configtest fallo"
          return 1
        fi
      else
        log "No se encontro apache2ctl ni apachectl"
        return 1
      fi
      ;;
  esac
  return 0
}

if ! validate_cert; then
  restore_backup
  die "Validacion del certificado renovado fallo para ${FQDN}; se restauro el certificado previo"
fi

if ! test_service_config; then
  restore_backup
  die "Configuracion de ${SERVICIO} invalida tras renovar ${FQDN}; se restauro el certificado previo"
fi

if systemctl is-active --quiet "${SERVICIO}"; then
  if ! systemctl reload "${SERVICIO}"; then
    restore_backup
    die "No se pudo recargar ${SERVICIO}; se restauro el certificado previo"
  fi
  log "Certificado de ${FQDN} renovado, validado y ${SERVICIO} recargado."
else
  log "Certificado de ${FQDN} renovado y validado; ${SERVICIO} no estaba activo, no se recargo."
fi
