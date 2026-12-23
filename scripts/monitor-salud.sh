#!/usr/bin/env bash
# Monitor de salud, vencimientos y disco para GAMEA PKI (solo lectura sobre la
# CA y el portal; escribe únicamente estado e historial locales).
#
# - Umbrales de vencimiento: 30, 15, 7, 3, 1 y 0 días (WARN hasta 30; FAIL <=7).
# - Certificado de vida corta de step-ca (:9000, 24 h): se evalúa en horas
#   (WARN <=8 h, FAIL <=2 h) porque su renovación automática es a 2/3 de vida.
# - Deduplicación: una alerta por transición de estado (no repite cada ejecución).
# - Historial JSONL/TSV en STATE_DIR/history.log.
# - Sin credenciales SMTP/Telegram: por defecto imprime y registra; si se define
#   NOTIFY_CMD, el mensaje se pasa por stdin a ese comando (p. ej. mail/curl).
#
# Uso:
#   sudo bash scripts/monitor-salud.sh            # ejecución normal
#   sudo bash scripts/monitor-salud.sh --dry-run  # no escribe estado/historial
#
# Variables (todas opcionales):
#   DOMAIN=ssl.ca.elalto.gob.bo
#   STATE_DIR=/var/lib/gamea-pki-monitor
#   DISK_WARN_PERCENT=80  DISK_CRIT_PERCENT=90
#   MONITOR_TLS_ENDPOINTS="ssl.ca.elalto.gob.bo:443"
#   MONITOR_SHORT_LIVED_ENDPOINTS="ssl.ca.elalto.gob.bo:9000"
#   SHORT_LIVED_WARN_HOURS=8  SHORT_LIVED_FAIL_HOURS=2
#   MONITOR_CERT_FILES="/ruta/cert1.pem /ruta/cert2.crt"
#   NOTIFY_CMD="comando que lee el mensaje por stdin"
#
# Exit: 0 sin fallos, 1 con al menos un FAIL.
set -uo pipefail

DOMAIN="${DOMAIN:-ssl.ca.elalto.gob.bo}"
STATE_DIR="${STATE_DIR:-/var/lib/gamea-pki-monitor}"
STATE_FILE="${STATE_DIR}/state.tsv"
HISTORY_FILE="${STATE_DIR}/history.log"
PENDING_FILE="${STATE_DIR}/notify-pending.log"
DISK_WARN_PERCENT="${DISK_WARN_PERCENT:-80}"
DISK_CRIT_PERCENT="${DISK_CRIT_PERCENT:-90}"
MONITOR_TLS_ENDPOINTS="${MONITOR_TLS_ENDPOINTS-${DOMAIN}:443}"
MONITOR_SHORT_LIVED_ENDPOINTS="${MONITOR_SHORT_LIVED_ENDPOINTS-${DOMAIN}:9000}"
SHORT_LIVED_WARN_HOURS="${SHORT_LIVED_WARN_HOURS:-8}"
SHORT_LIVED_FAIL_HOURS="${SHORT_LIVED_FAIL_HOURS:-2}"
MONITOR_CERT_FILES="${MONITOR_CERT_FILES:-}"
NOTIFY_CMD="${NOTIFY_CMD:-}"

DRY_RUN=0
for arg in "$@"; do
  case "${arg}" in
    --dry-run) DRY_RUN=1 ;;
    -h|--help) sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Argumento no reconocido: ${arg}" >&2; exit 2 ;;
  esac
done

command -v curl >/dev/null 2>&1 || { echo "ERROR: falta curl" >&2; exit 2; }
command -v openssl >/dev/null 2>&1 || { echo "ERROR: falta openssl" >&2; exit 2; }
command -v df >/dev/null 2>&1 || { echo "ERROR: falta df" >&2; exit 2; }

NOW_ISO="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
FAILS=0
WARNS=0

if [[ "${DRY_RUN}" -eq 0 ]]; then
  mkdir -p "${STATE_DIR}" || { echo "ERROR: no se pudo crear ${STATE_DIR}" >&2; exit 2; }
  [[ -f "${STATE_FILE}" ]] || : > "${STATE_FILE}"
  chmod 0644 "${STATE_FILE}" 2>/dev/null || true
  [[ -f "${HISTORY_FILE}" ]] || : > "${HISTORY_FILE}"
