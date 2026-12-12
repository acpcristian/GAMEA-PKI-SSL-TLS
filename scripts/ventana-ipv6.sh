#!/usr/bin/env bash
# Ventana IPv6 GAMEA PKI: bloquea ADMIN_PORTS (8000,8080,6001,6002) sobre
# IPv6 en DOCKER-USER e INPUT, con respaldo, validación y rollback.
#
# Clase C: cambia el firewall en producción. No ejecutar sin ventana,
# preflight y autorización expresa. Por defecto es dry-run.
#
# Uso:
#   sudo bash /root/gamea-pki/scripts/ventana-ipv6.sh            # dry-run
#   sudo bash /root/gamea-pki/scripts/ventana-ipv6.sh --apply    # aplicar
#   sudo bash /root/gamea-pki/scripts/ventana-ipv6.sh --help
#
# No modifica IPv4, portal/CA, CA_CIDRS ni SSH. No cambia la red Docker.
# El cierre estructural (quitar EnableIPv6 de la red "coolify") es otra ventana
# con reinicio de contenedores.

set -euo pipefail
umask 077

REPO_DIR="${REPO_DIR:-/root/gamea-pki}"
DOMAIN="${DOMAIN:-ssl.ca.elalto.gob.bo}"
BACKUP_ROOT="${BACKUP_ROOT:-/var/backups/gamea-pki}"
UNIT="/etc/systemd/system/gamea-pki-firewall6.service"
WAN_IF="${WAN_IF:-ens160}"
ADMIN_PORTS="8000,8080,6001,6002"

MODE="dry-run"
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
  sudo bash scripts/ventana-ipv6.sh            # dry-run
  sudo bash scripts/ventana-ipv6.sh --apply    # aplicar
  sudo bash scripts/ventana-ipv6.sh --help

Crea /var/backups/gamea-pki/ventana-ipv6-<fecha>/ con:
  - ip6tables-filter.rules (snapshot exacto)
  - iptables-filter.rules (evidencia; IPv4 no se modifica)
  - listeners.txt, unidad previa (si existe), state.env y rollback.sh

Rollback: sudo bash /var/backups/gamea-pki/ventana-ipv6-<fecha>/rollback.sh
EOF
}

for arg in "$@"; do
  case "${arg}" in
    --apply) MODE="apply" ;;
    --dry-run) MODE="dry-run" ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Argumento no reconocido: %s\n' "${arg}" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ "${EUID}" -ne 0 ]]; then
  die "Ejecutar como root (sudo)."
fi
if [[ "${REPO_DIR}" != "/root/gamea-pki" ]]; then
  die "REPO_DIR debe ser /root/gamea-pki: la unidad systemd usa esa ruta."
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
for f in linux/firewall-ipv6.sh linux/systemd/gamea-pki-firewall6.service; do
  [[ -e "${REPO_DIR}/${f}" ]] || die "Falta ${REPO_DIR}/${f}."
done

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

log "Preflight de solo lectura..."
for cmd in ip6tables ip6tables-save ip6tables-restore iptables ss curl systemctl ip; do
  command -v "${cmd}" >/dev/null 2>&1 || die "Falta el comando ${cmd}."
done
ok "herramientas presentes"

if ! ip6tables -S DOCKER-USER >/dev/null 2>&1; then
  die "La cadena DOCKER-USER IPv6 no existe; ¿Docker con ip6tables está iniciado?"
fi
ok "DOCKER-USER IPv6 presente"

if ip -6 addr show dev "${WAN_IF}" scope global 2>/dev/null | grep -q 'inet6'; then
  die "Hay IPv6 global/ULA en ${WAN_IF}: replicar primero las reglas completas de portal/CA (docs/10) antes de esta ventana."
fi
ok "sin IPv6 global en ${WAN_IF} (solo link-local)"

if ss -lntp 2>/dev/null | grep -Eq '\[::\]:(8000|8080|6001|6002)\b'; then
  ok "ADMIN_PORTS escuchan en [::]; esta ventana los filtra"
else
  warn "no se observan listeners [::] de ADMIN_PORTS; se aplica igual (defensa a futuro)"
fi

check_http "HTTP /" "http://${DOMAIN}/" 80 200
check_http "HTTPS /" "https://${DOMAIN}/" 443 200
check_http "CA :9000/health" "https://${DOMAIN}:9000/health" 9000 200

coolify_code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 --noproxy '*' http://127.0.0.1:8000/ 2>/dev/null || true)"
if [[ "${coolify_code}" == "200" || "${coolify_code}" == "302" ]]; then
  ok "Coolify local responde (${coolify_code})"
else
  warn "Coolify local respondió ${coolify_code:-sin respuesta}; validar desde la estación"
