#!/usr/bin/env bash
# Preflight de SOLO LECTURA para la ventana P0 (firewall + renovación TLS).
#
# No crea, modifica ni elimina nada. Imprime evidencia para decidir si es
# seguro abrir la ventana. Los WARN son estado esperado antes de la ventana
# (por ejemplo, firewall aún no aplicado) o puntos a revisar.
#
# Uso:
#   sudo bash /root/gamea-pki/scripts/preflight-ventana-p0.sh
#
# Variables opcionales:
#   DOMAIN=ssl.ca.elalto.gob.bo
#   REPO_DIR=/root/gamea-pki

set -uo pipefail

DOMAIN="${DOMAIN:-ssl.ca.elalto.gob.bo}"
REPO_DIR="${REPO_DIR:-/root/gamea-pki}"
DYNAMIC_DIR="/data/coolify/proxy/dynamic"
CERT_DIR="/data/coolify/proxy/certs"
FIREWALL_UNIT="/etc/systemd/system/gamea-pki-firewall.service"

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
  local label="$1" url="$2" port="$3" expected="$4"
  local code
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
  warn "no es root: iptables, systemd y journalctl pueden fallar"
fi
printf 'host: %s\n' "$(hostname 2>/dev/null || echo '?')"
printf 'fecha UTC: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf 'default route: %s\n' "$(ip route show default 2>/dev/null || echo '?')"
if [[ -n "${SSH_CLIENT:-}" ]]; then
  printf 'SSH client: %s\n' "${SSH_CLIENT%% *}"
else
  warn "sin SSH_CLIENT; ejecutar por SSH o validar ADMIN_CIDRS desde consola"
fi
if have timedatectl; then
  sync="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)"
  if [[ "${sync}" == "yes" ]]; then
    ok "NTP sincronizado"
  else
    warn "NTP no confirmado (NTPSynchronized=${sync:-?})"
  fi
  printf 'zona: %s\n' "$(timedatectl show -p Timezone --value 2>/dev/null || echo '?')"
fi

for cmd in curl openssl docker git ip iptables iptables-save iptables-restore systemctl journalctl flock timeout; do
  if have "${cmd}"; then
    ok "comando ${cmd}"
  else
    fail "falta el comando ${cmd}"
  fi
done
ipv6_global="$(ip -6 addr show scope global 2>/dev/null || true)"
if grep -Eq 'inet6 [23][0-9a-f]{3}:' <<<"${ipv6_global}"; then
  fail "hay IPv6 global público; el firewall es IPv4. Replicar reglas en ip6tables o deshabilitar IPv6 antes de la ventana."
elif grep -q 'inet6' <<<"${ipv6_global}"; then
  warn "hay IPv6 no público (ULA); el firewall IPv4 no lo cubre. Revisar si Docker publica puertos en IPv6."
else
  ok "sin IPv6 global (firewall IPv4 suficiente)"
fi

section "Repositorio"
if [[ -d "${REPO_DIR}/.git" ]]; then
  ok "repositorio ${REPO_DIR}"
  branch="$(git -C "${REPO_DIR}" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
  printf '  branch: %s\n' "${branch}"
  printf '  commit: %s\n' "$(git -C "${REPO_DIR}" rev-parse --short HEAD 2>/dev/null || echo '?')"
  if [[ "${branch}" != "main" ]]; then
    warn "rama ${branch}: la ventana exige main; cambiar antes de --apply"
  fi
  if [[ -n "$(git -C "${REPO_DIR}" status --porcelain 2>/dev/null || true)" ]]; then
    warn "repositorio con cambios locales; revisar antes de aplicar"
  else
    ok "repositorio limpio"
  fi
else
  fail "no existe ${REPO_DIR}/.git"
fi

