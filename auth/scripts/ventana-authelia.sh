#!/usr/bin/env bash
# Ventana de activación de Authelia para /auth (MFA de futuras rutas /admin).
#
# Clase C: publica el portal de login y toca la configuración dinámica de
# Traefik. No ejecutar sin ventana, secretos preparados y autorización.
# Por defecto es dry-run. No crea usuarios, secretos ni la app administrativa.
#
# Requisitos previos:
#   - Ventana P0 aplicada: cadena GAMEA-PKI activa con DROP por defecto.
#   - ../auth/configuration.yml, ../auth/users.yml y ../auth/secrets/* listos.
#   - ../auth/.env (opcional) con AUTHELIA_IMAGE fijada, nunca :latest.
#
# Uso:
#   cd /root/gamea-pki/auth
#   sudo bash scripts/ventana-authelia.sh              # dry-run
#   sudo bash scripts/ventana-authelia.sh --apply      # activar /auth
#
# Rollback generado en /var/backups/gamea-pki/authelia-<fecha>/rollback.sh.
# No publica /admin: esa ruta pertenece a la futura app administrativa.

set -euo pipefail
umask 077

REPO_DIR="${REPO_DIR:-/root/gamea-pki}"
AUTH_DIR="${AUTH_DIR:-${REPO_DIR}/auth}"
DOMAIN="${DOMAIN:-ssl.ca.elalto.gob.bo}"
BACKUP_ROOT="${BACKUP_ROOT:-/var/backups/gamea-pki}"
DYNAMIC_DIR="/data/coolify/proxy/dynamic"
AUTHELIA_YML="${DYNAMIC_DIR}/authelia.yml"
COMPOSE_BASE="${AUTH_DIR}/docker-compose.authelia.yml"
COMPOSE_TRAEFIK="${AUTH_DIR}/docker-compose.authelia.traefik.yml"
MIDDLEWARE_SRC="${AUTH_DIR}/traefik/dynamic-authelia.example.yml"
P0_PREFLIGHT="${REPO_DIR}/scripts/preflight-ventana-p0.sh"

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
  sudo bash scripts/ventana-authelia.sh           # dry-run
  sudo bash scripts/ventana-authelia.sh --apply   # activar /auth
  sudo bash scripts/ventana-authelia.sh --help

No crea secretos, usuarios ni la app /admin. Prepara y valida:
  - firewall GAMEA-PKI activo (ventana P0 ya aplicada),
  - configuration.yml, users.yml y secrets/ con permisos restrictivos,
  - imagen Authelia fijada (no :latest),
  - respaldo en /var/backups/gamea-pki/authelia-<fecha>/ con rollback.sh.

Rollback: sudo bash /var/backups/gamea-pki/authelia-<fecha>/rollback.sh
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
  die "REPO_DIR debe ser /root/gamea-pki: el compose y las unidades usan esa ruta."
fi
if [[ "${AUTH_DIR}" != "/root/gamea-pki/auth" ]]; then
  die "AUTH_DIR debe ser /root/gamea-pki/auth."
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
  git -C "${REPO_DIR}" status --porcelain | sed -n '1,10p' >&2 || true
  die "El repositorio tiene cambios locales; commitear o stashear antes de la ventana."
fi

for cmd in curl openssl docker git iptables systemctl timedatectl grep sed stat; do
  command -v "${cmd}" >/dev/null 2>&1 || die "Falta el comando ${cmd}."
done
docker compose version >/dev/null 2>&1 || die "Docker Compose v2 no está disponible."

for f in \
  "${P0_PREFLIGHT}" \
  "${COMPOSE_BASE}" \
  "${COMPOSE_TRAEFIK}" \
  "${MIDDLEWARE_SRC}" \
  "${AUTH_DIR}/configuration.yml" \
  "${AUTH_DIR}/users.yml" \
  "${AUTH_DIR}/secrets/jwt_secret" \
  "${AUTH_DIR}/secrets/session_secret" \
  "${AUTH_DIR}/secrets/storage_encryption_key"; do
  [[ -s "${f}" ]] || die "Falta o está vacío: ${f}."
done

# Configuración obligatoria: Authelia escucha bajo /auth y niega por defecto.
grep -q "tcp://:9091/auth" "${AUTH_DIR}/configuration.yml" \
  || die "configuration.yml no declara server.address tcp://:9091/auth."
grep -q "default_policy: 'deny'" "${AUTH_DIR}/configuration.yml" \
  || die "configuration.yml no declara access_control.default_policy: deny."

