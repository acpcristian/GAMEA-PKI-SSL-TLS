#!/usr/bin/env bash
# Cierre de A17: backend temporal en /admin detrás de authelia@file (clase C).
#
# Comprueba dos cosas sin tocar Authelia:
#   1. Sin sesión, Traefik + authelia@file intercepta /admin (302/401).
#   2. Con sesión 2FA, el backend recibe las cabeceras Remote-*.
#
# No modifica configuration.yml, no reinicia Authelia, no toca el portal ni la
# CA. Solo crea/elimina un contenedor desechable (nginx de eco) en la red
# `coolify`, con un router temporal de prioridad 300 (admin > portal 200).
#
# Uso:
#   sudo bash scripts/prueba-forwardauth.sh                  # estado/preflight
#   sudo CONFIRM_FORWARDAUTH=YES bash scripts/prueba-forwardauth.sh --apply
#   # abrir https://ssl.ca.elalto.gob.bo/admin con sesión 2FA
#   sudo bash scripts/prueba-forwardauth.sh --remove
#
# La regla `access_control` `^/admin(/.*)?$` con `policy: two_factor` ya está
# en configuration.yml; el script la verifica con `check-policy` antes de
# publicar el router. Si no existe, aborta y no se publica nada.

set -euo pipefail
umask 077

REPO_DIR="${REPO_DIR:-/root/gamea-pki}"
AUTH_DIR="${AUTH_DIR:-${REPO_DIR}/auth}"
DOMAIN="${DOMAIN:-ssl.ca.elalto.gob.bo}"
COMPOSE_TEST="${AUTH_DIR}/test/forwardauth/docker-compose.yml"
NGINX_CONF="${AUTH_DIR}/test/forwardauth/nginx.conf"
MIDDLEWARE="/data/coolify/proxy/dynamic/authelia.yml"
CT="gamea-pki-authz-echo"
MODE="status"

log() { printf '[%s] %s\n' "$(date -u +%H:%M:%SZ)" "$*"; }
ok() { printf '[ OK ] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
die() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Uso:
  sudo bash scripts/prueba-forwardauth.sh                  # estado/preflight
  sudo CONFIRM_FORWARDAUTH=YES bash scripts/prueba-forwardauth.sh --apply
  sudo bash scripts/prueba-forwardauth.sh --remove
  sudo bash scripts/prueba-forwardauth.sh --help

--apply  despliega el nginx de eco en /admin (router temporal, clase C).
--remove retira el contenedor; pide confirmar que ya viste Remote-* (o usar
         CONFIRM_REMOVE=YES si ya está verificado).
Sin argumentos: solo lectura (no despliega nada).

Requisitos: red `coolify`, Authelia running, middleware
/data/coolify/proxy/dynamic/authelia.yml y la regla ^/admin en two_factor.
No reinicia Authelia ni modifica configuration.yml.
EOF
}

for arg in "$@"; do
  case "${arg}" in
    --apply) MODE="apply" ;;
    --remove) MODE="remove" ;;
    --status|--check) MODE="status" ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Argumento no reconocido: %s\n' "${arg}" >&2; usage >&2; exit 2 ;;
  esac
done

[[ "${EUID}" -eq 0 ]] || die "Ejecutar como root (sudo)."

for cmd in curl docker git grep openssl; do
  command -v "${cmd}" >/dev/null 2>&1 || die "Falta el comando ${cmd}."
done
docker compose version >/dev/null 2>&1 || die "Docker Compose v2 no está disponible."

[[ -d "${REPO_DIR}/.git" ]] || die "No existe el repositorio ${REPO_DIR}."
[[ "$(git -C "${REPO_DIR}" rev-parse --abbrev-ref HEAD)" == "main" ]] \
  || die "El repositorio debe estar en main."
