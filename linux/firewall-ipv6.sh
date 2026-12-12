#!/usr/bin/env bash
# Bloquea los puertos administrativos publicados por Docker sobre IPv6.
#
# Contexto: Docker publica los puertos en [::] y GAMEA-PKI es solo IPv4. La red
# "coolify" tiene EnableIPv6=true, así que un equipo del mismo L2 puede alcanzar
# 8000/8080/6001/6002 por la dirección link-local del servidor y saltarse
# ADMIN_CIDRS. Esta cadena cierra ese camino sin tocar IPv4, portal/CA ni SSH.
#
# Se cubren los dos caminos de Docker:
#   - DOCKER-USER -> GAMEA-PKI6     (paquetes DNAT/forwarded)
#   - INPUT       -> GAMEA-PKI6-IN  (docker-proxy)
# Todas las reglas usan -i "${WAN_IF}", por lo que no afectan loopback,
# tráfico entre contenedores ni la salida de los contenedores.
#
# Uso:
#   sudo ./linux/firewall-ipv6.sh            # dry-run
#   sudo ./linux/firewall-ipv6.sh --apply    # aplicar
#   sudo ./linux/firewall-ipv6.sh --status   # ver reglas
#
# Variables:
#   WAN_IF        interfaz de entrada (ens160)
#   ADMIN_PORTS   puertos administrativos (8000,8080,6001,6002)
#   ADMIN_CIDRS6  CIDR IPv6 autorizados a ADMIN_PORTS (vacío = ninguno)
#   LOG_ADMIN     1 para registrar intentos nuevos a ADMIN_PORTS
set -euo pipefail
umask 077

CHAIN="GAMEA-PKI6"
CHAIN_IN="GAMEA-PKI6-IN"
WAN_IF="${WAN_IF:-$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')}"
WAN_IF="${WAN_IF:-ens160}"
ADMIN_PORTS="${ADMIN_PORTS:-8000,8080,6001,6002}"
ADMIN_CIDRS6="${ADMIN_CIDRS6:-}"
LOG_ADMIN="${LOG_ADMIN:-1}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/gamea-pki}"
BACKUP_FILE=""
APPLIED=0
MODE="dry-run"

case "${1:-}" in
  --apply) MODE="apply" ;;
  --status) MODE="status" ;;
  "") ;;
  *)
    echo "Uso: $0 [--apply|--status]" >&2
    exit 1
    ;;
esac

for cmd in ip6tables ip6tables-save ip6tables-restore; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "ERROR: ${cmd} no está instalado." >&2
    exit 1
  fi
done

if ! ip6tables -S DOCKER-USER >/dev/null 2>&1; then
  echo "ERROR: la cadena DOCKER-USER IPv6 no existe; ¿Docker con ip6tables está iniciado?" >&2
  exit 1
fi

if [[ -z "${WAN_IF}" ]]; then
  echo "ERROR: no se pudo determinar WAN_IF; use WAN_IF=ens160." >&2
  exit 1
fi

if [[ "${MODE}" == "status" ]]; then
  echo "WAN_IF=${WAN_IF}"
  echo "ADMIN_PORTS=${ADMIN_PORTS}  ADMIN_CIDRS6=${ADMIN_CIDRS6:-<ninguno>}  LOG_ADMIN=${LOG_ADMIN}"
  echo "== Cadena ${CHAIN} (DOCKER-USER) =="
  ip6tables -S "${CHAIN}" 2>/dev/null || echo "(no existe)"
  echo "== Cadena ${CHAIN_IN} (INPUT) =="
  ip6tables -S "${CHAIN_IN}" 2>/dev/null || echo "(no existe)"
  echo "== DOCKER-USER =="
  ip6tables -S DOCKER-USER
  echo "== Enganche en INPUT =="
  ip6tables -S INPUT | grep -- "-j ${CHAIN_IN}" || echo "(sin enganche)"
  exit 0
fi

run() {
  if [[ "${MODE}" == "apply" ]]; then
    "$@"
  else
    printf '[dry-run]'
    printf ' %q' "$@"
    printf '\n'
  fi
}