# Usuarios: no aceptar el placeholder del ejemplo.
if grep -q '<hash-argon2id-generado-localmente>' "${AUTH_DIR}/users.yml"; then
  die "users.yml todavía contiene el hash placeholder; generar el hash Argon2id."
fi
# El hash debe ser un Argon2id completo que empiece justo con $argon2id$.
# Fallan aquí los residuos de plantilla ('<$argon2id$'), el prefijo 'Digest: '
# al copiar la salida, comillas dobles mal cerradas, un hash partido en varias
# líneas por el editor o un archivo guardado con CRLF.
password_lines="$(grep -cE '^[[:space:]]*password:' "${AUTH_DIR}/users.yml" || true)"
if [[ "${password_lines}" -ne 1 ]]; then
  die "users.yml debe tener exactamente una línea 'password:'; encontradas ${password_lines}."
fi
password_value="$(sed -nE 's/^[[:space:]]*password:[[:space:]]*//p' "${AUTH_DIR}/users.yml")"
password_value="${password_value%"${password_value##*[![:space:]]}"}"
password_value="${password_value#\'}"; password_value="${password_value%\'}"
password_value="${password_value#\"}"; password_value="${password_value%\"}"
argon2_re='^\$argon2id\$v=[0-9]+\$m=[0-9]+,t=[0-9]+,p=[0-9]+\$[A-Za-z0-9+/]+\$[A-Za-z0-9+/]+$'
if [[ ! "${password_value}" =~ ${argon2_re} ]]; then
  die "users.yml: password no es un Argon2id completo (empieza por '${password_value:0:14}…'); regenerar el hash y escribirlo sin editor."
fi
ok "hash Argon2id con formato válido."
if grep -q 'nombre.apellido' "${AUTH_DIR}/users.yml"; then
  warn "users.yml todavía menciona el usuario de ejemplo 'nombre.apellido'."
fi

# Sintaxis completa de users.yml: un error de YAML (por ejemplo, un ':' suelto
# o una indentación rota) hace que Authelia entre en bucle de reinicio justo
# después de tocar Traefik. Se valida antes, con PyYAML si está disponible.
if command -v python3 >/dev/null 2>&1; then
  usuarios_check="$(python3 - "${AUTH_DIR}/users.yml" <<'PY' 2>&1
import sys
try:
    import yaml
except ImportError:
    print('SIN_PYYAML')
    sys.exit(0)
try:
    with open(sys.argv[1], encoding='utf-8') as fh:
        doc = yaml.safe_load(fh)
except Exception as exc:
    print(f'YAML inválido: {exc}')
    sys.exit(0)
users = doc.get('users') if isinstance(doc, dict) else None
if not isinstance(users, dict) or not users:
    print("falta el mapa 'users:' con al menos un usuario")
    sys.exit(0)
for name, data in users.items():
    if not isinstance(data, dict):
        print(f'usuario {name}: debe ser un mapa de campos')
        sys.exit(0)
    pw = data.get('password', '')
    if not isinstance(pw, str) or not pw.startswith('$argon2id$v='):
        print(f'usuario {name}: password no es un hash Argon2id')
        sys.exit(0)
    faltan = [k for k in ('displayname', 'email') if k not in data]
    if faltan:
        print(f"usuario {name}: faltan {', '.join(faltan)}")
        sys.exit(0)
print('OK')
PY
)"
  case "${usuarios_check}" in
    OK) ok "users.yml: YAML válido y usuarios con hash, displayname y email." ;;
    SIN_PYYAML) warn "PyYAML no disponible; no se valida la sintaxis de users.yml (instalar python3-yaml para el preflight)." ;;
    *) die "users.yml inválido: ${usuarios_check}." ;;
  esac
else
  warn "python3 no disponible; no se valida la sintaxis de users.yml."
fi

# Permisos: secretos 0400/0600; users.yml sin lectura para otros.
for f in \
  "${AUTH_DIR}/secrets/jwt_secret" \
  "${AUTH_DIR}/secrets/session_secret" \
  "${AUTH_DIR}/secrets/storage_encryption_key"; do
  perms="$(stat -c '%a' "${f}")"
  case "${perms}" in
    400|600) ok "permisos ${perms}: ${f}" ;;
    *) die "Permisos ${perms} en ${f}; usar 0400 o 0600." ;;
  esac