[[ -f "${COMPOSE_TEST}" ]] || die "Falta ${COMPOSE_TEST}."
[[ -f "${NGINX_CONF}" ]] || die "Falta ${NGINX_CONF}."
[[ -f "${MIDDLEWARE}" ]] \
  || die "Falta ${MIDDLEWARE}; instalar el middleware con la ventana de Authelia."
docker network inspect coolify >/dev/null 2>&1 || die "No existe la red Docker 'coolify'."

state="$(docker inspect -f '{{.State.Status}}' gamea-authelia 2>/dev/null || true)"
[[ "${state}" == "running" ]] || die "gamea-authelia no está running (${state:-?})."

if [[ "${MODE}" == "apply" ]]; then
  [[ -z "$(git -C "${REPO_DIR}" status --porcelain)" ]] \
    || die "El repositorio tiene cambios locales; commitear antes de la ventana."
fi

if grep -q ':latest' "${COMPOSE_TEST}"; then
  die "El compose de prueba usa :latest; fijar tag y digest."
fi
grep -q 'nginx:1.31.11-alpine@sha256:' "${COMPOSE_TEST}" \
  || die "La imagen de prueba no está fijada por tag y digest."

(cd "${REPO_DIR}" && docker compose -f "${COMPOSE_TEST}" config >/dev/null) \
  || die "docker compose config falló para ${COMPOSE_TEST}."

# Verificación de política: /admin debe caer en two_factor, no en default deny.
politica="$(docker exec gamea-authelia authelia access-control check-policy \
  --config /config/configuration.yml \
  --url "https://${DOMAIN}/admin/" --username cponce 2>&1)" \
  || die "check-policy falló; revisar configuration.yml."
if ! grep -q "policy 'two_factor'" <<<"${politica}"; then
  printf '%s\n' "${politica}" >&2
  die "La ruta /admin no evalúa two_factor; no se publica el test."
fi
ok "política /admin/: two_factor"

http_probe() {
  curl -k -sS -o /dev/null -w '%{http_code} %{redirect_url}' \
    --max-time 10 --noproxy '*' \
    --resolve "${DOMAIN}:443:127.0.0.1" "$1" 2>/dev/null || true
}

body_hash() {
  curl -fsS -k --max-time 10 --noproxy '*' \
    --resolve "${DOMAIN}:443:127.0.0.1" "$1" 2>/dev/null \
    | openssl dgst -sha256 | awk '{print $NF}' || true
}

auth_probe="$(http_probe "https://${DOMAIN}/auth/")"
[[ "${auth_probe}" == 200* || "${auth_probe}" == 302* ]] \
  || die "/auth/ no responde 200/302 (${auth_probe:-sin respuesta})."

portal_hash="$(body_hash "https://${DOMAIN}/")"
[[ -n "${portal_hash}" ]] || die "No se pudo calcular el hash del index del portal."

admin_probe="$(http_probe "https://${DOMAIN}/admin")"

container_exists=0
if docker inspect "${CT}" >/dev/null 2>&1; then
  container_exists=1
fi

