#!/usr/bin/env bash
# Ventana de kernel GAMEA PKI: respaldo, verificación, parcheo opcional y
# reinicio controlado al kernel instalado objetivo.
#
# Clase C: reiniciar el host reinicia Docker, la CA y el portal. No ejecutar
# sin ventana, preflight, respaldo verificado y autorización expresa.
# Por defecto es dry-run y NUNCA reinicia sin --reboot y CONFIRM_REBOOT=YES.
#
# Uso:
#   sudo bash scripts/preflight-ventana-kernel.sh
#   sudo bash scripts/ventana-kernel.sh                          # dry-run
#   sudo bash scripts/ventana-kernel.sh --apply                  # respalda y prepara
#   sudo bash scripts/ventana-kernel.sh --apply --upgrade        # además parchea
#   sudo CONFIRM_REBOOT=YES bash scripts/ventana-kernel.sh --apply --reboot
#   sudo bash scripts/ventana-kernel.sh --check                  # validación post-reinicio
#
# El reinicio no se puede deshacer desde el script: la reversión es arrancar el
# kernel anterior desde GRUB (ver docs/18-ventana-kernel.md).
#
# Variables opcionales:
#   DOMAIN=ssl.ca.elalto.gob.bo
#   TARGET_KERNEL=6.8.0-155-generic
#   REPO_DIR=/root/gamea-pki
#   BACKUP_PASSPHRASE_FILE=/root/.config/gamea-pki/backup.pass

set -euo pipefail
umask 077

REPO_DIR="${REPO_DIR:-/root/gamea-pki}"
DOMAIN="${DOMAIN:-ssl.ca.elalto.gob.bo}"
TARGET_KERNEL="${TARGET_KERNEL:-6.8.0-155-generic}"
BACKUP_ROOT="${BACKUP_ROOT:-/var/backups/gamea-pki}"
PASS_FILE="${BACKUP_PASSPHRASE_FILE:-/root/.config/gamea-pki/backup.pass}"
CERT_DIR="/data/coolify/proxy/certs"

MODE="dry-run"
DO_UPGRADE=0
DO_REBOOT=0
WORK_ARG=""

log() { printf '[%s] %s\n' "$(date -u +%H:%M:%SZ)" "$*"; }
ok() { printf '[OK]   %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
die() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Uso:
  sudo bash scripts/ventana-kernel.sh                 # dry-run
  sudo bash scripts/ventana-kernel.sh --apply         # respaldo + snapshot (sin reiniciar)
  sudo bash scripts/ventana-kernel.sh --apply --upgrade
  sudo CONFIRM_REBOOT=YES bash scripts/ventana-kernel.sh --apply --reboot
  sudo bash scripts/ventana-kernel.sh --check [--work-dir DIR]

Crea /var/backups/gamea-pki/ventana-kernel-<fecha>/ con:
  - preflight.log, backup.log, verify.log, apt.log
  - estado previo (kernel, dpkg, docker ps/inspect, systemd, iptables, df)
  - state.env para la validación posterior

El reinicio requiere --reboot y CONFIRM_REBOOT=YES.
Reversión: arrancar el kernel anterior desde GRUB (docs/18-ventana-kernel.md).
EOF
}

WORK_FROM_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply) MODE="apply" ;;
    --dry-run) MODE="dry-run" ;;
    --upgrade) DO_UPGRADE=1 ;;
    --reboot) DO_REBOOT=1 ;;
    --check) MODE="check" ;;
    --work-dir) shift; WORK_FROM_ARG="${1:-}" ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Argumento no reconocido: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [[ "${MODE}" == "check" ]]; then
  WORK="${WORK_FROM_ARG:-$(ls -dt "${BACKUP_ROOT}"/ventana-kernel-* 2>/dev/null | head -n1 || true)}"
  [[ -n "${WORK}" && -f "${WORK}/state.env" ]] \
    || die "No encuentro ${BACKUP_ROOT}/ventana-kernel-*/state.env (usar --work-dir)."
  exec bash "${REPO_DIR}/scripts/post-ventana-kernel.sh" "${WORK}"
fi

if [[ "${EUID}" -ne 0 ]]; then
  die "Ejecutar como root (sudo)."
fi
if [[ "${REPO_DIR}" != "/root/gamea-pki" ]]; then
  die "REPO_DIR debe ser /root/gamea-pki: las instrucciones asumen esa ruta."
fi
if [[ "${DOMAIN}" != "ssl.ca.elalto.gob.bo" ]]; then
  die "DOMAIN debe ser ssl.ca.elalto.gob.bo; no renombrar la CA."
fi
[[ -d "${REPO_DIR}/.git" ]] || die "No existe el repositorio ${REPO_DIR}."
[[ "$(git -C "${REPO_DIR}" rev-parse --abbrev-ref HEAD)" == "main" ]] \
  || die "El repositorio debe estar en main."
