#!/usr/bin/env bash
# Restringe los puertos publicados por Docker usando la cadena DOCKER-USER.
# Docker no respeta UFW; esta cadena sí se evalúa antes de las reglas de Docker.
#
# Uso:
#   sudo ALLOW_CIDRS="172.16.100.64/26 172.16.0.41" ./linux/firewall-docker-user.sh          # dry-run
#   sudo ALLOW_CIDRS="172.16.100.64/26 172.16.0.41" ./linux/firewall-docker-user.sh --apply
#   sudo ./linux/firewall-docker-user.sh --status
#
# Variables:
#   PORTS       puertos a restringir (por defecto 80,443,9000)
#   ALLOW_CIDRS redes/equipos autorizados, separados por espacios
set -euo pipefail

CHAIN="GAMEA-PKI"
PORTS="${PORTS:-80,443,9000}"
ALLOW_CIDRS="${ALLOW_CIDRS:-172.16.100.64/26 172.16.0.41}"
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

if ! command -v iptables >/dev/null 2>&1; then
  echo "ERROR: iptables no está instalado." >&2
  exit 1
fi

if ! iptables -S DOCKER-USER >/dev/null 2>&1; then
  echo "ERROR: la cadena DOCKER-USER no existe; ¿Docker está iniciado?" >&2
  exit 1
fi

if [[ "${MODE}" == "status" ]]; then
  echo "== Cadena ${CHAIN} =="
  iptables -S "${CHAIN}" 2>/dev/null || echo "(no existe)"
  echo "== DOCKER-USER =="
  iptables -S DOCKER-USER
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

run iptables -N "${CHAIN}" 2>/dev/null || true
run iptables -F "${CHAIN}"
run iptables -A "${CHAIN}" -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN

for cidr in ${ALLOW_CIDRS}; do
  run iptables -A "${CHAIN}" -s "${cidr}" -p tcp -m multiport --dports "${PORTS}" -j RETURN
done

run iptables -A "${CHAIN}" -p tcp -m multiport --dports "${PORTS}" -j DROP
run iptables -A "${CHAIN}" -j RETURN

if [[ "${MODE}" == "apply" ]]; then
  if ! iptables -C DOCKER-USER -j "${CHAIN}" 2>/dev/null; then
    iptables -I DOCKER-USER 1 -j "${CHAIN}"
  fi
  echo "Aplicado: puertos ${PORTS} restringidos a: ${ALLOW_CIDRS}"
else
  echo "[dry-run] iptables -I DOCKER-USER 1 -j ${CHAIN}  # solo si no existe"
  echo "Dry-run completado. Use --apply para aplicar."
fi
