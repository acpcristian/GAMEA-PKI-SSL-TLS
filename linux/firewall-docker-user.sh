#!/usr/bin/env bash
# Restringe la ENTRADA a los puertos publicados por Docker usando DOCKER-USER.
# Docker no respeta UFW; esta cadena sí se evalúa antes de las reglas de Docker.
#
# Importante: las reglas usan -i "${WAN_IF}" para afectar solo el tráfico que
# entra por la interfaz física. Así no se bloquea la salida de los contenedores
# (pulls, webhooks, ACME) ni el tráfico entre contenedores.
#
# Uso:
#   sudo ./linux/firewall-docker-user.sh                     # dry-run
#   sudo ./linux/firewall-docker-user.sh --apply             # aplicar
#   sudo ./linux/firewall-docker-user.sh --status            # ver reglas
#
# Variables:
#   WAN_IF        interfaz de entrada (por defecto, la del default route)
#   PORTAL_PORTS  puertos del portal (80,443)
#   PORTAL_CIDRS  redes autorizadas al portal
#   CA_PORTS      puertos del API de la CA (9000)
#   CA_CIDRS      redes autorizadas al API de la CA
#   ADMIN_PORTS   puertos administrativos (Coolify, dashboard, terminal)
#   ADMIN_CIDRS   redes autorizadas a los puertos administrativos
#   LOG_CA        1 para registrar nuevos intentos a CA_PORTS (por defecto 1)
set -euo pipefail
umask 077

CHAIN="GAMEA-PKI"
PORTAL_PORTS="${PORTAL_PORTS:-80,443}"
PORTAL_CIDRS="${PORTAL_CIDRS:-172.16.0.0/16 10.0.0.0/8}"
CA_PORTS="${CA_PORTS:-9000}"
CA_CIDRS="${CA_CIDRS:-172.16.0.0/16 10.0.0.0/8}"
ADMIN_PORTS="${ADMIN_PORTS:-8000,8080,6001,6002}"
ADMIN_CIDRS="${ADMIN_CIDRS:-172.16.230.5/32}"
LOG_CA="${LOG_CA:-1}"
WAN_IF="${WAN_IF:-$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')}"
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

for cmd in iptables iptables-save iptables-restore; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "ERROR: ${cmd} no está instalado." >&2
    exit 1
  fi
done

if ! iptables -S DOCKER-USER >/dev/null 2>&1; then
  echo "ERROR: la cadena DOCKER-USER no existe; ¿Docker está iniciado?" >&2
  exit 1
fi

if [[ -z "${WAN_IF}" ]]; then
  echo "ERROR: no se pudo determinar WAN_IF; use WAN_IF=ens160." >&2
  exit 1
fi

if [[ "${MODE}" == "status" ]]; then
  echo "WAN_IF=${WAN_IF}"
  echo "PORTAL_PORTS=${PORTAL_PORTS}  PORTAL_CIDRS=${PORTAL_CIDRS}"
  echo "CA_PORTS=${CA_PORTS}  CA_CIDRS=${CA_CIDRS}  LOG_CA=${LOG_CA}"
  echo "ADMIN_PORTS=${ADMIN_PORTS}  ADMIN_CIDRS=${ADMIN_CIDRS}"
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

# Respaldo y rollback: si la aplicación falla a mitad, se restauran las reglas
# previas (incluida la cadena GAMEA-PKI y DOCKER-USER). El archivo queda en
# /var/backups/gamea-pki para rollback manual.
if [[ "${MODE}" == "apply" ]]; then
  install -d -m 700 "${BACKUP_DIR}"
  BACKUP_FILE="${BACKUP_DIR}/iptables-filter-$(date -u +%Y%m%dT%H%M%SZ).rules"
  iptables-save -t filter > "${BACKUP_FILE}"
  if [[ ! -s "${BACKUP_FILE}" ]]; then
    echo "ERROR: no se pudo respaldar iptables en ${BACKUP_FILE}" >&2
    exit 1
  fi
  echo "Respaldo de reglas: ${BACKUP_FILE}"
  restore_on_error() {
    local status=$?
    if [[ "${APPLIED}" -ne 1 ]]; then
      echo "ERROR: aplicación incompleta; restaurando ${BACKUP_FILE}" >&2
      iptables-restore < "${BACKUP_FILE}" || true
    fi
    trap - EXIT
    exit "${status}"
  }
  trap restore_on_error EXIT
fi

run iptables -N "${CHAIN}" 2>/dev/null || true
run iptables -F "${CHAIN}"
run iptables -A "${CHAIN}" -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN

# Inventario sin bloquear: registra nuevos intentos a la CA, con rate limit.
# El prefijo GAMEA-PKI-9000 permite filtrar journalctl -k.
if [[ "${LOG_CA}" == "1" ]]; then
  run iptables -A "${CHAIN}" -i "${WAN_IF}" -p tcp \
    -m multiport --dports "${CA_PORTS}" -m conntrack --ctstate NEW \
    -m limit --limit 10/min --limit-burst 20 \
    -j LOG --log-prefix "GAMEA-PKI-9000 " --log-level 4
fi

for cidr in ${PORTAL_CIDRS}; do
  run iptables -A "${CHAIN}" -i "${WAN_IF}" -s "${cidr}" -p tcp \
    -m multiport --dports "${PORTAL_PORTS}" -j RETURN
done

for cidr in ${CA_CIDRS}; do
  run iptables -A "${CHAIN}" -i "${WAN_IF}" -s "${cidr}" -p tcp \
    -m multiport --dports "${CA_PORTS}" -j RETURN
done

# Puertos administrativos: solo desde las redes de administración.
for cidr in ${ADMIN_CIDRS}; do
  run iptables -A "${CHAIN}" -i "${WAN_IF}" -s "${cidr}" -p tcp \
    -m multiport --dports "${ADMIN_PORTS}" -j RETURN
done

# Cierre por defecto: cualquier otro TCP nuevo que entre por WAN hacia un
# puerto publicado por Docker queda bloqueado. No afecta SSH (cadena INPUT)
# ni el tráfico de salida de los contenedores (-o, no -i).
run iptables -A "${CHAIN}" -i "${WAN_IF}" -p tcp -m conntrack --ctstate NEW -j DROP
run iptables -A "${CHAIN}" -j RETURN

if [[ "${MODE}" == "apply" ]]; then
  if ! iptables -C DOCKER-USER -j "${CHAIN}" 2>/dev/null; then
    iptables -I DOCKER-USER 1 -j "${CHAIN}"
  fi
  APPLIED=1
  echo "Aplicado en ${WAN_IF}: portal ${PORTAL_PORTS} -> ${PORTAL_CIDRS}; CA ${CA_PORTS} -> ${CA_CIDRS}; admin ${ADMIN_PORTS} -> ${ADMIN_CIDRS}; resto TCP nuevo DROP"
else
  echo "[dry-run] iptables -I DOCKER-USER 1 -j ${CHAIN}  # solo si no existe"
  echo "Dry-run completado. Use --apply para aplicar."
fi
