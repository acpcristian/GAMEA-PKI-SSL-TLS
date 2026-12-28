#!/usr/bin/env bash
# Preflight de SOLO LECTURA para la ventana de kernel.
#
# No instala, reinicia ni modifica nada. Comprueba que el host está listo para
# pasar del kernel en ejecución al kernel instalado objetivo y que existen
# respaldo, conectividad y salud de CA/portal/Authelia.
#
# Uso:
#   sudo bash scripts/preflight-ventana-kernel.sh
#
# Variables opcionales:
#   DOMAIN=ssl.ca.elalto.gob.bo
#   TARGET_KERNEL=6.8.0-163-generic
#   BACKUP_DIR=/var/backups/gamea-pki
#   BACKUP_PASSPHRASE_FILE=/root/.config/gamea-pki/backup.pass
#   MAX_BACKUP_AGE_H=24

set -uo pipefail

DOMAIN="${DOMAIN:-ssl.ca.elalto.gob.bo}"
TARGET_KERNEL="${TARGET_KERNEL:-6.8.0-163-generic}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/gamea-pki}"
PASS_FILE="${BACKUP_PASSPHRASE_FILE:-/root/.config/gamea-pki/backup.pass}"
MAX_BACKUP_AGE_H="${MAX_BACKUP_AGE_H:-24}"
CERT_DIR="/data/coolify/proxy/certs"

FAIL=0
WARN=0

section() { printf '\n== %s ==\n' "$*"; }
ok() { printf '[OK]   %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; WARN=$((WARN + 1)); }
fail() { printf '[FAIL] %s\n' "$*"; FAIL=$((FAIL + 1)); }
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

section "Identidad, hora y herramientas"
if [[ "${EUID}" -eq 0 ]]; then
  ok "ejecutando como root"
else
  warn "no es root: dpkg, docker, systemctl y /boot pueden no leerse"
fi
printf 'host: %s\n' "$(hostname 2>/dev/null || echo '?')"
printf 'fecha UTC: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf 'uptime: %s\n' "$(uptime -p 2>/dev/null || echo '?')"
if [[ -n "${SSH_CLIENT:-}" ]]; then
  printf 'SSH client: %s\n' "${SSH_CLIENT%% *}"
else
  warn "sin SSH_CLIENT: ejecutar por SSH o consola con acceso de recuperación"
fi
if have timedatectl; then
  sync="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)"
  if [[ "${sync}" == "yes" ]]; then
    ok "NTP sincronizado"
  else
    warn "NTP no confirmado (NTPSynchronized=${sync:-?})"
  fi
fi
for cmd in curl openssl docker systemctl journalctl dpkg-query flock; do
  if have "${cmd}"; then
    ok "comando ${cmd}"
  else
    fail "falta el comando ${cmd}"
  fi
done

section "Kernel"
RUNNING_KERNEL="$(uname -r)"
printf 'en ejecución: %s\n' "${RUNNING_KERNEL}"
printf 'objetivo:     %s\n' "${TARGET_KERNEL}"
if [[ "${RUNNING_KERNEL}" == "${TARGET_KERNEL}" ]]; then
  warn "ya se está ejecutando el kernel objetivo; la ventana no sería necesaria"
fi
target_state="$(dpkg-query -W -f='${Status}' "linux-image-${TARGET_KERNEL}" 2>/dev/null || true)"
if [[ "${target_state}" == "install ok installed" ]]; then
  ok "paquete linux-image-${TARGET_KERNEL} instalado"
else
  warn "linux-image-${TARGET_KERNEL} no está instalado todavía; la ventana con --upgrade lo instala y sin --upgrade se bloqueará"
fi
if [[ -e "/boot/vmlinuz-${TARGET_KERNEL}" ]]; then
  ok "imagen /boot/vmlinuz-${TARGET_KERNEL} presente"
else
  warn "falta /boot/vmlinuz-${TARGET_KERNEL}; --upgrade debería crearla"
fi
printf 'kernels instalados:\n'
dpkg-query -W -f='  ${Package} ${Version} ${Status}\n' 'linux-image-*' 2>/dev/null \
  | grep -v 'deinstall' | sed 's/ install ok installed/ [instalado]/' || true
if [[ -f /var/run/reboot-required ]]; then
  ok "reinicio pendiente confirmado (/var/run/reboot-required)"
else
  warn "no existe /var/run/reboot-required; confirmar que el reinicio sigue siendo necesario"
fi
if [[ -f /var/run/reboot-required.pkgs ]]; then
  printf 'paquetes que lo piden:\n'
  sed 's/^/  /' /var/run/reboot-required.pkgs | head -n 20
fi
if have needrestart; then
  printf 'needrestart (solo lista):\n'
  needrestart -r l 2>/dev/null | sed 's/^/  /' | head -n 30 || true
else
  warn "needrestart no está disponible; no se puede listar servicios diferidos"
fi

section "Actualizaciones pendientes"
upgradable="$(apt list --upgradable 2>/dev/null | grep -c '\[upgradable\]' || true)"
printf 'paquetes actualizables (caché): %s\n' "${upgradable:-0}"
if [[ "${upgradable:-0}" -gt 0 ]]; then
  apt list --upgradable 2>/dev/null | grep '\[upgradable\]' | head -n 20 | sed 's/^/  /' || true
  warn "hay paquetes pendientes; la ventana puede aplicar upgrade con --upgrade"
else
  ok "sin paquetes actualizables en la caché actual"
fi

section "Docker y contenedores"
if have docker && docker info >/dev/null 2>&1; then
  ok "Docker responde"
  container_by_name() { docker ps -a --filter "name=^$1" --format '{{.Names}}' 2>/dev/null | head -n1 || true; }
  check_running() {
    local label="$1" prefix="$2" critical="$3" name state health
    name="$(container_by_name "${prefix}")"
    [[ -z "${name}" ]] && name="${prefix}"
    state="$(docker inspect -f '{{.State.Status}}' "${name}" 2>/dev/null || true)"
    health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}no-health{{end}}' "${name}" 2>/dev/null || true)"
    if [[ -z "${state}" ]]; then
      if [[ "${critical}" -eq 1 ]]; then
        fail "${label}: contenedor ${name} inexistente"
      else
        warn "${label}: contenedor ${name} inexistente"
      fi
    elif [[ "${state}" == "running" && ( "${health}" == "healthy" || "${health}" == "no-health" ) ]]; then
      ok "${label}: ${name} (${state}/${health})"
    else
      if [[ "${critical}" -eq 1 ]]; then
        fail "${label}: ${name} (${state}/${health})"
      else
        warn "${label}: ${name} (${state}/${health})"
      fi
    fi
  }
  check_running "CA" "gamea-step-ca" 1
  check_running "PostgreSQL" "gamea-step-db" 1
  check_running "Portal" "gamea-pki-portal" 1
  check_running "Authelia" "gamea-authelia" 0
  check_running "Panel admin" "gamea-pki-admin" 1
  check_running "Coolify error-pages" "coolify-proxy-error-pages" 1
  check_running "Coolify DB" "coolify-db" 1
  if docker ps --format '{{.Names}}' | grep -Eq 'coolify-proxy|traefik'; then
    ok "proxy Traefik presente"
  else
    warn "no se encontró coolify-proxy/traefik; validar topología antes del reinicio"
  fi
  docker ps --format '  {{.Names}}\t{{.Status}}' | head -n 20
