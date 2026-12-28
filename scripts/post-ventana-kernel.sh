#!/usr/bin/env bash
# Validación posterior a la ventana de kernel.
#
# Solo lectura. Comprueba que el host arrancó con el kernel objetivo, que Docker
# y los contenedores volvieron, y que portal, CA y Authelia siguen sanos.
#
# Uso:
#   sudo bash scripts/post-ventana-kernel.sh [WORK_DIR]
#   sudo bash scripts/post-ventana-kernel.sh --latest
#   sudo bash scripts/ventana-kernel.sh --check
#
# WORK_DIR es /var/backups/gamea-pki/ventana-kernel-<fecha>; sin argumento se
# usa el más reciente.

set -uo pipefail

BACKUP_ROOT="${BACKUP_ROOT:-/var/backups/gamea-pki}"
CERT_DIR="/data/coolify/proxy/certs"
DOMAIN="${DOMAIN:-ssl.ca.elalto.gob.bo}"

WORK="${1:-}"
if [[ "${WORK}" == "--latest" || -z "${WORK}" ]]; then
  WORK="$(ls -dt "${BACKUP_ROOT}"/ventana-kernel-* 2>/dev/null | head -n1 || true)"
fi
[[ -n "${WORK}" && -f "${WORK}/state.env" ]] \
  || { echo "No encuentro state.env en ${WORK:-<vacío>}." >&2; exit 2; }
# shellcheck disable=SC1091
source "${WORK}/state.env"

LOG="${WORK}/post-check.log"
if [[ -w "${WORK}" ]]; then
  : > "${LOG}"
else
  LOG="/dev/null"
fi

FAIL=0
WARN=0
say() { printf '%s\n' "$*"; printf '%s\n' "$*" >> "${LOG}"; }
section() { say ""; say "== $* =="; }
ok() { say "[OK]   $*"; }
warn() { say "[WARN] $*"; WARN=$((WARN + 1)); }
fail() { say "[FAIL] $*"; FAIL=$((FAIL + 1)); }
have() { command -v "$1" >/dev/null 2>&1; }

http_code() {
  local url="$1" port="$2"
  curl -k -sS -o /dev/null -w '%{http_code}' --max-time 10 --noproxy '*' \
    --resolve "${DOMAIN}:${port}:127.0.0.1" "${url}" 2>/dev/null || true
}

check_code() {
  local label="$1" url="$2" port="$3" expected="$4" code
  code="$(http_code "${url}" "${port}")"
  if [[ "${code}" == "${expected}" ]]; then
    ok "${label} -> ${code}"
  else
    fail "${label} -> ${code:-sin respuesta} (esperado ${expected})"
  fi
}

section "Ventana ${STAMP:-?}"
say "host: $(hostname 2>/dev/null || echo '?')"
say "fecha UTC: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
say "uptime: $(uptime -p 2>/dev/null || echo '?')"
say "respaldo previo: ${BACKUP_FILE:-?}"

section "Kernel"
RUNNING="$(uname -r)"
say "en ejecución: ${RUNNING}"
say "objetivo:     ${TARGET_KERNEL:-?}"
if [[ -n "${TARGET_KERNEL:-}" && "${RUNNING}" == "${TARGET_KERNEL}" ]]; then
  ok "arrancó con el kernel objetivo"
else
  fail "no arrancó con ${TARGET_KERNEL:-el kernel objetivo}; revisar GRUB"
fi
if [[ -f /var/run/reboot-required ]]; then
  warn "sigue existiendo /var/run/reboot-required; puede quedar otro reinicio pendiente"
else
  ok "sin reinicio pendiente por paquetes"
fi
if have needrestart; then
  say "needrestart (solo lista):"
  needrestart -r l 2>/dev/null | sed 's/^/  /' | tee -a "${LOG}" | head -n 30 || true
else
  warn "needrestart no disponible"
fi

section "Docker y contenedores"
if ! have docker || ! docker info >/dev/null 2>&1; then
  fail "Docker no responde"