done
users_perms="$(stat -c '%a' "${AUTH_DIR}/users.yml")"
if (( 8#${users_perms} & 8#007 )); then
  die "users.yml es legible/escribible por otros (${users_perms}); restringir a 0600/0640."
fi
ok "permisos de users.yml: ${users_perms}"

# Imagen fijada: no aceptar :latest ni una imagen sin tag.
if [[ -f "${AUTH_DIR}/.env" ]]; then
  image="$(grep -E '^AUTHELIA_IMAGE=' "${AUTH_DIR}/.env" | tail -n1 | cut -d= -f2- || true)"
  if [[ -n "${image}" && ( "${image}" == *":latest" || "${image}" == "authelia/authelia" ) ]]; then
    die "AUTHELIA_IMAGE no está fijada (${image}); usar tag exacto o digest."
  fi
  [[ -n "${image}" ]] && ok "imagen Authelia desde .env: ${image}"
else
  warn "No existe auth/.env; se usarán los valores por defecto del compose (imagen fijada)."
fi
if grep -Eq "image:.*authelia/authelia(:latest)?['\"]?$" "${COMPOSE_BASE}"; then
  die "El compose usa authelia/authelia sin tag o :latest."
fi

# Red de Traefik y estado previo: no pisar una instalación existente.
docker network inspect coolify >/dev/null 2>&1 || die "No existe la red Docker 'coolify'."
existing="$(docker ps -a --format '{{.Names}}' | grep -x 'gamea-authelia' || true)"
[[ -z "${existing}" ]] || die "Ya existe el contenedor gamea-authelia; revisar/retirar antes de la ventana."

# Firewall P0 obligatorio antes de publicar /auth.
firewall_rules="$(iptables -S GAMEA-PKI 2>/dev/null || true)"
[[ -n "${firewall_rules}" ]] || die "GAMEA-PKI no está aplicada; ejecutar primero scripts/ventana-p0.sh --apply."
iptables -C DOCKER-USER -j GAMEA-PKI 2>/dev/null || die "GAMEA-PKI no está enganchada a DOCKER-USER."
grep -q -- '-j DROP' <<<"${firewall_rules}" || die "Falta el DROP por defecto en GAMEA-PKI."
ok "firewall P0 activo."

# NTP: TOTP depende de la hora.
sync="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)"
[[ "${sync}" == "yes" ]] || die "NTP no sincronizado (NTPSynchronized=${sync:-?}); TOTP fallaría."
ok "NTP sincronizado."

log "Preflight P0 (solo lectura)..."
bash "${P0_PREFLIGHT}" || die "Preflight P0 con fallos; no se activa Authelia."

http_code() {
  local url="$1" port="$2"
  curl -k -sS -o /dev/null -w '%{http_code}' --max-time 10 --noproxy '*' \
    --resolve "${DOMAIN}:${port}:127.0.0.1" "${url}" 2>/dev/null || true
}

body_hash() {
  local url="$1" port="$2"
  curl -fsS -k --max-time 10 --noproxy '*' \
    --resolve "${DOMAIN}:${port}:127.0.0.1" "${url}" 2>/dev/null \
    | openssl dgst -sha256 | awk '{print $NF}' || true
}

# El portal usa try_files ... /index.html: rutas desconocidas como /auth/ y
# /admin/ devuelven 200 con el index del portal hasta que exista un router.
# No exigir 404: comparar el cuerpo con el index del portal.
portal_code="$(http_code "https://${DOMAIN}/" 443)"
[[ "${portal_code}" == "200" ]] || die "El portal / no responde 200 (${portal_code:-sin respuesta})."
portal_hash="$(body_hash "https://${DOMAIN}/" 443)"
[[ -n "${portal_hash}" ]] || die "No se pudo calcular el hash del index del portal."

auth_code="$(http_code "https://${DOMAIN}/auth/" 443)"
if [[ "${auth_code}" == "404" ]]; then
  ok "/auth/ libre (404)."
elif [[ "${auth_code}" == "200" ]]; then
  auth_hash="$(body_hash "https://${DOMAIN}/auth/" 443)"
  if [[ -n "${auth_hash}" && "${auth_hash}" == "${portal_hash}" ]]; then
    ok "/auth/ sin router propio (index del portal)."
  else
    die "/auth/ ya devuelve contenido distinto al portal (${auth_code}); revisar antes de activar."
  fi
else
  die "/auth/ responde ${auth_code:-sin respuesta}; se esperaba 404 o el index del portal."
fi

admin_code="$(http_code "https://${DOMAIN}/admin/" 443)"
if [[ "${admin_code}" == "404" ]]; then
  ok "/admin/ libre (404)."
elif [[ "${admin_code}" == "200" ]]; then
  admin_hash="$(body_hash "https://${DOMAIN}/admin/" 443)"
  if [[ -n "${admin_hash}" && "${admin_hash}" == "${portal_hash}" ]]; then
    ok "/admin/ sin router admin (index del portal)."
  else
    die "/admin/ ya devuelve contenido distinto al portal (${admin_code}); revisar routers existentes."
  fi
else
  die "/admin/ responde ${admin_code:-sin respuesta}; revisar routers existentes antes de continuar."
fi

log "Validando compose (sin crear contenedores)..."
(cd "${AUTH_DIR}" && docker compose \
  -f "${COMPOSE_BASE}" \
  -f "${COMPOSE_TRAEFIK}" \
  config >/dev/null) || die "docker compose config falló."
ok "compose base + override válido."

if [[ "${MODE}" == "dry-run" ]]; then
  cat <<EOF

== Plan Authelia (dry-run; no se modifica nada) ==
1. Respaldo en ${BACKUP_ROOT}/authelia-<fecha>/:
   - ${DYNAMIC_DIR} (incluye authelia.yml si existe)
   - configuration.yml, users.yml, .env y secrets/ (modo 0700)
   - state.env + rollback.sh
2. Validar configuración en contenedor efímero:
   docker compose -f ${COMPOSE_BASE} run --rm gamea-authelia \\
     authelia config validate --config /config/configuration.yml
3. Instalar ${AUTHELIA_YML} desde ${MIDDLEWARE_SRC}.
4. docker compose -f ${COMPOSE_BASE} -f ${COMPOSE_TRAEFIK} up -d
5. Validar que /auth/ sea Authelia (cuerpo distinto al index del portal),
   /auth/api/health, portal, CA y ausencia de puertos publicados.
6. Si falla, bajar el compose, restaurar authelia.yml y conservar el volumen.

No se crea /admin, no se crean usuarios ni secretos.
Para activar: sudo bash ${AUTH_DIR}/scripts/ventana-authelia.sh --apply
EOF
  exit 0
fi

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
WORK_DIR="${BACKUP_ROOT}/authelia-${STAMP}"
install -d -m 700 "${BACKUP_ROOT}" "${WORK_DIR}"

AUTHELIA_YML_EXISTED=0
if [[ -f "${AUTHELIA_YML}" ]]; then
  AUTHELIA_YML_EXISTED=1
fi
cat > "${WORK_DIR}/state.env" <<EOF
AUTHELIA_YML_EXISTED=${AUTHELIA_YML_EXISTED}
EOF

log "Respaldando configuración y secretos en ${WORK_DIR}..."
cp -a "${DYNAMIC_DIR}" "${WORK_DIR}/dynamic"
[[ -f "${AUTHELIA_YML}" ]] && cp -a "${AUTHELIA_YML}" "${WORK_DIR}/authelia.yml" || true
cp -a "${AUTH_DIR}/configuration.yml" "${WORK_DIR}/configuration.yml"
cp -a "${AUTH_DIR}/users.yml" "${WORK_DIR}/users.yml"
[[ -f "${AUTH_DIR}/.env" ]] && cp -a "${AUTH_DIR}/.env" "${WORK_DIR}/.env" || true
cp -a "${AUTH_DIR}/secrets" "${WORK_DIR}/secrets"

cat > "${WORK_DIR}/rollback.sh" <<'ROLLBACK'
#!/usr/bin/env bash
set -euo pipefail
[[ "${EUID}" -eq 0 ]] || { echo "Ejecutar como root."; exit 1; }
STATE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${STATE_DIR}/state.env"
AUTH_DIR="/root/gamea-pki/auth"
DOMAIN="ssl.ca.elalto.gob.bo"

echo "== Rollback Authelia =="
(cd "${AUTH_DIR}" && docker compose \
  -f docker-compose.authelia.yml \
  -f docker-compose.authelia.traefik.yml \
  down 2>/dev/null) || true

if [[ "${AUTHELIA_YML_EXISTED}" -eq 1 && -f "${STATE_DIR}/authelia.yml" ]]; then
  install -m 0644 "${STATE_DIR}/authelia.yml" /data/coolify/proxy/dynamic/authelia.yml
else
  rm -f /data/coolify/proxy/dynamic/authelia.yml
fi

echo "Volumen authelia_data conservado (no se ejecutó down -v)."

body_hash() {
  local url="$1"
  curl -fsS -k --max-time 5 --noproxy '*' \
    --resolve "${DOMAIN}:443:127.0.0.1" "${url}" 2>/dev/null \
    | openssl dgst -sha256 | awk '{print $NF}' || true
}

portal_hash="$(body_hash "https://${DOMAIN}/")"
for _ in $(seq 1 15); do
  code="$(curl -k -sS -o /dev/null -w '%{http_code}' --max-time 5 --noproxy '*' \
    --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/auth/" 2>/dev/null || true)"
  if [[ "${code}" == "404" ]]; then
    break
  fi
  if [[ "${code}" == "200" ]]; then
    auth_hash="$(body_hash "https://${DOMAIN}/auth/")"
    [[ -n "${auth_hash}" && "${auth_hash}" == "${portal_hash}" ]] && break
  fi
  sleep 1
done
echo "Verificar desde la estación de administración:"
echo "  curl -k -I https://${DOMAIN}/auth/       # esperado 404 o index del portal (sin Authelia)"
echo "  curl -k -I https://${DOMAIN}/            # esperado 200"
echo "  curl -k -I https://${DOMAIN}:9000/health # esperado 200"
ROLLBACK
chmod 700 "${WORK_DIR}/rollback.sh"

on_exit() {
  local status=$?
  if [[ "${ARMED}" -eq 1 && "${COMPLETED}" -ne 1 ]]; then
    printf '\n[FAIL] Ventana Authelia incompleta (status %s); ejecutando rollback...\n' "${status}" >&2
    bash "${WORK_DIR}/rollback.sh" || true
  fi
  exit "${status}"
}
trap on_exit EXIT
trap 'exit 130' INT TERM
ARMED=1

log "Validando configuración de Authelia en contenedor efímero..."
validate_log="${WORK_DIR}/config-validate.log"
if ! (cd "${AUTH_DIR}" && docker compose \
  -f "${COMPOSE_BASE}" \
  run --rm gamea-authelia \
  authelia config validate --config /config/configuration.yml) >"${validate_log}" 2>&1; then
  tail -n 50 "${validate_log}" >&2 || true
  die "authelia config validate falló; revisar ${validate_log}."
fi
ok "configuration.yml válido."

log "Instalando middleware ${AUTHELIA_YML}..."
install -m 0644 "${MIDDLEWARE_SRC}" "${AUTHELIA_YML}"

log "Levantando Authelia con router /auth..."
(cd "${AUTH_DIR}" && docker compose \
  -f "${COMPOSE_BASE}" \
  -f "${COMPOSE_TRAEFIK}" \
  up -d)

code=""
state=""
for _ in $(seq 1 30); do
  # Un bucle de reinicio (users.yml/configuration.yml inválidos) devolvería un
  # 200 fugaz de Traefik o de la propia Authelia: detectarlo de inmediato.
  state="$(docker inspect -f '{{.State.Status}}' gamea-authelia 2>/dev/null || true)"
  case "${state}" in
    restarting|exited|dead)
      docker logs --tail=80 gamea-authelia 2>&1 || true
      die "gamea-authelia no arranca (${state}); revisar users.yml y configuration.yml (log arriba)."
      ;;
  esac
  code="$(http_code "https://${DOMAIN}/auth/" 443)"
  if [[ "${code}" == "200" ]]; then
    auth_hash="$(body_hash "https://${DOMAIN}/auth/" 443)"
    if [[ -n "${auth_hash}" && "${auth_hash}" != "${portal_hash}" ]]; then
      break
    fi
  elif [[ "${code}" == "302" ]]; then
    break
  fi
  sleep 2
