#!/usr/bin/env bash
# Ventana P0 GAMEA PKI: aplica firewall etapa 1 e instala el timer de
# renovación TLS, con respaldo previo, validación y rollback automático.
#
# Clase C: cambiar firewall/TLS en producción. No ejecutar sin ventana,
# preflight y autorización expresa. Por defecto es dry-run.
#
# Uso:
#   sudo bash /root/gamea-pki/scripts/preflight-ventana-p0.sh
#   sudo bash /root/gamea-pki/scripts/ventana-p0.sh              # dry-run
#   sudo bash /root/gamea-pki/scripts/ventana-p0.sh --apply      # aplicar
#   sudo bash /root/gamea-pki/scripts/ventana-p0.sh --apply --test-renewal
#
# --test-renewal fuerza una emisión nueva después de instalar el timer.
# Es opcional: el timer ya queda activo y renueva cuando falten <=15 días.
#
# No despliega Authelia ni la app administrativa; eso es una ventana aparte.
# No reduce CA_CIDRS; eso requiere 7 días de logging y auditoría.

set -euo pipefail
umask 077

REPO_DIR="${REPO_DIR:-/root/gamea-pki}"
DOMAIN="${DOMAIN:-ssl.ca.elalto.gob.bo}"
BACKUP_ROOT="${BACKUP_ROOT:-/var/backups/gamea-pki}"
DYNAMIC_DIR="/data/coolify/proxy/dynamic"
CERT_DIR="/data/coolify/proxy/certs"
FIREWALL_UNIT="/etc/systemd/system/gamea-pki-firewall.service"
TLS_SERVICE="/etc/systemd/system/gamea-pki-portal-tls.service"
TLS_TIMER="/etc/systemd/system/gamea-pki-portal-tls.timer"

MODE="dry-run"
TEST_RENEWAL=0
WORK_DIR=""
COMPLETED=0
ARMED=0

log() { printf '[%s] %s\n' "$(date -u +%H:%M:%SZ)" "$*"; }
ok() { printf '[OK]   %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
die() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Uso:
  sudo bash scripts/ventana-p0.sh                 # dry-run
  sudo bash scripts/ventana-p0.sh --apply         # firewall etapa 1 + timer TLS
  sudo bash scripts/ventana-p0.sh --apply --test-renewal
  sudo bash scripts/ventana-p0.sh --help

Crea /var/backups/gamea-pki/ventana-p0-<fecha>/ con:
  - iptables-filter.rules
  - dynamic/ y certs/ (copia; contiene material sensible, directorio 0700)
  - unidades systemd previas
  - state.env y rollback.sh

Rollback: sudo bash /var/backups/gamea-pki/ventana-p0-<fecha>/rollback.sh
EOF
}

for arg in "$@"; do
  case "${arg}" in
    --apply) MODE="apply" ;;
    --dry-run) MODE="dry-run" ;;
    --test-renewal) TEST_RENEWAL=1 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Argumento no reconocido: %s\n' "${arg}" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ "${EUID}" -ne 0 ]]; then
  die "Ejecutar como root (sudo)."
fi
if [[ "${REPO_DIR}" != "/root/gamea-pki" ]]; then
  die "REPO_DIR debe ser /root/gamea-pki: las unidades systemd usan esa ruta."
fi
if [[ "${DOMAIN}" != "ssl.ca.elalto.gob.bo" ]]; then
  die "DOMAIN debe ser ssl.ca.elalto.gob.bo; no renombrar la CA."
fi
if [[ ! -d "${REPO_DIR}/.git" ]]; then
  die "No existe el repositorio ${REPO_DIR}."
fi
if [[ "$(git -C "${REPO_DIR}" rev-parse --abbrev-ref HEAD)" != "main" ]]; then
  die "El repositorio debe estar en main (no en una rama de trabajo)."
fi
if [[ -n "$(git -C "${REPO_DIR}" status --porcelain)" ]]; then
  die "El repositorio tiene cambios locales; commitear o stashear antes de la ventana."