else
  ok "Docker responde"
  running_names="$(docker ps --format '{{.Names}}' 2>/dev/null || true)"
  for name in gamea-step-ca gamea-step-db gamea-pki-portal; do
    if grep -Eq "^${name}(-|$)" <<<"${running_names}"; then
      ok "contenedor ${name} en ejecución"
    else
      fail "contenedor ${name} no está en ejecución"
    fi
  done
  if [[ "${AUTHELIA_EXPECTED:-0}" -eq 1 ]]; then
    if grep -qx 'gamea-authelia' <<<"${running_names}"; then
      ok "contenedor gamea-authelia en ejecución"
    else
      fail "gamea-authelia no volvió a arrancar"
    fi
  fi
  for name in gamea-pki-admin coolify-proxy-error-pages coolify-db; do
    if grep -Eq "^${name}(-|$)" <<<"${running_names}"; then
      ok "contenedor ${name} en ejecución"
    else
      fail "contenedor ${name} no está en ejecución (revisar colisión de IP en red coolify)"
    fi
  done
  admin_health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}no-health{{end}}' gamea-pki-admin 2>/dev/null || true)"
  if [[ "${admin_health}" == "healthy" ]]; then
    ok "gamea-pki-admin healthy"
  else
    fail "gamea-pki-admin no está healthy (${admin_health:-inexistente})"
  fi
  db_health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}no-health{{end}}' coolify-db 2>/dev/null || true)"
  if [[ "${db_health}" == "healthy" ]]; then
    ok "coolify-db healthy"
  else
    fail "coolify-db no está healthy (${db_health:-inexistente})"
  fi
  coolify_health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}no-health{{end}}' coolify 2>/dev/null || true)"
  if [[ "${coolify_health}" == "healthy" || "${coolify_health}" == "no-health" ]]; then
    ok "coolify (${coolify_health})"
  else
    fail "coolify no está healthy (${coolify_health:-inexistente})"
  fi
  check_static_ipam() {
    local name="$1" expected="$2" actual ipam
    actual="$(docker inspect -f '{{with index .NetworkSettings.Networks "coolify"}}{{.IPAddress}}{{end}}' "${name}" 2>/dev/null || true)"
    ipam="$(docker inspect -f '{{with index .NetworkSettings.Networks "coolify"}}{{with .IPAMConfig}}{{.IPv4Address}}{{end}}{{end}}' "${name}" 2>/dev/null || true)"
    if [[ "${actual}" == "${expected}" && "${ipam}" == "${expected}" ]]; then
      ok "${name}: IP ${actual} reservada estáticamente"
    else
      fail "${name}: IP ${actual:-?} / reserva ${ipam:-vacía}; se esperaba ${expected} reservada estáticamente"
    fi
  }
  check_static_ipam gamea-pki-admin 10.0.1.5
  if [[ "${AUTHELIA_EXPECTED:-0}" -eq 1 ]]; then
    check_static_ipam gamea-authelia 10.0.1.7
  fi
  docker ps --format '  {{.Names}}\t{{.Status}}' | tee -a "${LOG}"
  if [[ -f "${WORK}/docker-ps.before" ]]; then
    docker ps --format '{{.Names}}\t{{.Image}}' | sort > "${WORK}/docker-ps.after"
    if ! diff -u "${WORK}/docker-ps.before" "${WORK}/docker-ps.after" >> "${LOG}" 2>&1; then
      warn "cambió el conjunto de contenedores/imágenes respecto al estado previo (ver ${WORK}/docker-ps.after)"
    else
      ok "mismos contenedores e imágenes que antes del reinicio"
    fi
  fi
  failed="$(systemctl --failed --no-legend --no-pager 2>/dev/null || true)"
  if [[ -z "${failed}" ]]; then
    ok "sin unidades systemd fallidas"
  else
    say "${failed}"
    if grep -q 'docker.service' <<<"${failed}"; then
      fail "docker.service está en estado failed"
    else
      warn "hay unidades fallidas; revisar antes de cerrar la ventana"
    fi
  fi