section "Docker y contenedores"
if have docker; then
  if docker info >/dev/null 2>&1; then
    ok "Docker responde"
  else
    fail "Docker no responde"
  fi

  # Coolify puede prefijar/sufijar los nombres del compose. No usar inspect por
  # nombre exacto: descubrir por puerto/label y mostrar el nombre real.
  container_by_name() { docker ps --filter "name=$1" --format '{{.Names}}' 2>/dev/null | head -n1 || true; }
  container_by_publish() { docker ps --filter "publish=$1" --format '{{.Names}}' 2>/dev/null | head -n1 || true; }
  container_by_label() { docker ps --filter "label=$1" --format '{{.Names}}' 2>/dev/null | head -n1 || true; }

  CA_NAME="$(container_by_name gamea-step-ca)"
  [[ -n "${CA_NAME}" ]] || CA_NAME="$(container_by_publish 9000)"
  DB_NAME="$(container_by_name gamea-step-db)"
  [[ -n "${DB_NAME}" ]] || DB_NAME="$(docker ps --filter ancestor=postgres:16-alpine --format '{{.Names}}' 2>/dev/null | head -n1 || true)"
  PORTAL_NAME="$(container_by_name gamea-pki-portal)"
  [[ -n "${PORTAL_NAME}" ]] || PORTAL_NAME="$(container_by_label 'traefik.http.routers.portal-https-docker.rule')"

  check_container() {
    local label="$1" name="$2" critical="$3" info state health
    if [[ -z "${name}" ]]; then
      if [[ "${critical}" -eq 1 ]]; then
        fail "no se encontró el contenedor ${label} local (¿nombre distinto? ¿host remoto?)"
      else
        warn "no se encontró el contenedor ${label} local; validar topología, no bloquea firewall/TLS"
      fi
      return
    fi
    info="$(docker inspect -f '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}no-health{{end}}' "${name}" 2>/dev/null || true)"
    if [[ -z "${info}" ]]; then
      if [[ "${critical}" -eq 1 ]]; then
        fail "contenedor ${label} (${name}) no existe"
      else
        warn "contenedor ${label} (${name}) no existe"
      fi
      return
    fi
    state="${info%%|*}"
    health="${info##*|}"
    if [[ "${state}" == "running" && ( "${health}" == "healthy" || "${health}" == "no-health" ) ]]; then
      ok "${label}: ${name} (${state}/${health})"
    else
      if [[ "${critical}" -eq 1 ]]; then
        fail "${label}: ${name} (${state}/${health})"
      else
        warn "${label}: ${name} (${state}/${health})"
      fi
    fi
  }

  check_container "CA" "${CA_NAME}" 1
  check_container "DB" "${DB_NAME}" 0
  check_container "Portal" "${PORTAL_NAME}" 0

  proxy="$(docker ps --format '{{.Names}}' 2>/dev/null | grep -Ex 'coolify-proxy' | head -n1 || true)"
  if [[ -z "${proxy}" ]]; then
    proxy="$(docker ps --format '{{.Names}}' 2>/dev/null | grep -E 'coolify-proxy|traefik' | grep -v 'error-pages' | head -n1 || true)"
  fi
  if [[ -n "${proxy}" ]]; then
    ok "proxy Traefik/Coolify: ${proxy}"
  else
    any_proxy="$(docker ps --format '{{.Names}}' 2>/dev/null | grep -E 'coolify-proxy|traefik' | head -n1 || true)"
    if [[ -n "${any_proxy}" ]]; then
      warn "solo se encontró ${any_proxy}; validar proxy principal y routers"
    else
      warn "no se encontró contenedor coolify-proxy/traefik; endpoints 200 pero validar topología"
    fi
  fi

  if [[ -n "${CA_NAME}" ]] && docker exec "${CA_NAME}" test -s /home/step/secrets/clientes-password 2>/dev/null; then
    ok "password del provisioner clientes presente"
  else
    warn "no se pudo verificar /home/step/secrets/clientes-password; --test-renewal lo comprobará"
  fi
else
  fail "Docker no está disponible"
fi

section "Endpoints del portal y de la CA"
check_code "HTTP /" "http://${DOMAIN}/" 80 200
check_code "HTTPS /" "https://${DOMAIN}/" 443 200
check_code "HTTPS /roots.pem" "https://${DOMAIN}/roots.pem" 443 200
check_code "HTTPS /health" "https://${DOMAIN}/health" 443 200
check_code "HTTPS /1.0/health" "https://${DOMAIN}/1.0/health" 443 404
check_code "CA :9000/health" "https://${DOMAIN}:9000/health" 9000 200

printf '  /auth/  -> %s (index del portal o 404 sin Authelia; login después)\n' "$(http_code "https://${DOMAIN}/auth/" 443)"
printf '  /admin/ -> %s (index del portal o 404 sin router admin; 302/401 cuando exista app)\n' "$(http_code "https://${DOMAIN}/admin/" 443)"