done
[[ "${code}" == "200" || "${code}" == "302" ]] || die "/auth/ no respondió 200/302 (${code:-sin respuesta})."
ok "/auth/ responde ${code}."

state="$(docker inspect -f '{{.State.Status}}' gamea-authelia 2>/dev/null || true)"
if [[ "${state}" != "running" ]]; then
  docker logs --tail=80 gamea-authelia 2>&1 || true
  die "gamea-authelia no está running (${state:-?})."
fi
# .NetworkSettings.Ports incluye los puertos EXPOSE de la imagen con valor
# null; eso no es una publicación en el host. Solo fallar si hay HostPort.
published_ports="$(docker inspect -f '{{range $p, $conf := .NetworkSettings.Ports}}{{range $conf}}{{if .HostPort}}{{$p}}=>{{.HostIp}}:{{.HostPort}} {{end}}{{end}}{{end}}' gamea-authelia 2>/dev/null || true)"
if [[ -n "${published_ports// /}" ]]; then
  die "gamea-authelia publica puertos (${published_ports}); debe quedar solo tras Traefik."
fi
network_ok="$(docker inspect -f '{{if index .NetworkSettings.Networks "coolify"}}yes{{end}}' gamea-authelia 2>/dev/null || true)"
[[ "${network_ok}" == "yes" ]] || die "gamea-authelia no está en la red coolify."
ok "contenedor running, sin puertos publicados y en la red coolify."
docker logs --tail=30 gamea-authelia 2>&1 || true

