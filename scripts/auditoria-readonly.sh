#!/usr/bin/env bash
# =============================================================================
# Auditoría de SOLO LECTURA — GAMEA-PKI-SSL-TLS
# -----------------------------------------------------------------------------
# Objetivo: recolectar evidencia de la Fase 1 sin modificar el sistema.
# Uso:
#   sudo ./scripts/auditoria-readonly.sh
#   sudo ./scripts/auditoria-readonly.sh /ruta/salida.txt
#
# Este script NO:
#   - instala ni actualiza paquetes
#   - reinicia servicios
#   - modifica archivos de configuración
#   - imprime contenido de ca.json, .env, claves ni contraseñas
# =============================================================================
set -uo pipefail
umask 077

OUT="${1:-/tmp/auditoria-ssl-manager-$(date +%Y%m%d-%H%M%S).txt}"
mkdir -p "$(dirname "$OUT")" 2>/dev/null || true

# Duplica la salida en pantalla y en archivo.
exec > >(tee "$OUT") 2>&1

CA_CONTAINER="${CA_CONTAINER:-gamea-step-ca}"
DB_CONTAINER="${DB_CONTAINER:-gamea-step-db}"
CA_URL="${CA_URL:-https://127.0.0.1:9000}"
CA_HOST="${CA_HOST:-ssl.ca.elalto.gob.bo}"
DNS_INTERNO="${DNS_INTERNO:-172.16.100.2}"
GATEWAY="${GATEWAY:-172.16.100.65}"

SUDO=""
if [[ "$(id -u)" -ne 0 ]]; then
  if sudo -n true 2>/dev/null; then
    SUDO="sudo -n"
  else
    echo "AVISO: sin sudo sin contraseña. Algunos checks privilegiados se omitirán."
  fi
fi

section() {
  echo
  echo "==============================================================================="
  echo "## $*"
  echo "==============================================================================="
}

run() {
  local desc="$1"
  shift
  echo
  echo "--- $desc"
  echo "\$ $*"
  if command -v "$1" >/dev/null 2>&1; then
    "$@" 2>&1 || echo "[aviso] salida no cero ($?)"
  else
    echo "[omitido] comando no disponible: $1"
  fi
}

run_sudo() {
  local desc="$1"
  shift
  echo
  echo "--- $desc"
  if [[ -n "$SUDO" ]]; then
    echo "\$ $SUDO $*"
    $SUDO "$@" 2>&1 || echo "[aviso] salida no cero ($?)"
  else
    echo "\$ $* (sin privilegios)"
    "$@" 2>&1 || echo "[aviso] salida no cero ($?)"
  fi
}

run_sh() {
  local desc="$1"
  local cmd="$2"
  echo
  echo "--- $desc"
  echo "\$ $cmd"
  bash -c "$cmd" 2>&1 || echo "[aviso] salida no cero ($?)"
}

run_ca_sh() {
  local desc="$1"
  local snippet="$2"
  echo
  echo "--- $desc"
  echo "\$ docker exec $CA_CONTAINER sh -c <snippet>"
  docker exec "$CA_CONTAINER" sh -c "$snippet" 2>&1 || echo "[aviso] salida no cero ($?)"
}

run_db_sh() {
  local desc="$1"
  local snippet="$2"
  echo
  echo "--- $desc"
  echo "\$ docker exec $DB_CONTAINER sh -c <snippet>"
  docker exec "$DB_CONTAINER" sh -c "$snippet" 2>&1 || echo "[aviso] salida no cero ($?)"
}

echo "Auditoría GAMEA-PKI-SSL-TLS — $(date -Is)"
echo "Host: $(hostname 2>/dev/null || echo desconocido)"
echo "Archivo de salida: $OUT"

section "1. Sistema operativo y hardware"
run "Identidad" uname -a
run "Distribución" bash -c 'cat /etc/os-release 2>/dev/null | grep -E "^(PRETTY_NAME|VERSION_ID)="'
run "Hostname" hostnamectl
run "Uptime" uptime
run "CPU" lscpu
run "Memoria" free -h
run "Disco" df -hT
run "Inodos" df -i
run "Bloques" lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINT

section "2. Hora y sincronización"
run "Fecha/hora" date -Is
run "timedatectl" timedatectl
run_sh "Estado NTP" 'timedatectl show -p NTPSynchronized -p Timezone 2>/dev/null || true'

section "3. Red"
run "Direcciones" ip -br address
run "Rutas" ip route
run "DNS resolv.conf" bash -c 'cat /etc/resolv.conf 2>/dev/null'
run "resolvectl" bash -c 'resolvectl status 2>/dev/null || echo "resolvectl no disponible"'
run "Ping gateway" ping -c 2 -W 2 "$GATEWAY"
run "Ping DNS interno" ping -c 2 -W 2 "$DNS_INTERNO"

section "4. DNS interno y público"
run "DNS interno A" dig +short @"$DNS_INTERNO" "$CA_HOST" A
run "DNS interno NS" dig +short @"$DNS_INTERNO" elalto.gob.bo NS
run "DNS interno SOA" dig +short @"$DNS_INTERNO" elalto.gob.bo SOA
run "DNS público A (1.1.1.1)" dig +short @1.1.1.1 "$CA_HOST" A
run "DNS público NS elalto.gob.bo" dig +short @1.1.1.1 elalto.gob.bo NS
run "DNS público NS gamea.gob.bo" dig +short @1.1.1.1 gamea.gob.bo NS
run "Resolución local" getent hosts "$CA_HOST"