section "Certificado del portal"
CERT="${CERT_DIR}/${DOMAIN}.crt"
KEY="${CERT_DIR}/${DOMAIN}.key"
if [[ -s "${CERT}" ]]; then
  ok "certificado presente: ${CERT}"
  openssl x509 -in "${CERT}" -noout -subject -issuer -enddate 2>/dev/null || fail "no se pudo leer el certificado"
  if openssl x509 -in "${CERT}" -noout -checkend $((20 * 86400)) >/dev/null 2>&1; then
    ok "vigente por más de 20 días"
  else
    warn "vence en 20 días o menos; revisar renovación"
  fi
  SAN="$(openssl x509 -in "${CERT}" -noout -ext subjectAltName 2>/dev/null || true)"
  if grep -q "DNS:${DOMAIN}" <<<"${SAN}"; then
    ok "SAN DNS:${DOMAIN}"
  else
    fail "falta SAN DNS:${DOMAIN}"
  fi
  if grep -q 'IP Address' <<<"${SAN}"; then
    fail "el certificado contiene SAN de IP"
  else
    ok "sin SAN de IP"
  fi
  if [[ -s "${KEY}" ]]; then
    perms="$(stat -c '%a %U:%G' "${KEY}" 2>/dev/null || true)"
    printf '  clave: %s (contenido no se imprime)\n' "${perms:-?}"
    case "${perms}" in
      600*) ok "permisos de clave 600" ;;
      640*) warn "permisos de clave 640; revisar grupo" ;;
      *) fail "permisos de clave no restrictivos: ${perms:-?}" ;;
    esac
  else
    fail "no existe ${KEY}"
  fi
  FILE_FP="$(openssl x509 -in "${CERT}" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2 || true)"
  SERVED_FP="$(timeout 10 openssl s_client -connect 127.0.0.1:443 -servername "${DOMAIN}" </dev/null 2>/dev/null \
    | openssl x509 -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2 || true)"
  if [[ -n "${SERVED_FP}" && "${SERVED_FP}" == "${FILE_FP}" ]]; then
    ok "Traefik sirve el certificado del archivo"
  else
    fail "el certificado servido no coincide con ${CERT}"
  fi
else
  fail "no existe ${CERT}"
fi

section "Firewall (DOCKER-USER)"
if have iptables && iptables -S DOCKER-USER >/dev/null 2>&1; then
  ok "cadena DOCKER-USER existe"
  if iptables -S GAMEA-PKI >/dev/null 2>&1; then
    ok "cadena GAMEA-PKI existe"
    rules="$(iptables -S GAMEA-PKI 2>/dev/null || true)"
    printf '%s\n' "${rules}"
    if iptables -C DOCKER-USER -j GAMEA-PKI 2>/dev/null; then
      ok "DOCKER-USER -> GAMEA-PKI"
    else
      warn "GAMEA-PKI existe pero no está enganchada a DOCKER-USER"
    fi

    wan_if="$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')"
    wan_if="${wan_if:-ens160}"
    if grep -Eq -- "-i ${wan_if} .*--ctstate NEW .* -j DROP" <<<"${rules}"; then
      ok "DROP por defecto para TCP nuevo en ${wan_if}"
    else
      warn "cadena sin DROP por defecto (parece versión anterior); la ventana la reemplazará"
    fi

    admin_ports="$(sed -n 's/^Environment="ADMIN_PORTS=\(.*\)"$/\1/p' "${FIREWALL_UNIT}" 2>/dev/null | tail -n1 || true)"
    admin_ports="${admin_ports:-8000,8080,6001,6002}"
    if grep -Fq -- "--dports ${admin_ports}" <<<"${rules}"; then
      ok "regla ADMIN_PORTS (${admin_ports})"
    else
      warn "sin regla ADMIN_PORTS (${admin_ports}); esos puertos siguen accesibles; la ventana los restringirá"
    fi

    if grep -q 'GAMEA-PKI-9000' <<<"${rules}"; then
      ok "logging de intentos a la CA (GAMEA-PKI-9000)"
    else
      warn "sin logging GAMEA-PKI-9000; la ventana lo agregará para la etapa 2"
    fi
  else
    warn "GAMEA-PKI no aplicada (esperado antes de la ventana)"
  fi
else
  warn "no se pudo leer DOCKER-USER (¿root? ¿Docker activo?)"
fi