# Respaldo y rollback propios: si la aplicación falla a mitad, se restaura la
# tabla filter IPv6 completa. El archivo queda para rollback manual.
if [[ "${MODE}" == "apply" ]]; then
  install -d -m 700 "${BACKUP_DIR}"
  BACKUP_FILE="${BACKUP_DIR}/ip6tables-filter-$(date -u +%Y%m%dT%H%M%SZ).rules"
  ip6tables-save -t filter > "${BACKUP_FILE}"
  if [[ ! -s "${BACKUP_FILE}" ]]; then
    echo "ERROR: no se pudo respaldar ip6tables en ${BACKUP_FILE}" >&2
    exit 1
  fi
  echo "Respaldo de reglas IPv6: ${BACKUP_FILE}"
  restore_on_error() {
    local status=$?
    if [[ "${APPLIED}" -ne 1 ]]; then
      echo "ERROR: aplicación incompleta; restaurando ${BACKUP_FILE}" >&2
      ip6tables-restore < "${BACKUP_FILE}" || true
    fi
    trap - EXIT
    exit "${status}"
  }
  trap restore_on_error EXIT
fi

# Camino Docker DNAT/FORWARD.
run ip6tables -N "${CHAIN}" 2>/dev/null || true
run ip6tables -F "${CHAIN}"
run ip6tables -A "${CHAIN}" -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN

if [[ "${LOG_ADMIN}" == "1" ]]; then
  run ip6tables -A "${CHAIN}" -i "${WAN_IF}" -p tcp \
    -m multiport --dports "${ADMIN_PORTS}" -m conntrack --ctstate NEW \
    -m limit --limit 10/min --limit-burst 20 \
    -j LOG --log-prefix "GAMEA-PKI6-ADMIN " --log-level 4
fi

for cidr in ${ADMIN_CIDRS6}; do
  run ip6tables -A "${CHAIN}" -i "${WAN_IF}" -s "${cidr}" -p tcp \
    -m multiport --dports "${ADMIN_PORTS}" -j RETURN
done

run ip6tables -A "${CHAIN}" -i "${WAN_IF}" -p tcp \
  -m multiport --dports "${ADMIN_PORTS}" -m conntrack --ctstate NEW -j DROP
run ip6tables -A "${CHAIN}" -j RETURN

# Camino docker-proxy (entrega local). Mismo criterio, sin LOG para no duplicar.
run ip6tables -N "${CHAIN_IN}" 2>/dev/null || true
run ip6tables -F "${CHAIN_IN}"
run ip6tables -A "${CHAIN_IN}" -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN

for cidr in ${ADMIN_CIDRS6}; do
  run ip6tables -A "${CHAIN_IN}" -i "${WAN_IF}" -s "${cidr}" -p tcp \
    -m multiport --dports "${ADMIN_PORTS}" -j RETURN
done

run ip6tables -A "${CHAIN_IN}" -i "${WAN_IF}" -p tcp \
  -m multiport --dports "${ADMIN_PORTS}" -m conntrack --ctstate NEW -j DROP
run ip6tables -A "${CHAIN_IN}" -j RETURN

if [[ "${MODE}" == "apply" ]]; then
  if ! ip6tables -C DOCKER-USER -j "${CHAIN}" 2>/dev/null; then
    ip6tables -I DOCKER-USER 1 -j "${CHAIN}"
  fi
  if ! ip6tables -C INPUT -j "${CHAIN_IN}" 2>/dev/null; then
    ip6tables -I INPUT 1 -j "${CHAIN_IN}"
  fi
  APPLIED=1
  echo "Aplicado IPv6 en ${WAN_IF}: admin ${ADMIN_PORTS} -> ${ADMIN_CIDRS6:-<ninguno>}; resto en esos puertos DROP. Portal/CA IPv4 sin cambios."
else
  echo "[dry-run] ip6tables -I DOCKER-USER 1 -j ${CHAIN}  # solo si no existe"
  echo "[dry-run] ip6tables -I INPUT 1 -j ${CHAIN_IN}      # solo si no existe"
  echo "Dry-run completado. Use --apply para aplicar."
fi