fi

state_get() {
  local key="$1"
  [[ -f "${STATE_FILE}" ]] || { echo ""; return; }
  awk -F '\t' -v k="${key}" '$1 == k { print $2; found=1; exit } END { if (!found) print "" }' "${STATE_FILE}"
}

state_set() {
  local key="$1" status="$2" tmp
  [[ "${DRY_RUN}" -eq 1 ]] && return 0
  tmp="$(mktemp "${STATE_DIR}/state.XXXXXX")"
  if [[ -f "${STATE_FILE}" ]]; then
    awk -F '\t' -v k="${key}" '$1 != k' "${STATE_FILE}" > "${tmp}"
  fi
  printf '%s\t%s\t%s\n' "${key}" "${status}" "${NOW_ISO}" >> "${tmp}"
  chmod 0644 "${tmp}" 2>/dev/null || true
  mv -f "${tmp}" "${STATE_FILE}"
}

history_append() {
  local severity="$1" key="$2" status="$3" message="$4" line
  line="$(printf '%s\t%s\t%s\t%s\t%s' "${NOW_ISO}" "${severity}" "${key}" "${status}" "${message}")"
  if [[ "${DRY_RUN}" -eq 0 ]]; then
    printf '%s\n' "${line}" >> "${HISTORY_FILE}"
  fi
  printf '%s\n' "${line}"
}

notify_cmd() {
  local message="$1"
  [[ -n "${NOTIFY_CMD}" ]] || return 0
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    printf '[dry-run notify] %s\n' "${message}"
    return 0
  fi
  # El comando lo define el administrador en /etc/gamea-pki/monitor.env (600).
  if ! printf '%s\n' "${message}" | bash -c "${NOTIFY_CMD}" >/dev/null 2>&1; then
    echo "WARN: NOTIFY_CMD falló; el aviso se reintentará en la próxima ejecución" >&2
    printf '%s\n' "${message}" >> "${PENDING_FILE}"
  fi
}

# Reenvía juntos los avisos que no se pudieron entregar. Sin esto se perderían,
# porque la deduplicación no vuelve a emitir un estado ya registrado.
retry_pending() {
  [[ -n "${NOTIFY_CMD}" && "${DRY_RUN}" -eq 0 && -s "${PENDING_FILE}" ]] || return 0
  if bash -c "${NOTIFY_CMD}" < "${PENDING_FILE}" >/dev/null 2>&1; then
    : > "${PENDING_FILE}"
  else
    echo "WARN: NOTIFY_CMD sigue fallando; avisos pendientes en ${PENDING_FILE}" >&2
  fi
}

# emit <key> <future-status: ok|warn:<n>|fail:<n>|bad> <message>
emit() {
  local key="$1" status="$2" message="$3"
  local prev severity
  prev="$(state_get "${key}")"
  if [[ "${prev}" == "${status}" ]]; then
    return 0
  fi
  case "${status}" in
    ok) severity="INFO" ;;
    bad|fail:*) severity="FAIL" ;;
    warn:*) severity="WARN" ;;
    *) severity="INFO" ;;
  esac

  if [[ "${status}" == "ok" ]]; then
    if [[ -n "${prev}" && "${prev}" != "ok" ]]; then
      history_append "INFO" "${key}" "resolved" "RESUELTO (antes ${prev}): ${message}"
      notify_cmd "[GAMEA PKI] RESUELTO ${key}: ${message}"
    fi
    state_set "${key}" "ok"
    return 0
  fi

  history_append "${severity}" "${key}" "${status}" "${message}"
  notify_cmd "[GAMEA PKI][${severity}] ${key} (${status}): ${message}"
  state_set "${key}" "${status}"
}

http_code() {
  local code
  code="$(curl -k -sS -o /dev/null -w '%{http_code}' --max-time 10 --noproxy '*' "$1" 2>/dev/null || true)"
  echo "${code:-000}"
}