check_code() {
  local label="$1" url="$2" port="$3" expected="$4" code
  code="$(http_code "${url}" "${port}")"
  if [[ "${code}" == "${expected}" ]]; then
    ok "${label} -> ${code}"
  else
    die "${label} -> ${code:-sin respuesta} (esperado ${expected})"
  fi
}
auth_final="$(http_code "https://${DOMAIN}/auth/" 443)"
if [[ "${auth_final}" == "302" ]]; then
  ok "Authelia /auth/ -> 302 (redirección de login)."
elif [[ "${auth_final}" == "200" ]]; then
  auth_final_hash="$(body_hash "https://${DOMAIN}/auth/" 443)"
  if [[ -n "${auth_final_hash}" && "${auth_final_hash}" != "${portal_hash}" ]]; then
    ok "Authelia /auth/ -> 200 (contenido propio, distinto del portal)."
  else
    die "/auth/ sigue sirviendo el index del portal; el router de Authelia no está activo."
  fi
else
  die "Authelia /auth/ -> ${auth_final:-sin respuesta} (esperado 200/302)."
fi

health_code="$(http_code "https://${DOMAIN}/auth/api/health" 443)"
if [[ "${health_code}" == "200" ]]; then
  health_hash="$(body_hash "https://${DOMAIN}/auth/api/health" 443)"
  if [[ -n "${health_hash}" && "${health_hash}" != "${portal_hash}" ]]; then
    ok "Authelia /auth/api/health -> 200 (contenido propio)."
  else
    die "/auth/api/health devuelve el index del portal; Authelia no está atendiendo."
  fi