fi
for f in \
  linux/systemd/gamea-pki-firewall.service \
  linux/systemd/gamea-pki-portal-tls.service \
  linux/systemd/gamea-pki-portal-tls.timer \
  linux/firewall-docker-user.sh \
  scripts/renovar-certificado-portal.sh \
  scripts/preflight-ventana-p0.sh; do
  [[ -e "${REPO_DIR}/${f}" ]] || die "Falta ${REPO_DIR}/${f}."
done
[[ -x "${REPO_DIR}/linux/firewall-docker-user.sh" ]] || die "firewall-docker-user.sh no es ejecutable."
[[ -d "${DYNAMIC_DIR}" ]] || die "No existe ${DYNAMIC_DIR}."
[[ -d "${CERT_DIR}" ]] || die "No existe ${CERT_DIR}."

log "Preflight de solo lectura..."
if ! bash "${REPO_DIR}/scripts/preflight-ventana-p0.sh"; then
  die "Preflight con fallos; no se aplica la ventana."
fi

if [[ "${MODE}" == "dry-run" ]]; then
  cat <<EOF

== Plan (dry-run; no se modifica nada) ==
1. Respaldo en ${BACKUP_ROOT}/ventana-p0-<fecha>/:
   - iptables-save -t filter
   - copia de ${DYNAMIC_DIR} y ${CERT_DIR}
   - unidades systemd previas (si existen)
   - state.env + rollback.sh
2. Instalar ${FIREWALL_UNIT} desde el repo.
   systemctl daemon-reload
   systemctl enable gamea-pki-firewall.service
   systemctl restart gamea-pki-firewall.service
3. Instalar ${TLS_SERVICE} y ${TLS_TIMER} desde el repo.
   systemctl daemon-reload
   systemctl enable --now gamea-pki-portal-tls.timer
   systemctl start gamea-pki-portal-tls.service
4. Validar portal/CA, cadena GAMEA-PKI y timer.
5. Dejar rollback en ${BACKUP_ROOT}/ventana-p0-<fecha>/rollback.sh

No se reduce CA_CIDRS. No se despliega Authelia.
Para aplicar: sudo bash ${REPO_DIR}/scripts/ventana-p0.sh --apply
EOF
  if [[ "${TEST_RENEWAL}" -eq 1 ]]; then
    printf 'Incluye prueba de renovación forzada: bash scripts/renovar-certificado-portal.sh --force\n'
  fi
  exit 0
fi

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
WORK_DIR="${BACKUP_ROOT}/ventana-p0-${STAMP}"
install -d -m 700 "${BACKUP_ROOT}" "${WORK_DIR}"

unit_exists() { [[ -f "$1" ]] && printf '1\n' || printf '0\n'; }
enabled_state() { systemctl is-enabled "$1" >/dev/null 2>&1 && printf '1\n' || printf '0\n'; }
active_state() { systemctl is-active "$1" >/dev/null 2>&1 && printf '1\n' || printf '0\n'; }

FIREWALL_UNIT_EXISTED="$(unit_exists "${FIREWALL_UNIT}")"
FIREWALL_WAS_ENABLED="$(enabled_state gamea-pki-firewall.service)"
FIREWALL_WAS_ACTIVE="$(active_state gamea-pki-firewall.service)"
TLS_SERVICE_EXISTED="$(unit_exists "${TLS_SERVICE}")"
TLS_TIMER_EXISTED="$(unit_exists "${TLS_TIMER}")"
TLS_TIMER_WAS_ENABLED="$(enabled_state gamea-pki-portal-tls.timer)"
TLS_TIMER_WAS_ACTIVE="$(active_state gamea-pki-portal-tls.timer)"