check_http() {
  local key="$1" url="$2" expected="$3" code
  code="$(http_code "${url}")"
  case " ${expected} " in
    *" ${code} "*) emit "${key}" "ok" "${url} respondió ${code}"; ;;
    *) FAILS=$((FAILS + 1)); emit "${key}" "bad" "${url} respondió ${code} (esperado ${expected})" ;;
  esac
}

retry_pending

# 1) Salud de CA y portal
CA_HEALTH_BODY="$(curl -k -sS --max-time 10 --noproxy '*' "https://${DOMAIN}:9000/health" 2>/dev/null || true)"
if [[ "${CA_HEALTH_BODY}" == *'"status":"ok"'* || "${CA_HEALTH_BODY}" == *'"status": "ok"'* ]]; then
  emit "health:ca-9000" "ok" "step-ca :9000/health responde status=ok"
else
  FAILS=$((FAILS + 1))
  emit "health:ca-9000" "bad" "step-ca :9000/health sin respuesta ok (${CA_HEALTH_BODY:-vacío})"
fi

check_http "http:portal-roots" "http://${DOMAIN}/roots.pem" "200"
check_http "https:portal-health" "https://${DOMAIN}/health" "200"
check_http "https:portal-root" "https://${DOMAIN}/" "200"
# /auth/ puede no existir si Authelia no está desplegado; 200/302 es lo esperado.
AUTH_CODE="$(http_code "https://${DOMAIN}/auth/")"
case "${AUTH_CODE}" in
  200|302) emit "health:authelia-auth" "ok" "/auth/ respondió ${AUTH_CODE}" ;;
  404)     emit "health:authelia-auth" "ok" "/auth/ no desplegado (404)" ;;
  *)       WARNS=$((WARNS + 1)); emit "health:authelia-auth" "warn:auth" "/auth/ respondió ${AUTH_CODE} (esperado 200/302)" ;;
esac

# 2) Disco raíz
DISK_PCT="$(df -P / | awk 'NR==2 { if (match($0, /[0-9]+%/)) { print substr($0, RSTART, RLENGTH-1) } }')"
if [[ ! "${DISK_PCT}" =~ ^[0-9]+$ ]]; then
  WARNS=$((WARNS + 1))
  emit "disk:root" "bad" "no se pudo leer el uso de disco de /"
elif (( DISK_PCT >= DISK_CRIT_PERCENT )); then
  FAILS=$((FAILS + 1))
  emit "disk:root" "fail:${DISK_CRIT_PERCENT}" "/ al ${DISK_PCT}% (crítico >= ${DISK_CRIT_PERCENT}%)"
elif (( DISK_PCT >= DISK_WARN_PERCENT )); then
  WARNS=$((WARNS + 1))
  emit "disk:root" "warn:${DISK_WARN_PERCENT}" "/ al ${DISK_PCT}% (aviso >= ${DISK_WARN_PERCENT}%)"
else
  emit "disk:root" "ok" "/ al ${DISK_PCT}%"
fi

# 3) Vencimientos de certificados
cert_bucket() {
  local days="$1" t
  if (( days <= 0 )); then echo "0"; return; fi
  for t in 0 1 3 7 15 30; do
    if (( days <= t )); then echo "${t}"; return; fi
  done
  echo ""
}

check_expiry() {
  local label="$1" end_date="$2" end_epoch now diff days bucket sev msg
  if [[ -z "${end_date}" ]]; then
    FAILS=$((FAILS + 1))
    emit "cert:${label}" "bad" "no se pudo obtener la fecha de vencimiento de ${label}"
    return
  fi
  if ! end_epoch="$(date -u -d "${end_date}" +%s 2>/dev/null)"; then
    FAILS=$((FAILS + 1))
    emit "cert:${label}" "bad" "fecha no parseable de ${label}: ${end_date}"
    return
  fi
  now="$(date -u +%s)"
  diff=$((end_epoch - now))
  if (( diff <= 0 )); then
    days=0
  else
    days=$(( (diff + 86399) / 86400 ))
  fi
  bucket="$(cert_bucket "${days}")"
  if [[ -z "${bucket}" ]]; then
    emit "cert:${label}" "ok" "${label} vence ${end_date} (${days} días)"
    return
  fi
  msg="${label} vence ${end_date} (${days} días restantes; umbral ${bucket})"
  if (( bucket <= 7 )); then
    sev="fail:${bucket}"
    FAILS=$((FAILS + 1))
  else
    sev="warn:${bucket}"
    WARNS=$((WARNS + 1))
  fi
  emit "cert:${label}" "${sev}" "${msg}"
}

