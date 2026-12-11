#!/usr/bin/env bash
# Auditoría de solo lectura del acceso al API de la CA (9000).
#
# No modifica firewall, contenedores ni configuración. Sirve para inventariar
# las subredes de clientes antes de reducir CA_CIDRS en la etapa 2.
#
# Uso:
#   sudo bash ./scripts/auditoria-9000.sh
#   sudo bash ./scripts/auditoria-9000.sh --capture 1800
#
# La captura usa tcpdump solo para SYN (sin payload) y requiere tcpdump.
# Guardar la salida fuera del repositorio (contiene IPs internas):
#   sudo bash ./scripts/auditoria-9000.sh --capture 1800 \
#     | tee /root/auditoria-9000-$(date +%F).txt
set -euo pipefail

CAPTURE_SECONDS=0
if [[ "${1:-}" == "--capture" ]]; then
  CAPTURE_SECONDS="${2:-300}"
  if ! [[ "${CAPTURE_SECONDS}" =~ ^[0-9]+$ ]]; then
    echo "Uso: $0 [--capture <segundos>]" >&2
    exit 2
  fi
elif [[ $# -gt 0 ]]; then
  echo "Uso: $0 [--capture <segundos>]" >&2
  exit 2
fi

[[ "${EUID}" -eq 0 ]] || { echo "ERROR: ejecutar como root." >&2; exit 1; }

WAN_IF="${WAN_IF:-$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')}"
[[ -n "${WAN_IF}" ]] || { echo "ERROR: no se pudo determinar WAN_IF; use WAN_IF=ens160." >&2; exit 1; }
CA_FILTER="${CA_FILTER:-gamea-step-ca}"
CA_PORT="${CA_PORT:-9000}"
PROPOSED_CA_CIDRS="${PROPOSED_CA_CIDRS:-172.16.100.64/26 172.16.230.5/32 172.16.0.41/32}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

echo "== Auditoría de acceso a ${CA_PORT} (solo lectura) =="
date -u +"UTC: %Y-%m-%dT%H:%M:%SZ"
hostname
echo "WAN_IF=${WAN_IF}"
echo

echo "== Firewall: cadena GAMEA-PKI =="
iptables -S GAMEA-PKI 2>/dev/null || echo "(no existe)"
iptables -L GAMEA-PKI -n -v --line-numbers 2>/dev/null || true
echo

echo "== DOCKER-USER =="
iptables -S DOCKER-USER 2>/dev/null || echo "(no existe)"
echo

echo "== CIDRs persistidos en systemd =="
if systemctl cat gamea-pki-firewall.service >/dev/null 2>&1; then
  systemctl cat gamea-pki-firewall.service | grep -E 'CA_CIDRS|PORTAL_CIDRS' || true
else
  grep -E 'CA_CIDRS|PORTAL_CIDRS' "${ROOT_DIR}/linux/systemd/gamea-pki-firewall.service" 2>/dev/null || true
fi
echo

CA="$(docker ps --filter "name=${CA_FILTER}" --format '{{.Names}}' | head -n1)"
echo "== Contenedor CA =="
if [[ -n "${CA}" ]]; then
  docker ps --filter "name=${CA}" --format 'table {{.Names}}\t{{.Status}}'
  docker port "${CA}" "${CA_PORT}" 2>/dev/null || true
else
  echo "(no se encontró ${CA_FILTER})"
fi
echo

echo "== Conexiones establecidas al puerto ${CA_PORT} (host) =="
if command -v ss >/dev/null 2>&1; then
  ss -tnp state established "( sport = :${CA_PORT} )" 2>/dev/null || true
  echo "-- Orígenes únicos (peer) --"
  ss -tnp state established "( sport = :${CA_PORT} )" 2>/dev/null \
    | awk 'NR>1 {print $5}' | sed -E 's/:[0-9]+$//' | sort -u || true
else
  echo "(ss no instalado)"
fi
echo

echo "== Flujos conntrack recientes hacia ${CA_PORT} =="
if command -v conntrack >/dev/null 2>&1; then
  conntrack -L -p tcp --dport "${CA_PORT}" 2>/dev/null \
    | sed -n 's/.*src=\([0-9.]*\).*/\1/p' | sort | uniq -c | sort -nr || true
else
  echo "(conntrack-tools no instalado)"
fi
echo

echo "== IPs mencionadas en logs de la CA (7 días; puede incluir ruido) =="
if [[ -n "${CA}" ]]; then
  docker logs --since 168h "${CA}" 2>&1 \
    | grep -Eo '([0-9]{1,3}\.){3}[0-9]{1,3}' \
    | sort | uniq -c | sort -nr | head -50 || true
else
  echo "(sin contenedor CA)"
fi
echo

echo "== Nuevos intentos a ${CA_PORT} en kernel log (7 días; regla GAMEA-PKI-9000) =="
if command -v journalctl >/dev/null 2>&1; then
  KLOG_COUNT="$(journalctl -k --since "7 days ago" 2>/dev/null | grep -c 'GAMEA-PKI-9000' || true)"
  if [[ "${KLOG_COUNT}" -eq 0 ]]; then
    echo "(sin eventos; ¿LOG_CA=1 aplicado en el firewall?)"
  else
    echo "-- Orígenes (IP y conteo) --"
    journalctl -k --since "7 days ago" 2>/dev/null | grep 'GAMEA-PKI-9000' \
      | grep -Eo 'SRC=[0-9.]+' | cut -d= -f2 | sort | uniq -c | sort -nr | head -50 || true
    echo "-- Subredes /24 --"
    journalctl -k --since "7 days ago" 2>/dev/null | grep 'GAMEA-PKI-9000' \
      | grep -Eo 'SRC=[0-9.]+' | cut -d= -f2 \
      | awk -F. 'NF==4 {print $1"."$2"."$3".0/24"}' | sort -u || true
  fi
else
  echo "(journalctl no disponible)"
fi
echo

if [[ "${CAPTURE_SECONDS}" -gt 0 ]]; then
  echo "== Captura SYN a ${CA_PORT} durante ${CAPTURE_SECONDS}s (sin payload) =="
  if command -v tcpdump >/dev/null 2>&1; then
    CAP_FILE="$(mktemp)"
    timeout "${CAPTURE_SECONDS}" tcpdump -ni "${WAN_IF}" -q -c 2000 \
      "tcp port ${CA_PORT} and tcp[tcpflags] & (tcp-syn|tcp-ack) == tcp-syn" \
      -l 2>/dev/null > "${CAP_FILE}" || true
    echo "-- Orígenes SYN (IP y conteo) --"
    awk '/ IP / {print $3}' "${CAP_FILE}" | sed -E 's/\.[0-9]+$//' | sort | uniq -c | sort -nr || true
    echo "-- Subredes /24 observadas --"
    awk '/ IP / {print $3}' "${CAP_FILE}" | sed -E 's/\.[0-9]+$//' \
      | awk -F. 'NF==4 {print $1"."$2"."$3".0/24"}' | sort -u || true
    rm -f "${CAP_FILE}"
  else
    echo "(tcpdump no instalado; usar ss/conntrack o instalar tcpdump en ventana)"
  fi
  echo
fi

echo "== Propuesta de CA_CIDRS (dry-run, no aplica) =="
echo "PROPOSED_CA_CIDRS=${PROPOSED_CA_CIDRS}"
CA_CIDRS="${PROPOSED_CA_CIDRS}" \
PORTAL_CIDRS="${PORTAL_CIDRS:-172.16.0.0/16 10.0.0.0/8}" \
WAN_IF="${WAN_IF}" \
  bash "${ROOT_DIR}/linux/firewall-docker-user.sh" || true
echo
echo "== Fin de la auditoría. No se aplicaron cambios. =="