section "5. Puertos y firewall"
run_sudo "Puertos en escucha" ss -tulpn
run_sudo "UFW" ufw status verbose
run_sudo "nftables" bash -c 'nft list ruleset 2>/dev/null | head -n 200 || true'
run_sudo "SSH efectivo" bash -c "sshd -T 2>/dev/null | grep -Ei '^(port|permitrootlogin|passwordauthentication|pubkeyauthentication|allowusers)' || true"

section "6. Docker y contenedores"
run "Docker versión" docker version
run "Compose versión" docker compose version
run "Contenedores" docker ps -a
run "Imágenes" docker images
run "Volúmenes" docker volume ls
run "Redes" docker network ls
run "Estado del servicio Docker" systemctl is-active docker

section "7. Servicios y tareas programadas"
run_sudo "Timers systemd" systemctl list-timers --all --no-pager
run "unattended-upgrades" systemctl is-enabled unattended-upgrades
run "fail2ban" systemctl is-active fail2ban
run "auditd" systemctl is-active auditd
run "Sentinel/Coolify" bash -c 'systemctl is-active coolify 2>/dev/null || true'
run_sh "Cantidad de líneas en crontab root (sin contenido)" 'crontab -l 2>/dev/null | wc -l || echo 0'

section "8. Smallstep CA (solo metadatos)"
run "Health CA" curl -sk --max-time 8 "$CA_URL/health"
run_sh "Certificado TLS de la CA" "echo | openssl s_client -connect 127.0.0.1:9000 -servername $CA_HOST 2>/dev/null | openssl x509 -noout -subject -issuer -dates 2>/dev/null || true"
run "Estado contenedor CA" bash -c "docker ps --filter name=$CA_CONTAINER --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'"
run "Presencia root_ca_key" bash -c "docker exec $CA_CONTAINER sh -c 'test -f /home/step/secrets/root_ca_key && echo PRESENTE || echo AUSENTE' 2>/dev/null || echo 'no verificable'"
run "Presencia intermediate_ca_key" bash -c "docker exec $CA_CONTAINER sh -c 'test -f /home/step/secrets/intermediate_ca_key && echo PRESENTE || echo AUSENTE' 2>/dev/null || echo 'no verificable'"
run_ca_sh "Política en ca.json" 'grep -q "policy" /home/step/config/ca.json && echo PRESENTE || echo AUSENTE'
run_ca_sh "Tipos de provisioner (sin secretos)" 'grep -oE "\"type\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" /home/step/config/ca.json 2>/dev/null | sort -u'
run_ca_sh "Campo database en ca.json" 'grep -oE "\"database\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" /home/step/config/ca.json 2>/dev/null | head -n 5'

section "9. PostgreSQL de la CA"
run "pg_isready" bash -c "docker exec $DB_CONTAINER pg_isready -U stepca -d stepca 2>/dev/null || echo 'no verificable'"
run_sh "Tamaño de base stepca" "docker exec $DB_CONTAINER psql -U stepca -d stepca -tAc \"select pg_size_pretty(pg_database_size('stepca'));\" 2>/dev/null || echo 'no verificable'"
run_sh "Tablas (solo nombres)" "docker exec $DB_CONTAINER psql -U stepca -d stepca -tAc \"select tablename from pg_tables where schemaname='public' order by 1;\" 2>/dev/null || echo 'no verificable'"

section "10. Portal y publicación"
run_sh "Portal HTTP (Host interno)" "curl -sk -o /dev/null -w '%{http_code}\\n' --max-time 8 -H 'Host: $CA_HOST' http://127.0.0.1/"
run_sh "Portal HTTPS (Host interno)" "curl -sk -o /dev/null -w '%{http_code}\\n' --max-time 8 -H 'Host: $CA_HOST' https://127.0.0.1/"
run_sh "Ruta /1.0/ expuesta" "curl -sk -o /dev/null -w '%{http_code}\\n' --max-time 8 -H 'Host: $CA_HOST' http://127.0.0.1/1.0/"
run_sh "roots.pem" "curl -sk -o /dev/null -w '%{http_code}\\n' --max-time 8 -H 'Host: $CA_HOST' http://127.0.0.1/roots.pem"

section "11. Respaldos y documentación"
run "Directorio de respaldos" bash -c 'ls -lah /var/backups/gamea-pki 2>/dev/null || echo "no existe"'
run "Directorio /opt/ssl-manager" bash -c 'ls -lah /opt/ssl-manager 2>/dev/null || echo "no existe"'
run "Repositorio desplegado" bash -c 'ls -lah /opt 2>/dev/null | head -n 40'

section "12. Resumen"
echo
echo "Auditoría completada: $(date -Is)"
echo "Salida guardada en: $OUT"
echo
echo "Recuerde: este script no modificó el sistema."
echo "Comparta este archivo ocultando cualquier dato sensible que aparezca en rutas o nombres."