[[ -z "$(git -C "${REPO_DIR}" status --porcelain)" ]] \
  || die "El repositorio tiene cambios locales; commitear o stashear antes de la ventana."
for f in scripts/backup.sh scripts/verificar-respaldo.sh \
         scripts/preflight-ventana-kernel.sh scripts/post-ventana-kernel.sh; do
  [[ -e "${REPO_DIR}/${f}" ]] || die "Falta ${REPO_DIR}/${f}."
done
[[ -r "${PASS_FILE}" ]] || die "No se puede leer ${PASS_FILE}."

exec 9>"/run/gamea-pki-ventana-kernel.lock"
flock -n 9 || die "Otra ventana de kernel está en curso (lock en /run)."

RUNNING_KERNEL="$(uname -r)"

log "Preflight de solo lectura..."
preflight_out="$(bash "${REPO_DIR}/scripts/preflight-ventana-kernel.sh" 2>&1)" && preflight_rc=0 || preflight_rc=$?
printf '%s\n' "${preflight_out}"
[[ "${preflight_rc}" -eq 0 ]] || die "Preflight con fallos; no se continúa."

if [[ "${RUNNING_KERNEL}" == "${TARGET_KERNEL}" ]]; then
  die "El host ya ejecuta ${TARGET_KERNEL}; no hay reinicio pendiente por kernel."
fi

if [[ "${MODE}" == "dry-run" ]]; then
  cat <<EOF

== Plan (dry-run; no se modifica ni reinicia nada) ==
1. Ejecutar preflight (OK) y crear ${BACKUP_ROOT}/ventana-kernel-<fecha>/.
2. Respaldar y verificar:
   - bash scripts/backup.sh (regla actual; aborta si root_ca_key está en el host)
   - sha256sum -c del respaldo
   - bash scripts/verificar-respaldo.sh <respaldo> (incluye Authelia)
3. Guardar estado previo: uname, dpkg, docker ps/inspect, systemd, iptables, df.
4. Parchear (solo con --upgrade): apt-get update + upgrade --with-new-pkgs,
   needrestart en modo lista (los servicios se reinician con el reboot).
5. Confirmar que linux-image-${TARGET_KERNEL} y /boot/vmlinuz-${TARGET_KERNEL}
   existen y validar portal/CA una última vez.
6. Escribir state.env y la validación post-reinicio.
7. Reiniciar SOLO con --reboot y CONFIRM_REBOOT=YES.

Kernel actual: ${RUNNING_KERNEL} -> objetivo: ${TARGET_KERNEL}
Para preparar: sudo bash ${REPO_DIR}/scripts/ventana-kernel.sh --apply$([[ "${DO_UPGRADE}" -eq 1 ]] && printf ' --upgrade')
EOF
  exit 0
fi

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
WORK_DIR="${BACKUP_ROOT}/ventana-kernel-${STAMP}"
install -d -m 700 "${BACKUP_ROOT}" "${WORK_DIR}"
printf '%s\n' "${preflight_out}" > "${WORK_DIR}/preflight.log"

log "Guardando estado previo en ${WORK_DIR}..."
{
  uname -a
  printf '\nfecha UTC: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf 'uptime: %s\n' "$(uptime -p 2>/dev/null || echo '?')"
} > "${WORK_DIR}/kernel.before"
dpkg-query -W -f='${Package} ${Version} ${Status}\n' 'linux-image-*' \
  > "${WORK_DIR}/dpkg-kernel.before" 2>/dev/null || true
docker ps --format '{{.Names}}\t{{.Image}}' | sort > "${WORK_DIR}/docker-ps.before"
docker ps -q | xargs -r docker inspect > "${WORK_DIR}/docker-inspect.before.json" 2>/dev/null || true
systemctl --failed --no-pager > "${WORK_DIR}/systemd-failed.before" 2>/dev/null || true
iptables-save > "${WORK_DIR}/iptables.before" 2>/dev/null || true
df -h > "${WORK_DIR}/df.before" 2>/dev/null || true
free -h > "${WORK_DIR}/free.before" 2>/dev/null || true
ip route > "${WORK_DIR}/route.before" 2>/dev/null || true
AUTHELIA_EXPECTED=0
if docker ps --format '{{.Names}}' | grep -qx 'gamea-authelia'; then
  AUTHELIA_EXPECTED=1
fi

log "Respaldo cifrado previo..."
BACKUP_PASSPHRASE_FILE="${PASS_FILE}" \
  bash "${REPO_DIR}/scripts/backup.sh" 2>&1 | tee "${WORK_DIR}/backup.log"
LATEST="$(ls -t "${BACKUP_ROOT}"/gamea-stepca-*.tar.gz.gpg 2>/dev/null | head -n1 || true)"
[[ -n "${LATEST}" && -s "${LATEST}" ]] || die "No se generó un respaldo válido."
ok "respaldo: $(basename "${LATEST}")"