fi

if [[ "${MODE}" == "dry-run" ]]; then
  cat <<EOF

== Plan (dry-run; no se modifica nada) ==
1. Respaldo en ${BACKUP_ROOT}/ventana-ipv6-<fecha>/:
   - ip6tables-save -t filter (snapshot exacto)
   - iptables-save -t filter (evidencia; no se restaura)
   - listeners.txt, unidad previa (si existe), state.env y rollback.sh
2. Instalar ${UNIT} desde el repo.
   systemctl daemon-reload
   systemctl enable gamea-pki-firewall6.service
   systemctl restart gamea-pki-firewall6.service
3. Crear GAMEA-PKI6 (DOCKER-USER) y GAMEA-PKI6-IN (INPUT):
   DROP de TCP nuevo a ${ADMIN_PORTS} por ${WAN_IF}; sin ADMIN_CIDRS6.
4. Validar cadenas, enganches, portal/CA, Coolify local e IPv4 intacto.
5. Dejar rollback en ${BACKUP_ROOT}/ventana-ipv6-<fecha>/rollback.sh

No modifica IPv4, portal/CA, CA_CIDRS, SSH ni la red Docker.
Para aplicar: sudo bash ${REPO_DIR}/scripts/ventana-ipv6.sh --apply
EOF
  exit 0
fi

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
WORK_DIR="${BACKUP_ROOT}/ventana-ipv6-${STAMP}"
install -d -m 700 "${BACKUP_ROOT}" "${WORK_DIR}"

unit_exists() { [[ -f "${UNIT}" ]] && printf '1\n' || printf '0\n'; }
enabled_state() { systemctl is-enabled "$1" >/dev/null 2>&1 && printf '1\n' || printf '0\n'; }
active_state() { systemctl is-active "$1" >/dev/null 2>&1 && printf '1\n' || printf '0\n'; }

UNIT_EXISTED="$(unit_exists)"
UNIT_WAS_ENABLED="$(enabled_state gamea-pki-firewall6.service)"
UNIT_WAS_ACTIVE="$(active_state gamea-pki-firewall6.service)"

cat > "${WORK_DIR}/state.env" <<EOF
UNIT_EXISTED=${UNIT_EXISTED}
UNIT_WAS_ENABLED=${UNIT_WAS_ENABLED}
UNIT_WAS_ACTIVE=${UNIT_WAS_ACTIVE}
EOF

log "Respaldando estado previo en ${WORK_DIR}..."
ip6tables-save -t filter > "${WORK_DIR}/ip6tables-filter.rules"
[[ -s "${WORK_DIR}/ip6tables-filter.rules" ]] || die "El snapshot de ip6tables quedó vacío."
iptables-save -t filter > "${WORK_DIR}/iptables-filter.rules"
ss -lntp > "${WORK_DIR}/listeners.txt" 2>/dev/null || true
[[ -f "${UNIT}" ]] && cp -a "${UNIT}" "${WORK_DIR}/gamea-pki-firewall6.service" || true

cat > "${WORK_DIR}/rollback.sh" <<'ROLLBACK'
#!/usr/bin/env bash
set -euo pipefail
[[ "${EUID}" -eq 0 ]] || { echo "Ejecutar como root."; exit 1; }
STATE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${STATE_DIR}/state.env"

echo "== Rollback ventana IPv6 =="
systemctl disable --now gamea-pki-firewall6.service 2>/dev/null || true

if [[ "${UNIT_EXISTED}" -eq 1 && -f "${STATE_DIR}/gamea-pki-firewall6.service" ]]; then
  install -m 644 "${STATE_DIR}/gamea-pki-firewall6.service" /etc/systemd/system/gamea-pki-firewall6.service
else
  rm -f /etc/systemd/system/gamea-pki-firewall6.service
fi
systemctl daemon-reload

# Restaura solo IPv6. IPv4 no fue modificado por esta ventana.
ip6tables-restore < "${STATE_DIR}/ip6tables-filter.rules"

if [[ "${UNIT_WAS_ENABLED}" -eq 1 ]]; then
  systemctl enable gamea-pki-firewall6.service >/dev/null 2>&1 || true
fi
if [[ "${UNIT_WAS_ACTIVE}" -eq 1 ]]; then
  systemctl start gamea-pki-firewall6.service >/dev/null 2>&1 || true
fi

echo "Rollback IPv6 completado. IPv4/portal/CA no se tocaron."
echo "Verificar: ip6tables -S GAMEA-PKI6 2>/dev/null || true"
echo "           curl -k -I https://ssl.ca.elalto.gob.bo/"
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

