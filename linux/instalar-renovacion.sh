#!/usr/bin/env bash
set -euo pipefail

# Instala el script de renovacion y las unidades systemd para un FQDN.
# Por defecto solo muestra el plan (dry-run); requiere --apply para escribir.
#
# Uso:
#   sudo ./instalar-renovacion.sh --fqdn app.elalto.gob.bo --service nginx [opciones]
#
# Opciones:
#   --fqdn <fqdn>             FQDN del certificado (obligatorio)
#   --service nginx|apache2   Servicio web a validar/recargar (def. nginx)
#   --cert-dir <dir>          Directorio de certificados (def. /etc/ssl/gamea)
#   --root-crt <file>         Root CA confiada
#   --ca-url <url>            URL de la CA
#   --expires-in <duracion>   Umbral de renovacion (def. auto = 1/3 de vigencia)
#   --allow-missing-cert      Instala aunque aun no exista el certificado
#   --no-enable               Instala pero no habilita/inicia el timer
#   --apply                   Ejecuta los cambios (sin esto es dry-run)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FQDN=""
SERVICIO="nginx"
CERT_DIR="/etc/ssl/gamea"
ROOT_CRT="/usr/local/share/ca-certificates/gamea-root-ca.crt"
CA_URL="https://ssl.ca.elalto.gob.bo:9000"
EXPIRES_IN="auto"
APPLY=0
ENABLE=1
ALLOW_MISSING_CERT=0

usage() {
  sed -n '4,20p' "$0" | sed 's/^# \{0,1\}//' >&2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --fqdn) FQDN="${2:-}"; shift 2 ;;
    --service) SERVICIO="${2:-}"; shift 2 ;;
    --cert-dir) CERT_DIR="${2:-}"; shift 2 ;;
    --root-crt) ROOT_CRT="${2:-}"; shift 2 ;;
    --ca-url) CA_URL="${2:-}"; shift 2 ;;
    --expires-in) EXPIRES_IN="${2:-}"; shift 2 ;;
    --allow-missing-cert) ALLOW_MISSING_CERT=1; shift ;;
    --no-enable) ENABLE=0; shift ;;
    --apply) APPLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: opcion desconocida: $1" >&2; usage; exit 1 ;;
  esac
done

if [[ -z "${FQDN}" ]]; then
  echo "ERROR: --fqdn es obligatorio." >&2
  usage
  exit 1
fi

if [[ ! "${FQDN}" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ || "${FQDN}" == *..* ]]; then
  echo "ERROR: FQDN invalido: ${FQDN}" >&2
  exit 1
fi

case "${SERVICIO}" in
  nginx|apache2) ;;
  *) echo "ERROR: --service debe ser nginx o apache2." >&2; exit 1 ;;
esac

SRC_SCRIPT="${SCRIPT_DIR}/renovar-certificado.sh"
SRC_SERVICE="${SCRIPT_DIR}/systemd/gamea-pki-renew@.service"
SRC_TIMER="${SCRIPT_DIR}/systemd/gamea-pki-renew@.timer"
DST_SCRIPT="/usr/local/sbin/gamea-pki-renovar.sh"
DST_SERVICE="/etc/systemd/system/gamea-pki-renew@.service"
DST_TIMER="/etc/systemd/system/gamea-pki-renew@.timer"
ENV_DIR="/etc/gamea-pki/renew"
ENV_FILE="${ENV_DIR}/${FQDN}.env"
CERT_FILE="${CERT_DIR}/${FQDN}.crt"
KEY_FILE="${CERT_DIR}/${FQDN}.key"
TIMER_UNIT="gamea-pki-renew@${FQDN}.timer"
SERVICE_UNIT="gamea-pki-renew@${FQDN}.service"

for f in "${SRC_SCRIPT}" "${SRC_SERVICE}" "${SRC_TIMER}"; do
  [[ -r "${f}" ]] || { echo "ERROR: falta archivo fuente: ${f}" >&2; exit 1; }
done

if [[ "${ALLOW_MISSING_CERT}" != "1" && ( ! -r "${CERT_FILE}" || ! -r "${KEY_FILE}" ) ]]; then
  echo "ERROR: no existen ${CERT_FILE} o ${KEY_FILE}." >&2
  echo "Emita primero el certificado con solicitar-certificado.sh o use --allow-missing-cert." >&2
  exit 1
fi

if [[ "${APPLY}" != "1" ]]; then
  echo "DRY-RUN (agregue --apply para ejecutar):"
  echo "  instalar ${SRC_SCRIPT} -> ${DST_SCRIPT} (0755)"
  echo "  instalar ${SRC_SERVICE} -> ${DST_SERVICE} (0644)"
  echo "  instalar ${SRC_TIMER} -> ${DST_TIMER} (0644)"
  echo "  crear ${ENV_FILE} (0600) con FQDN=${FQDN} SERVICE=${SERVICIO}"
  echo "  CERT_DIR=${CERT_DIR} ROOT_CRT=${ROOT_CRT} CA_URL=${CA_URL} EXPIRES_IN=${EXPIRES_IN}"
  if [[ "${ENABLE}" == "1" ]]; then
    echo "  systemctl daemon-reload && systemctl enable --now ${TIMER_UNIT}"
  else
    echo "  systemctl daemon-reload (timer no habilitado por --no-enable)"
  fi
  exit 0
fi

if [[ "$(id -u)" -ne 0 ]]; then
  echo "ERROR: --apply requiere root (sudo)." >&2
  exit 1
fi

BACKUP_DIR=""
TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
for existing in "${DST_SCRIPT}" "${DST_SERVICE}" "${DST_TIMER}" "${ENV_FILE}"; do
  if [[ -e "${existing}" ]]; then
    if [[ -z "${BACKUP_DIR}" ]]; then
      BACKUP_DIR="/var/backups/gamea-pki/renovacion-${TIMESTAMP}"
      install -d -m 700 "${BACKUP_DIR}"
    fi
    cp -a "${existing}" "${BACKUP_DIR}/$(basename "${existing}").pre"
  fi
done

install -m 0755 "${SRC_SCRIPT}" "${DST_SCRIPT}"
install -m 0644 "${SRC_SERVICE}" "${DST_SERVICE}"
install -m 0644 "${SRC_TIMER}" "${DST_TIMER}"

install -d -m 700 "${ENV_DIR}"
TMP_ENV="$(mktemp)"
trap 'rm -f "${TMP_ENV}"' EXIT
cat > "${TMP_ENV}" <<EOF
# Generado por linux/instalar-renovacion.sh (${TIMESTAMP})
FQDN=${FQDN}
SERVICE=${SERVICIO}
CA_URL=${CA_URL}
ROOT_CRT=${ROOT_CRT}
CERT_DIR=${CERT_DIR}
EXPIRES_IN=${EXPIRES_IN}
EOF
install -m 0600 "${TMP_ENV}" "${ENV_FILE}"

systemctl daemon-reload
if [[ "${ENABLE}" == "1" ]]; then
  systemctl enable --now "${TIMER_UNIT}"
fi

echo "Instalacion completada para ${FQDN} (${SERVICIO})."
if [[ -n "${BACKUP_DIR}" ]]; then
  echo "Respaldo de archivos previos: ${BACKUP_DIR}"
fi
echo "Prueba manual: sudo systemctl start ${SERVICE_UNIT}"
echo "Estado:         systemctl list-timers 'gamea-pki-renew@*'"
echo "Registro:       journalctl -u ${SERVICE_UNIT} -n 50 --no-pager"