cat > "${WORK_DIR}/state.env" <<EOF
FIREWALL_UNIT_EXISTED=${FIREWALL_UNIT_EXISTED}
FIREWALL_WAS_ENABLED=${FIREWALL_WAS_ENABLED}
FIREWALL_WAS_ACTIVE=${FIREWALL_WAS_ACTIVE}
TLS_SERVICE_EXISTED=${TLS_SERVICE_EXISTED}
TLS_TIMER_EXISTED=${TLS_TIMER_EXISTED}
TLS_TIMER_WAS_ENABLED=${TLS_TIMER_WAS_ENABLED}
TLS_TIMER_WAS_ACTIVE=${TLS_TIMER_WAS_ACTIVE}
EOF

log "Respaldando estado previo en ${WORK_DIR}..."
iptables-save -t filter > "${WORK_DIR}/iptables-filter.rules"
[[ -s "${WORK_DIR}/iptables-filter.rules" ]] || die "El snapshot de iptables quedó vacío."
cp -a "${DYNAMIC_DIR}" "${WORK_DIR}/dynamic"
cp -a "${CERT_DIR}" "${WORK_DIR}/certs"
[[ -f "${FIREWALL_UNIT}" ]] && cp -a "${FIREWALL_UNIT}" "${WORK_DIR}/gamea-pki-firewall.service" || true
[[ -f "${TLS_SERVICE}" ]] && cp -a "${TLS_SERVICE}" "${WORK_DIR}/gamea-pki-portal-tls.service" || true
[[ -f "${TLS_TIMER}" ]] && cp -a "${TLS_TIMER}" "${WORK_DIR}/gamea-pki-portal-tls.timer" || true

cat > "${WORK_DIR}/rollback.sh" <<'ROLLBACK'
#!/usr/bin/env bash
set -euo pipefail
[[ "${EUID}" -eq 0 ]] || { echo "Ejecutar como root."; exit 1; }
STATE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${STATE_DIR}/state.env"

echo "== Rollback ventana P0 =="
systemctl disable --now gamea-pki-portal-tls.timer 2>/dev/null || true
systemctl stop gamea-pki-portal-tls.service 2>/dev/null || true
# No detener el firewall si ya estaba activo: al volver a arrancarlo se
# re-ejecutaría el script del repo y sobrescribiría el iptables restaurado.
if [[ "${FIREWALL_WAS_ACTIVE}" -eq 0 ]]; then
  systemctl stop gamea-pki-firewall.service 2>/dev/null || true
fi

if [[ "${TLS_TIMER_EXISTED}" -eq 1 && -f "${STATE_DIR}/gamea-pki-portal-tls.timer" ]]; then
  install -m 644 "${STATE_DIR}/gamea-pki-portal-tls.timer" /etc/systemd/system/gamea-pki-portal-tls.timer
else
  rm -f /etc/systemd/system/gamea-pki-portal-tls.timer
fi
if [[ "${TLS_SERVICE_EXISTED}" -eq 1 && -f "${STATE_DIR}/gamea-pki-portal-tls.service" ]]; then
  install -m 644 "${STATE_DIR}/gamea-pki-portal-tls.service" /etc/systemd/system/gamea-pki-portal-tls.service
else
  rm -f /etc/systemd/system/gamea-pki-portal-tls.service
fi
if [[ "${FIREWALL_UNIT_EXISTED}" -eq 1 && -f "${STATE_DIR}/gamea-pki-firewall.service" ]]; then
  install -m 644 "${STATE_DIR}/gamea-pki-firewall.service" /etc/systemd/system/gamea-pki-firewall.service
else
  rm -f /etc/systemd/system/gamea-pki-firewall.service
fi
systemctl daemon-reload

# Restaura la tabla filter exactamente como estaba antes de la ventana.
iptables-restore < "${STATE_DIR}/iptables-filter.rules"

if [[ "${FIREWALL_WAS_ENABLED}" -eq 1 ]]; then
  systemctl enable gamea-pki-firewall.service >/dev/null 2>&1 || true
else
  systemctl disable gamea-pki-firewall.service >/dev/null 2>&1 || true