if [[ -f "${FIREWALL_UNIT}" ]]; then
  printf '  unidad instalada; variables efectivas:\n'
  grep -E '^Environment="(WAN_IF|PORTAL_PORTS|PORTAL_CIDRS|CA_PORTS|CA_CIDRS|LOG_CA|ADMIN_PORTS|ADMIN_CIDRS)=' "${FIREWALL_UNIT}" \
    | sed 's/^/    /' || true
  grep -q '^Environment="ADMIN_CIDRS=' "${FIREWALL_UNIT}" \
    || warn "unidad sin ADMIN_CIDRS; la ventana instalará la versión actual"
  grep -q '^Environment="LOG_CA=' "${FIREWALL_UNIT}" \
    || warn "unidad sin LOG_CA; la ventana instalará la versión actual"
else
  warn "unidad ${FIREWALL_UNIT} no instalada (esperado antes de la ventana)"
fi

section "Systemd: firewall y timer"
for unit in gamea-pki-firewall.service gamea-pki-portal-tls.timer; do
  enabled="$(systemctl is-enabled "${unit}" 2>/dev/null || true)"
  active="$(systemctl is-active "${unit}" 2>/dev/null || true)"
  printf '  %s: enabled=%s active=%s\n' "${unit}" "${enabled:-?}" "${active:-?}"
  if [[ "${unit}" == "gamea-pki-portal-tls.timer" && "${enabled}" == "not-found" ]]; then
    warn "timer de renovación TLS no instalado; la ventana lo instalará"
  fi
done
if have systemctl; then
  systemctl list-timers --all --no-pager 2>/dev/null | grep -E 'NEXT|gamea-pki' || true
fi

section "Logging de 9000"
if have journalctl; then
  count="$(journalctl -k --since '24 hours ago' --no-pager 2>/dev/null | grep -c 'GAMEA-PKI-9000' || true)"
  printf '  eventos GAMEA-PKI-9000 en 24h: %s\n' "${count:-0}"
fi

section "Configuración dinámica de Traefik"
if [[ -d "${DYNAMIC_DIR}" ]]; then
  ok "directorio ${DYNAMIC_DIR}"
  find "${DYNAMIC_DIR}" -maxdepth 1 -type f -printf '  %f\n' 2>/dev/null || true
  if [[ -f "${DYNAMIC_DIR}/custom-certificates.yaml" ]] && \
     grep -Eq 'routers:|portal-https' "${DYNAMIC_DIR}/custom-certificates.yaml"; then
    warn "custom-certificates.yaml contiene routers; revisar router manual antiguo (docs/15)"
  else
    ok "custom-certificates.yaml sin router manual (o ausente)"
  fi
else
  fail "no existe ${DYNAMIC_DIR}"
fi

section "Capacidad y respaldos"
df -h / /var/lib/docker 2>/dev/null || df -h / || true
free -h 2>/dev/null || true
if [[ -d /var/backups/gamea-pki ]]; then
  printf '  respaldos recientes:\n'
  find /var/backups/gamea-pki -maxdepth 1 -mindepth 1 -printf '%T@ %f\n' 2>/dev/null \
    | sort -rn | head -n 10 | cut -d' ' -f2- | sed 's/^/    /' || true
else
  warn "no existe /var/backups/gamea-pki (se crea en la ventana)"
fi
timers="$(systemctl list-timers --all --no-pager 2>/dev/null || true)"
if grep -q 'gamea-pki-backup.timer' <<<"${timers}"; then
  ok "timer de respaldo gamea-pki-backup.timer presente"
else
  warn "no se encontró gamea-pki-backup.timer; verificar respaldo manual de la CA antes de la ventana"
fi

section "Puertos publicados"
if have ss; then
  ss -lntp 2>/dev/null | awk 'NR==1 || $4 ~ /:(80|443|8000|8080|9000|6001|6002)$/' || true
  listen="$(ss -ltn 2>/dev/null || true)"
  if grep -Eq ':(8000|8080|6001|6002)([[:space:]]|$)' <<<"${listen}"; then
    warn "puertos administrativos publicados; confirmar que la estación está en ADMIN_CIDRS antes de aplicar"
  fi
else
  warn "ss no disponible"
fi

printf '\nResumen: FAIL=%d WARN=%d\n' "${FAIL}" "${WARN}"
if [[ "${FAIL}" -gt 0 ]]; then
  printf 'Preflight con fallos: NO abrir la ventana hasta corregirlos.\n'
  exit 1
fi
printf 'Preflight OK. Los WARN son estado esperado o puntos a revisar.\n'