fi

section "Espera de servicios (hasta 5 min)"
ready=0
for _ in $(seq 1 60); do
  portal="$(http_code "https://${DOMAIN}/health" 443)"
  ca="$(http_code "https://${DOMAIN}:9000/health" 9000)"
  if [[ "${portal}" == "200" && "${ca}" == "200" ]]; then
    ready=1
    break
  fi
  sleep 5
done
if [[ "${ready}" -eq 1 ]]; then
  ok "portal y CA responden"
else
  fail "portal/CA no respondieron tras 5 minutos"
fi

if [[ "${AUTHELIA_EXPECTED:-0}" -eq 1 ]]; then
  auth_ready=0
  for _ in $(seq 1 36); do
    code="$(http_code "https://${DOMAIN}/auth/" 443)"
    if [[ "${code}" == "200" ]]; then
      auth_ready=1
      break
    fi
    sleep 5
  done
  if [[ "${auth_ready}" -eq 1 ]]; then
    ok "Authelia /auth/ responde 200"
  else
    fail "Authelia /auth/ no responde 200 tras 3 minutos"
  fi
fi

section "Endpoints y certificado"
check_code "HTTP /" "http://${DOMAIN}/" 80 200
check_code "HTTPS /" "https://${DOMAIN}/" 443 200
check_code "HTTPS /roots.pem" "https://${DOMAIN}/roots.pem" 443 200
check_code "HTTPS /health" "https://${DOMAIN}/health" 443 200
check_code "HTTPS /1.0/health" "https://${DOMAIN}/1.0/health" 443 404
check_code "CA :9000/health" "https://${DOMAIN}:9000/health" 9000 200
check_code "HTTPS /admin/" "https://${DOMAIN}/admin/" 443 302
if [[ "${AUTHELIA_EXPECTED:-0}" -eq 1 ]]; then
  check_code "Authelia /auth/" "https://${DOMAIN}/auth/" 443 200
fi

cert_file="${CERT_DIR}/${DOMAIN}.crt"
if [[ -s "${cert_file}" ]]; then
  file_fp="$(openssl x509 -in "${cert_file}" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2 || true)"
  served_fp="$(timeout 10 openssl s_client -connect 127.0.0.1:443 -servername "${DOMAIN}" </dev/null 2>/dev/null \
    | openssl x509 -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2 || true)"
  if [[ -n "${file_fp}" && "${file_fp}" == "${served_fp}" ]]; then
    ok "Traefik sirve el certificado del archivo"
  else
    fail "el certificado servido no coincide con ${cert_file}"
  fi
  openssl x509 -in "${cert_file}" -noout -enddate 2>/dev/null | sed 's/^/  /' | tee -a "${LOG}" || true
else
  fail "no existe ${cert_file}"
fi

section "Hora y Coolify"
if have timedatectl; then
  sync="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)"
  if [[ "${sync}" == "yes" ]]; then
    ok "NTP sincronizado (TOTP depende de esto)"
  else
    fail "NTP no sincronizado (NTPSynchronized=${sync:-?}); TOTP puede fallar"
  fi
fi
coolify_code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 --noproxy '*' http://127.0.0.1:8000/ 2>/dev/null || true)"
if [[ "${coolify_code}" == "200" || "${coolify_code}" == "302" ]]; then
  ok "Coolify local responde (${coolify_code})"
else
  warn "Coolify local respondió ${coolify_code:-sin respuesta}; validar desde la estación"
fi

say ""
say "Resumen: FAIL=${FAIL} WARN=${WARN}"
say "Evidencia: ${LOG}"
if [[ "${FAIL}" -gt 0 ]]; then
  say "Ventana NO cerrada: corregir los FAIL antes de operar con normalidad."
  exit 1
fi
say "Ventana validada. Registrar uname -r, evidencia y hora en docs/18-ventana-kernel.md."