fi
if [[ "${FIREWALL_WAS_ACTIVE}" -eq 1 ]]; then
  systemctl start gamea-pki-firewall.service >/dev/null 2>&1 || true
fi
if [[ "${TLS_TIMER_WAS_ENABLED}" -eq 1 ]]; then
  systemctl enable gamea-pki-portal-tls.timer >/dev/null 2>&1 || true
fi
if [[ "${TLS_TIMER_WAS_ACTIVE}" -eq 1 ]]; then
  systemctl start gamea-pki-portal-tls.timer >/dev/null 2>&1 || true
fi

echo "Rollback completado. Verificar desde la estación de administración:"
echo "  curl -k -I https://ssl.ca.elalto.gob.bo/"
echo "  curl -k -I https://ssl.ca.elalto.gob.bo:9000/health"
echo "  iptables -S GAMEA-PKI 2>/dev/null || true"
ROLLBACK
chmod 700 "${WORK_DIR}/rollback.sh"

on_exit() {
  local status=$?
  if [[ "${ARMED}" -eq 1 && "${COMPLETED}" -ne 1 ]]; then
    printf '\n[FAIL] Ventana incompleta (status %s); ejecutando rollback...\n' "${status}" >&2
    bash "${WORK_DIR}/rollback.sh" || true
  fi
  exit "${status}"
}
trap on_exit EXIT
trap 'exit 130' INT TERM
ARMED=1

check_http() {
  local label="$1" url="$2" port="$3" expected="$4"
  local code
  code="$(curl -k -sS -o /dev/null -w '%{http_code}' --max-time 10 --noproxy '*' \
    --resolve "${DOMAIN}:${port}:127.0.0.1" "${url}" 2>/dev/null || true)"
  if [[ "${code}" == "${expected}" ]]; then
    ok "${label} -> ${code}"
  else
    die "${label} -> ${code:-sin respuesta} (esperado ${expected})"
  fi
}

check_served_cert() {
  local cert="${CERT_DIR}/${DOMAIN}.crt"
  local file_fp served_fp
  file_fp="$(openssl x509 -in "${cert}" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2 || true)"
  served_fp="$(timeout 10 openssl s_client -connect 127.0.0.1:443 -servername "${DOMAIN}" </dev/null 2>/dev/null \
    | openssl x509 -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2 || true)"
  [[ -n "${file_fp}" && -n "${served_fp}" ]] || die "No se pudo comparar el certificado servido."
  [[ "${file_fp}" == "${served_fp}" ]] || die "Traefik no sirve el certificado de ${cert}."
  ok "Traefik sirve el certificado del archivo."
}

log "== Firewall etapa 1 =="
install -m 644 "${REPO_DIR}/linux/systemd/gamea-pki-firewall.service" "${FIREWALL_UNIT}"
systemctl daemon-reload
systemctl enable gamea-pki-firewall.service
systemctl restart gamea-pki-firewall.service

firewall_rules="$(iptables -S GAMEA-PKI)"
grep -q 'GAMEA-PKI-9000' <<<"${firewall_rules}" || die "Falta la regla de logging GAMEA-PKI-9000."
grep -q -- '-j DROP' <<<"${firewall_rules}" || die "Falta el DROP por defecto en GAMEA-PKI."
iptables -C DOCKER-USER -j GAMEA-PKI || die "GAMEA-PKI no está enganchada a DOCKER-USER."
ok "Cadena GAMEA-PKI aplicada y enganchada."

check_http "HTTP /" "http://${DOMAIN}/" 80 200
check_http "HTTPS /" "https://${DOMAIN}/" 443 200
check_http "HTTPS /roots.pem" "https://${DOMAIN}/roots.pem" 443 200
check_http "HTTPS /health" "https://${DOMAIN}/health" 443 200
check_http "HTTPS /1.0/health" "https://${DOMAIN}/1.0/health" 443 404
check_http "CA :9000/health" "https://${DOMAIN}:9000/health" 9000 200
check_served_cert