else
  fail "Docker no responde"
fi

section "Reservas de IP en red coolify"
if have docker && docker info >/dev/null 2>&1; then
  while read -r cname expected; do
    actual="$(docker inspect -f '{{with index .NetworkSettings.Networks "coolify"}}{{.IPAddress}}{{end}}' "${cname}" 2>/dev/null || true)"
    ipam="$(docker inspect -f '{{with index .NetworkSettings.Networks "coolify"}}{{with .IPAMConfig}}{{.IPv4Address}}{{end}}{{end}}' "${cname}" 2>/dev/null || true)"
    if [[ "${actual}" == "${expected}" && "${ipam}" == "${expected}" ]]; then
      ok "${cname}: ${actual} con reserva estática"
    elif [[ -z "${actual}" ]]; then
      warn "${cname}: no conectado a la red coolify"
    elif [[ "${actual}" != "${expected}" ]]; then
      fail "${cname}: IP ${actual}, esperada ${expected}"
    else
      warn "${cname}: IP ${actual} sin reserva estática (IPAMConfig vacío); fijar antes del reinicio"
    fi
  done <<'EOF'
coolify-proxy-error-pages 10.0.1.2
coolify-db 10.0.1.3
coolify-redis 10.0.1.4
gamea-pki-admin 10.0.1.5
coolify-sentinel 10.0.1.6
gamea-authelia 10.0.1.7
coolify-proxy 10.0.1.8
coolify 10.0.1.9
EOF
else
  warn "no se pudieron validar las reservas de IP: Docker no responde"
fi