log "Verificando checksum del respaldo..."
( cd / && sha256sum -c "${LATEST}.sha256" ) 2>&1 | tee "${WORK_DIR}/sha256.log"

log "Verificando contenido del respaldo (incluye Authelia)..."
BACKUP_PASSPHRASE_FILE="${PASS_FILE}" \
  bash "${REPO_DIR}/scripts/verificar-respaldo.sh" "${LATEST}" 2>&1 \
  | tee "${WORK_DIR}/verify.log"

if [[ "${DO_UPGRADE}" -eq 1 ]]; then
  log "Actualizando paquetes (sin reiniciar servicios; needrestart en modo lista)..."
  {
    DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 \
      apt-get update
    DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 \
      apt-get -y -o Dpkg::Options::='--force-confold' --with-new-pkgs upgrade
  } 2>&1 | tee "${WORK_DIR}/apt.log"
else
  warn "sin --upgrade: no se instalan paquetes; se usará el kernel ya instalado."
fi

target_state="$(dpkg-query -W -f='${Status}' "linux-image-${TARGET_KERNEL}" 2>/dev/null || true)"
[[ "${target_state}" == "install ok installed" ]] \
  || die "linux-image-${TARGET_KERNEL} no está instalado; repetir con --upgrade."
[[ -e "/boot/vmlinuz-${TARGET_KERNEL}" ]] \
  || die "Falta /boot/vmlinuz-${TARGET_KERNEL}; no se reinicia."
ok "kernel objetivo instalado: ${TARGET_KERNEL}"

cat > "${WORK_DIR}/state.env" <<EOF
STAMP='${STAMP}'
DOMAIN='${DOMAIN}'
TARGET_KERNEL='${TARGET_KERNEL}'
RUNNING_BEFORE='${RUNNING_KERNEL}'
BACKUP_FILE='${LATEST}'
AUTHELIA_EXPECTED='${AUTHELIA_EXPECTED}'
EOF

check_http() {
  local label="$1" url="$2" port="$3" expected="$4" code
  code="$(curl -k -sS -o /dev/null -w '%{http_code}' --max-time 10 --noproxy '*' \
    --resolve "${DOMAIN}:${port}:127.0.0.1" "${url}" 2>/dev/null || true)"
  if [[ "${code}" == "${expected}" ]]; then
    ok "${label} -> ${code}"
  else
    die "${label} -> ${code:-sin respuesta} (esperado ${expected})"
  fi
}

log "Validación final antes del reinicio..."
check_http "HTTP /" "http://${DOMAIN}/" 80 200
check_http "HTTPS /" "https://${DOMAIN}/" 443 200
check_http "HTTPS /roots.pem" "https://${DOMAIN}/roots.pem" 443 200
check_http "HTTPS /health" "https://${DOMAIN}/health" 443 200
check_http "HTTPS /1.0/health" "https://${DOMAIN}/1.0/health" 443 404
check_http "CA :9000/health" "https://${DOMAIN}:9000/health" 9000 200
if [[ "${AUTHELIA_EXPECTED}" -eq 1 ]]; then
  check_http "Authelia /auth/" "https://${DOMAIN}/auth/" 443 200
fi
cert_file="${CERT_DIR}/${DOMAIN}.crt"
file_fp="$(openssl x509 -in "${cert_file}" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2 || true)"
served_fp="$(timeout 10 openssl s_client -connect 127.0.0.1:443 -servername "${DOMAIN}" </dev/null 2>/dev/null \
  | openssl x509 -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2 || true)"
[[ -n "${file_fp}" && "${file_fp}" == "${served_fp}" ]] \
  || die "Traefik no sirve el certificado de ${cert_file}."
ok "Traefik sirve el certificado del archivo."

if [[ "${DO_REBOOT}" -ne 1 ]]; then
  cat <<EOF

== Ventana preparada (sin reiniciar) ==
Respaldo y estado: ${WORK_DIR}
Para reiniciar en el kernel objetivo:
  sudo CONFIRM_REBOOT=YES bash ${REPO_DIR}/scripts/ventana-kernel.sh --apply --reboot
  (ese comando genera un respaldo nuevo y repite el preflight antes de reiniciar)

Tras el reinicio, validar con:
  sudo bash ${REPO_DIR}/scripts/ventana-kernel.sh --check
EOF
  exit 0
fi

if [[ "${CONFIRM_REBOOT:-}" != "YES" ]]; then
  die "Para reiniciar defina CONFIRM_REBOOT=YES (evita reinicios accidentales)."
fi

cat <<EOF

== Reinicio programado ==
Kernel actual:    ${RUNNING_KERNEL}
Kernel objetivo:  ${TARGET_KERNEL}
Respaldo:         ${LATEST}
Validación:       ${WORK_DIR}/state.env
Si el host no vuelve, usar la consola del hipervisor y arrancar el kernel
anterior desde GRUB (docs/18-ventana-kernel.md).

EOF
sync
systemctl reboot