check_short_expiry() {
  local label="$1" end_date="$2" end_epoch now diff hours sev msg
  if [[ -z "${end_date}" ]]; then
    FAILS=$((FAILS + 1))
    emit "cert:${label}" "bad" "no se pudo obtener la fecha de vencimiento de ${label}"
    return
  fi
  if ! end_epoch="$(date -u -d "${end_date}" +%s 2>/dev/null)"; then
    FAILS=$((FAILS + 1))
    emit "cert:${label}" "bad" "fecha no parseable de ${label}: ${end_date}"
    return
  fi
  now="$(date -u +%s)"
  diff=$((end_epoch - now))
  if (( diff <= 0 )); then
    hours=0
    msg="${label} ya venció (${end_date})"
    sev="fail:${SHORT_LIVED_FAIL_HOURS}"
    FAILS=$((FAILS + 1))
  else
    hours=$(( (diff + 3599) / 3600 ))
    msg="${label} vence ${end_date} (${hours} h restantes; vida corta)"
    if (( diff <= SHORT_LIVED_FAIL_HOURS * 3600 )); then
      sev="fail:${SHORT_LIVED_FAIL_HOURS}"
      FAILS=$((FAILS + 1))
    elif (( diff <= SHORT_LIVED_WARN_HOURS * 3600 )); then
      sev="warn:${SHORT_LIVED_WARN_HOURS}"
      WARNS=$((WARNS + 1))
    else
      emit "cert:${label}" "ok" "${msg}"
      return
    fi
  fi
  emit "cert:${label}" "${sev}" "${msg}"
}

# Endpoints TLS de vida normal (host:puerto)
for target in ${MONITOR_TLS_ENDPOINTS}; do
  host="${target%%:*}"
  port="${target##*:}"
  [[ "${host}" == "${port}" ]] && port=443
  end_date="$(timeout 10 openssl s_client -servername "${host}" -connect "${host}:${port}" </dev/null 2>/dev/null \
    | openssl x509 -noout -enddate 2>/dev/null | sed -n 's/^notAfter=//p' | head -n1)"
  check_expiry "${host}:${port}" "${end_date}"
done

# Endpoints TLS de vida corta (step-ca :9000 renueva a 2/3 de vida)
for target in ${MONITOR_SHORT_LIVED_ENDPOINTS}; do
  host="${target%%:*}"
  port="${target##*:}"
  [[ "${host}" == "${port}" ]] && port=443
  end_date="$(timeout 10 openssl s_client -servername "${host}" -connect "${host}:${port}" </dev/null 2>/dev/null \
    | openssl x509 -noout -enddate 2>/dev/null | sed -n 's/^notAfter=//p' | head -n1)"
  check_short_expiry "${host}:${port}" "${end_date}"
done

# Archivos PEM locales
for f in ${MONITOR_CERT_FILES}; do
  if [[ ! -r "${f}" ]]; then
    WARNS=$((WARNS + 1))
    emit "cert:file:${f}" "bad" "no se puede leer el certificado ${f}"
    continue
  fi
  end_date="$(openssl x509 -in "${f}" -noout -enddate 2>/dev/null | sed -n 's/^notAfter=//p' | head -n1)"
  check_expiry "file:${f}" "${end_date}"
done

# 4) Resumen
echo "== Resumen ${NOW_ISO}: FAIL=${FAILS} WARN=${WARNS} =="
if [[ "${DRY_RUN}" -eq 1 ]]; then
  echo "(dry-run: no se modificó ${STATE_FILE})"
else
  echo "Estado: ${STATE_FILE}; historial: ${HISTORY_FILE}"
fi
(( FAILS > 0 )) && exit 1
exit 0