section "Endpoints y certificado"
check_code "HTTP /" "http://${DOMAIN}/" 80 200
check_code "HTTPS /" "https://${DOMAIN}/" 443 200
check_code "HTTPS /roots.pem" "https://${DOMAIN}/roots.pem" 443 200
check_code "HTTPS /health" "https://${DOMAIN}/health" 443 200
check_code "HTTPS /1.0/health" "https://${DOMAIN}/1.0/health" 443 404
check_code "CA :9000/health" "https://${DOMAIN}:9000/health" 9000 200
check_code "HTTPS /admin/" "https://${DOMAIN}/admin/" 443 302
printf '  /auth/  -> %s (200 esperado con Authelia desplegado)\n' "$(http_code "https://${DOMAIN}/auth/" 443)"

CERT="${CERT_DIR}/${DOMAIN}.crt"
if [[ -s "${CERT}" ]]; then
  ok "certificado presente: ${CERT}"
  openssl x509 -in "${CERT}" -noout -subject -issuer -enddate 2>/dev/null || warn "no se pudo leer el certificado"
  if openssl x509 -in "${CERT}" -noout -checkend $((7 * 86400)) >/dev/null 2>&1; then
    ok "vigente por más de 7 días"
  else
    fail "vence en 7 días o menos; renovar antes de reiniciar"
  fi
  if openssl x509 -in "${CERT}" -noout -checkend $((15 * 86400)) >/dev/null 2>&1; then
    ok "vigente por más de 15 días"
  else
    warn "vence en 15 días o menos; el timer de renovación debería resolverlo"
  fi
  SAN="$(openssl x509 -in "${CERT}" -noout -ext subjectAltName 2>/dev/null || true)"
  grep -q "DNS:${DOMAIN}" <<<"${SAN}" && ok "SAN DNS:${DOMAIN}" || fail "falta SAN DNS:${DOMAIN}"
else
  fail "no existe ${CERT}"
fi

section "Respaldo y espacio"
if [[ -r "${PASS_FILE}" ]]; then
  ok "passphrase legible: ${PASS_FILE}"
else
  fail "no se puede leer ${PASS_FILE}; la ventana no puede respaldar"
fi
LATEST="$(ls -t "${BACKUP_DIR}"/gamea-stepca-*.tar.gz.gpg 2>/dev/null | head -n1 || true)"
if [[ -n "${LATEST}" && -s "${LATEST}" ]]; then
  age_h=$(( ( $(date +%s) - $(stat -c %Y "${LATEST}") ) / 3600 ))
  printf 'respaldo más reciente: %s (%s h)\n' "$(basename "${LATEST}")" "${age_h}"
  if [[ "${age_h}" -le "${MAX_BACKUP_AGE_H}" ]]; then
    ok "respaldo reciente"
  else
    warn "respaldo con más de ${MAX_BACKUP_AGE_H} h; la ventana genera uno nuevo"
  fi
  [[ -f "${LATEST}.sha256" ]] && ok "checksum presente" || warn "falta ${LATEST}.sha256"
else
  warn "no hay respaldos en ${BACKUP_DIR}; la ventana generará el primero"
fi
boot_avail="$(df -P /boot 2>/dev/null | awk 'NR==2 {print $4}' || true)"
if [[ -n "${boot_avail}" ]]; then
  if [[ "${boot_avail}" -lt 102400 ]]; then
    fail "/boot con menos de 100 MB libres (${boot_avail} KB)"
  elif [[ "${boot_avail}" -lt 307200 ]]; then
    warn "/boot con menos de 300 MB libres (${boot_avail} KB)"
  else
    ok "/boot con espacio suficiente (${boot_avail} KB)"
  fi
fi
df -h / /var/lib/docker 2>/dev/null || df -h / || true
free -h 2>/dev/null || true

section "Systemd y Coolify local"
if have systemctl; then
  failed="$(systemctl --failed --no-legend --no-pager 2>/dev/null || true)"
  if [[ -z "${failed}" ]]; then
    ok "sin unidades fallidas"
  else
    printf '%s\n' "${failed}" | sed 's/^/  /'
    if grep -q 'docker.service' <<<"${failed}"; then
      fail "docker.service está en estado failed"
    else
      warn "hay unidades fallidas; revisar antes del reinicio"
    fi
  fi
fi
coolify_code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 --noproxy '*' http://127.0.0.1:8000/ 2>/dev/null || true)"
if [[ "${coolify_code}" == "200" || "${coolify_code}" == "302" ]]; then
  ok "Coolify local responde (${coolify_code})"
else
  warn "Coolify local respondió ${coolify_code:-sin respuesta}; validar después del reinicio"
fi

printf '\nResumen: FAIL=%d WARN=%d\n' "${FAIL}" "${WARN}"
if [[ "${FAIL}" -gt 0 ]]; then
  printf 'Preflight con fallos: NO abrir la ventana de kernel hasta corregirlos.\n'
  exit 1
fi
printf 'Preflight OK. Los WARN son puntos a revisar, no bloqueos.\n'