log "== Aplicando firewall IPv6 =="
install -m 644 "${REPO_DIR}/linux/systemd/gamea-pki-firewall6.service" "${UNIT}"
systemctl daemon-reload
systemctl enable gamea-pki-firewall6.service
systemctl restart gamea-pki-firewall6.service
systemctl is-active --quiet gamea-pki-firewall6.service || die "gamea-pki-firewall6.service no quedó activo."
ok "unidad aplicada y activa"

rules="$(ip6tables -S GAMEA-PKI6 2>/dev/null || true)"
grep -Fq -- '--dports 8000,8080,6001,6002' <<<"${rules}" || die "Falta ADMIN_PORTS en GAMEA-PKI6."
grep -q -- '-j DROP' <<<"${rules}" || die "Falta el DROP en GAMEA-PKI6."
grep -q 'GAMEA-PKI6-ADMIN' <<<"${rules}" || die "Falta el logging GAMEA-PKI6-ADMIN."
grep -q -- "-i ${WAN_IF}" <<<"${rules}" || die "GAMEA-PKI6 no está limitada a ${WAN_IF}."
if grep -Eq -- '-s [^ ]+ .*--dports 8000,8080,6001,6002.*-j RETURN' <<<"${rules}"; then
  die "Hay una allowlist IPv6 inesperada para ADMIN_PORTS (ADMIN_CIDRS6 debe estar vacío)."
fi
ip6tables -C DOCKER-USER -j GAMEA-PKI6 || die "GAMEA-PKI6 no está enganchada a DOCKER-USER."
ip6tables -C INPUT -j GAMEA-PKI6-IN || die "GAMEA-PKI6-IN no está enganchada a INPUT."
ip6tables -S GAMEA-PKI6-IN | grep -q -- '-j DROP' || die "Falta el DROP en GAMEA-PKI6-IN."
ok "cadenas IPv6 aplicadas y enganchadas"

iptables -C DOCKER-USER -j GAMEA-PKI || die "Se perdió el enganche IPv4 GAMEA-PKI."
iptables -S GAMEA-PKI | grep -q 'GAMEA-PKI-9000' || die "Se perdió el logging IPv4 GAMEA-PKI-9000."
ok "IPv4 intacto (GAMEA-PKI y hook presentes)"

check_http "HTTP /" "http://${DOMAIN}/" 80 200
check_http "HTTPS /" "https://${DOMAIN}/" 443 200
check_http "HTTPS /roots.pem" "https://${DOMAIN}/roots.pem" 443 200
check_http "HTTPS /health" "https://${DOMAIN}/health" 443 200
check_http "HTTPS /1.0/health" "https://${DOMAIN}/1.0/health" 443 404
check_http "CA :9000/health" "https://${DOMAIN}:9000/health" 9000 200

coolify_code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 --noproxy '*' http://127.0.0.1:8000/ 2>/dev/null || true)"
if [[ "${coolify_code}" == "200" || "${coolify_code}" == "302" ]]; then
  ok "Coolify local responde (${coolify_code})"
else
  warn "Coolify local respondió ${coolify_code:-sin respuesta}; validar desde la estación"
fi

journalctl -u gamea-pki-firewall6.service -n 20 --no-pager 2>/dev/null || true

LINK_LOCAL="$(ip -6 addr show dev "${WAN_IF}" scope link 2>/dev/null | awk '/inet6/ {print $2; exit}' | cut -d/ -f1 || true)"

COMPLETED=1
trap - EXIT INT TERM
cat <<EOF

== Ventana IPv6 completada ==
Respaldo y rollback: ${WORK_DIR}
Rollback (NO ejecutar como prueba: elimina la proteccion IPv6 y reabre el bypass):
  sudo bash ${WORK_DIR}/rollback.sh

Validar SOLO desde un equipo del mismo L2/VLAN que ${WAN_IF}
(no desde otra subred: una link-local no se enruta):
  servidor: ${LINK_LOCAL:-<sin link-local>}
  curl -g -6 -m 5 "http://[${LINK_LOCAL:-fe80::<servidor>}%<iface-cliente>]:8000/"   # timeout esperado
  curl -k -m 5 -I https://ssl.ca.elalto.gob.bo/                                    # debe seguir 200
Si no hay equipo con IPv6 en ese L2, la prueba no aplica; el filtro se evidencia
con --status y con las cadenas GAMEA-PKI6/GAMEA-PKI6-IN.

Logging:
  journalctl -k -f | grep GAMEA-PKI6-ADMIN

Pendiente estructural (otra ventana): quitar EnableIPv6 de la red "coolify"
para eliminar los listeners [::] de Docker; requiere recrear la red y
reiniciar contenedores. No se hace aquí.
EOF