else
  die "Authelia /auth/api/health -> ${health_code:-sin respuesta} (esperado 200)."
fi

check_code "Portal /" "https://${DOMAIN}/" 443 200
check_code "Portal /roots.pem" "https://${DOMAIN}/roots.pem" 443 200
check_code "Portal /health" "https://${DOMAIN}/health" 443 200
check_code "Portal /1.0/health" "https://${DOMAIN}/1.0/health" 443 404
check_code "CA :9000/health" "https://${DOMAIN}:9000/health" 9000 200

admin_final="$(http_code "https://${DOMAIN}/admin/" 443)"
if [[ "${admin_final}" == "404" ]]; then
  ok "/admin/ sin app (404)."
elif [[ "${admin_final}" == "200" ]]; then
  admin_final_hash="$(body_hash "https://${DOMAIN}/admin/" 443)"
  if [[ -n "${admin_final_hash}" && "${admin_final_hash}" == "${portal_hash}" ]]; then
    ok "/admin/ sigue sirviendo el portal (sin router admin)."
  else
    die "/admin/ cambió a contenido distinto (${admin_final}); no se publicó app admin."
  fi
else
  die "/admin/ cambió (${admin_final:-sin respuesta}); no se publicó app admin; revisar."
fi

COMPLETED=1
trap - EXIT INT TERM
cat <<EOF

== Authelia /auth activo ==
Respaldo y rollback: ${WORK_DIR}
Rollback: sudo bash ${WORK_DIR}/rollback.sh

Alcance:
- /auth/ es el portal de login; no hay /admin publicado.
- El portal público, /roots.pem, /health y :9000 no pasan por Authelia.
- El volumen authelia_data se conserva; no se borra con el rollback.

Siguiente:
1. Probar login, TOTP/WebAuthn, logout y expiración (enrolamiento presencial).
2. Desplegar la app administrativa con RBAC, auditoría y token de CA server-side.
3. Recién entonces publicar /admin con el middleware authelia@file.
EOF
