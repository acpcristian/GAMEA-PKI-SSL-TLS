#!/usr/bin/env bash
# Enrola un segundo factor TOTP para un usuario de Authelia.
#
# Genera el secreto en la base de Authelia y muestra el URI otpauth:// en
# pantalla para escanearlo o teclearlo en la app. NO escribe nada en archivos:
# el URI contiene el secreto compartido.
#
# Uso:
#   cd /root/gamea-pki/auth
#   sudo bash scripts/enrolar-totp.sh <usuario>
#   sudo bash scripts/enrolar-totp.sh <usuario> --force   # reemplaza el TOTP previo
#
# Requisitos: Authelia en ejecución, users.yml con el usuario, NTP sincronizado.
# Entrega el dispositivo y los códigos de recuperación en sesión presencial.
set -euo pipefail

AUTH_DIR="${AUTH_DIR:-/root/gamea-pki/auth}"
COMPOSE_FILE="${AUTH_DIR}/docker-compose.authelia.yml"
USERS_YML="${AUTH_DIR}/users.yml"
CONTAINER="gamea-authelia"
ISSUER="${TOTP_ISSUER:-GAMEA PKI}"

die() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }
ok() { printf '[OK]   %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }

USUARIO=""
FORCE=0
for arg in "$@"; do
  case "${arg}" in
    --force) FORCE=1 ;;
    -h|--help)
      sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    -*) die "Argumento no reconocido: ${arg}" ;;
    *)
      [[ -z "${USUARIO}" ]] || die "Solo se admite un usuario."
      USUARIO="${arg}"
      ;;
  esac
done

[[ "${EUID}" -eq 0 ]] || die "Ejecutar como root (sudo)."
[[ -n "${USUARIO}" ]] || die "Falta el usuario. Uso: sudo bash scripts/enrolar-totp.sh <usuario>"
[[ -f "${COMPOSE_FILE}" ]] || die "No existe ${COMPOSE_FILE}."
[[ -s "${USERS_YML}" ]] || die "No existe ${USERS_YML}."

docker inspect -f '{{.State.Status}}' "${CONTAINER}" >/dev/null 2>&1 \
  || die "No existe el contenedor ${CONTAINER}."
STATE="$(docker inspect -f '{{.State.Status}}' "${CONTAINER}")"
[[ "${STATE}" == "running" ]] || die "${CONTAINER} no está running (${STATE})."

# El usuario debe existir en users.yml; un typo crearía un TOTP huérfano.
if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null; then
  python3 - "${USERS_YML}" "${USUARIO}" <<'PY' || die "El usuario '${USUARIO}' no está en users.yml."
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1], encoding='utf-8')) or {}
sys.exit(0 if sys.argv[2] in (doc.get('users') or {}) else 1)
PY
else
  grep -qE "^[[:space:]]{2}${USUARIO}:[[:space:]]*$" "${USERS_YML}" \
    || die "El usuario '${USUARIO}' no está en users.yml."
fi
ok "usuario ${USUARIO} presente en users.yml"

sync_state="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)"
[[ "${sync_state}" == "yes" ]] || warn "NTP no sincronizado (NTPSynchronized=${sync_state:-?}); el TOTP fallará."

echo
echo "Se generará un TOTP nuevo para '${USUARIO}' (issuer '${ISSUER}')."
echo "El URI que sigue contiene el SECRETO: no redirigir la salida a archivos ni a logs."
echo "Si el usuario ya tenía un TOTP, use --force para reemplazarlo."
echo

cmd=(docker compose -f "${COMPOSE_FILE}" exec -T "${CONTAINER}"
  authelia storage user totp generate "${USUARIO}"
  --config /config/configuration.yml
  --issuer "${ISSUER}")
if [[ "${FORCE}" -eq 1 ]]; then
  cmd+=(--force)
fi

# shellcheck disable=SC2016
"${cmd[@]}"

cat <<EOF

== Siguiente ==
1. Escanee el URI/QR en la app TOTP del titular (o teclee el secreto).
2. Verifique un código antes de cerrar la sesión presencial.
3. Entregue códigos de recuperación offline; no los guarde en el servidor.
4. Registre fecha, usuario y responsable del enrolamiento.

Nota: el reto de segundo factor solo se ejerce en rutas con policy two_factor
(hoy /admin, aún sin app). Mientras no exista, la verificación es por código
en la app y por authelia access-control check-policy.
EOF