case "${MODE}" in
  status)
    printf 'Authelia: running; /auth/ -> %s\n' "${auth_probe}"
    printf '/admin  -> %s\n' "${admin_probe:-sin respuesta}"
    if [[ "${container_exists}" -eq 1 ]]; then
      printf 'backend de prueba: desplegado (%s) con router pki-admin-test.\n' \
        "$(docker inspect -f '{{.State.Status}}' "${CT}")"
      printf 'Abrir https://%s/admin con sesión 2FA y luego ejecutar --remove.\n' "${DOMAIN}"
    else
      printf 'backend de prueba: no desplegado.\n'
      printf 'Para probar: sudo CONFIRM_FORWARDAUTH=YES bash %s --apply\n' "$0"
    fi
    ;;

  apply)
    [[ "${CONFIRM_FORWARDAUTH:-}" == "YES" ]] \
      || die "Clase C: exportar CONFIRM_FORWARDAUTH=YES para aplicar."
    [[ "${container_exists}" -eq 0 ]] \
      || die "Ya existe ${CT}; ejecutar --remove antes de reintentar."

    log "Desplegando backend temporal ${CT} en /admin..."
    APPLIED=0
    cleanup_fail() {
      local st=$?
      if [[ "${st}" -ne 0 && "${APPLIED}" -eq 1 ]]; then
        warn "Fallo tras desplegar; retirando ${CT} para no dejar la ruta publicada..."
        (cd "${REPO_DIR}" && docker compose -f "${COMPOSE_TEST}" down) >/dev/null 2>&1 || true
      fi
      exit "${st}"
    }
    trap cleanup_fail EXIT
    trap 'exit 130' INT TERM

    (cd "${REPO_DIR}" && docker compose -f "${COMPOSE_TEST}" up -d) \
      || die "No se pudo desplegar ${CT}."
    APPLIED=1

    code=""
    for _ in $(seq 1 30); do
      code="$(http_probe "https://${DOMAIN}/admin")"
      if [[ "${code}" == 302* || "${code}" == 401* ]]; then
        break
      fi
      sleep 1
    done
    [[ "${code}" == 302* || "${code}" == 401* ]] \
      || die "/admin no fue interceptado (${code:-sin respuesta}); revisar labels/Traefik."

    ok "A17: /admin sin sesión -> ${code} (interceptado por authelia@file)"
    printf '\nAbrir en el navegador con la sesión 2FA ya iniciada:\n  https://%s/admin\n\n' "${DOMAIN}"
    printf 'La página debe mostrar Remote-User, Remote-Groups,\n'
    printf 'Remote-Name y Remote-Email. Registrar solo usuario/grupos (sin cookies).\n'
    printf 'Después: sudo bash %s --remove\n' "$0"
    trap - EXIT INT TERM
    ;;

  remove)
    if [[ "${container_exists}" -eq 1 && "${CONFIRM_REMOVE:-}" != "YES" ]]; then
      if [[ -t 0 ]]; then
        printf 'Antes de retirar: ¿ya abriste https://%s/admin con sesión 2FA\n' "${DOMAIN}"
        printf 'y viste Remote-User, Remote-Groups, Remote-Name y Remote-Email? [s/N] '
        read -r respuesta
        case "${respuesta}" in
          s|S|si|Si|SI|sí|Sí|SÍ) ;;
          *) die "No se retira: falta la verificación en el navegador. Repite --remove cuando la tengas." ;;
        esac
      else
        die "Falta confirmar la captura de Remote-*; usar CONFIRM_REMOVE=YES solo si ya la tienes."
      fi
    fi

    if [[ "${container_exists}" -eq 1 ]]; then
      log "Retirando ${CT}..."
      (cd "${REPO_DIR}" && docker compose -f "${COMPOSE_TEST}" down) \
        || die "No se pudo retirar ${CT}."
    else
      warn "No existe ${CT}; se valida /admin igualmente."
    fi

    restored=0
    for _ in $(seq 1 20); do
      probe="$(http_probe "https://${DOMAIN}/admin")"
      h=""
      if [[ "${probe}" == 200* ]]; then
        h="$(body_hash "https://${DOMAIN}/admin")"
      fi
      if [[ "${probe}" == 404* || ( -n "${h}" && "${h}" == "${portal_hash}" ) ]]; then
        ok "/admin volvió al portal (${probe})"
        restored=1
        break
      fi
      sleep 1
    done
    [[ "${restored}" -eq 1 ]] \
      || die "/admin no volvió al portal; revisar el router pki-admin-test."

    auth_final="$(http_probe "https://${DOMAIN}/auth/")"
    [[ "${auth_final}" == 200* || "${auth_final}" == 302* ]] \
      || die "/auth/ no responde tras retirar el test (${auth_final:-sin respuesta})."
    ok "A17: backend temporal retirado; /auth/ -> ${auth_final}"
    ;;
esac