coolify_code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 --noproxy '*' http://127.0.0.1:8000/ 2>/dev/null || true)"
if [[ "${coolify_code}" == "200" || "${coolify_code}" == "302" ]]; then
  ok "Coolify local responde (${coolify_code})."
else
  warn "Coolify local respondió ${coolify_code:-sin respuesta}; validar desde la estación de administración."
fi
warn "Validar desde OTRO equipo: UI Coolify (8000) permitida solo desde ADMIN_CIDRS; SSH no se toca."

log "== Timer de renovación TLS =="
install -m 644 "${REPO_DIR}/linux/systemd/gamea-pki-portal-tls.service" "${TLS_SERVICE}"
install -m 644 "${REPO_DIR}/linux/systemd/gamea-pki-portal-tls.timer" "${TLS_TIMER}"
systemctl daemon-reload
systemctl enable --now gamea-pki-portal-tls.timer
systemctl start gamea-pki-portal-tls.service
systemctl is-enabled --quiet gamea-pki-portal-tls.timer || die "El timer no quedó habilitado."
systemctl is-active --quiet gamea-pki-portal-tls.timer || die "El timer no quedó activo."
result="$(systemctl show -p Result --value gamea-pki-portal-tls.service)"
[[ "${result}" == "success" ]] || die "El servicio TLS terminó con Result=${result}."
journalctl -u gamea-pki-portal-tls.service -n 20 --no-pager 2>/dev/null || true
ok "Timer habilitado y servicio ejecutado."

if [[ "${TEST_RENEWAL}" -eq 1 ]]; then
  log "== Prueba de renovación forzada =="
  bash "${REPO_DIR}/scripts/renovar-certificado-portal.sh" --force
  check_served_cert
  check_http "HTTPS / (post-renovación)" "https://${DOMAIN}/" 443 200
  check_http "CA :9000/health (post-renovación)" "https://${DOMAIN}:9000/health" 9000 200
fi

log "== Validación final =="
check_http "HTTP /" "http://${DOMAIN}/" 80 200
check_http "HTTPS /" "https://${DOMAIN}/" 443 200
check_http "HTTPS /roots.pem" "https://${DOMAIN}/roots.pem" 443 200
check_http "HTTPS /health" "https://${DOMAIN}/health" 443 200
check_http "HTTPS /1.0/health" "https://${DOMAIN}/1.0/health" 443 404
check_http "CA :9000/health" "https://${DOMAIN}:9000/health" 9000 200
check_served_cert
rules="$(iptables -S GAMEA-PKI 2>/dev/null || true)"
wan_if="$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')"
wan_if="${wan_if:-ens160}"
grep -Eq -- "-i ${wan_if} .*--ctstate NEW .* -j DROP" <<<"${rules}" \
  || die "Falta el DROP por defecto para TCP nuevo en ${wan_if}."
grep -Fq -- '--dports 8000,8080,6001,6002' <<<"${rules}" \
  || die "Falta la regla ADMIN_PORTS en GAMEA-PKI."
grep -q 'GAMEA-PKI-9000' <<<"${rules}" \
  || die "Falta el logging GAMEA-PKI-9000 en GAMEA-PKI."
systemctl is-active --quiet gamea-pki-portal-tls.timer || die "El timer dejó de estar activo."
ok "Validación final completada."

COMPLETED=1
trap - EXIT INT TERM
cat <<EOF

== Ventana P0 completada ==
Respaldo y rollback: ${WORK_DIR}
Rollback: sudo bash ${WORK_DIR}/rollback.sh

Siguiente:
1. Validar desde la estación de administración: Coolify 8000, portal 443, CA 9000.
2. Mantener el logging GAMEA-PKI-9000 unos 7 días.
3. Ejecutar scripts/auditoria-9000.sh e inventariar antes de reducir CA_CIDRS.
4. Abrir ventana separada para Authelia y luego la app administrativa.
No se modificó CA_CIDRS ni se desplegó Authelia.
EOF
