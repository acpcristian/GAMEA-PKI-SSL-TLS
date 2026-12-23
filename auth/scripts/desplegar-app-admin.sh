#!/usr/bin/env bash
# App administrativa GAMEA PKI — panel de solo lectura enriquecida (v2).
#
# Clase C: publicar /admin exige ventana y autorización expresa.
# No contiene secretos de step-ca: no hay token ni clave de provisioner.
# La contraseña de PostgreSQL se guarda en /etc/gamea-pki/admin-db.pass
# (0640 root:10001)
# y se monta como Docker secret; el rol pki_admin_ro solo tiene SELECT.
#
# Uso:
#   sudo bash auth/scripts/desplegar-app-admin.sh               # preflight (solo lectura)
#   sudo CONFIRM_DEPLOY=YES bash auth/scripts/desplegar-app-admin.sh --apply
#   sudo bash auth/scripts/desplegar-app-admin.sh --status
#   sudo bash auth/scripts/desplegar-app-admin.sh --remove
#
# Requisitos:
# - Middleware Authelia en /data/coolify/proxy/dynamic/authelia.yml con
#   authResponseHeaders Remote-User/Groups/Name/Email
# - Contenedor de la CA en ejecución (para copiar su raíz pública)
# - Red externa `coolify`, `coolify-proxy` y `gamea-authelia` activos

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AUTH_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_DIR="${AUTH_DIR}/app-admin"
COMPOSE_FILE="${APP_DIR}/docker-compose.yml"
APP_CONTAINER="gamea-pki-admin"
MIDDLEWARE_FILE="/data/coolify/proxy/dynamic/authelia.yml"
ROOT_CERT_DIR="/etc/gamea-pki"
ROOT_CERT_FILE="${ROOT_CERT_DIR}/root_ca.crt"
DB_SECRET_FILE="${ROOT_CERT_DIR}/admin-db.pass"
APP_NETWORK="${GAMEA_APP_NETWORK:-j68uqracufs0utok9sompah0}"
export GAMEA_APP_NETWORK="${APP_NETWORK}"
BACKUP_ROOT="/var/backups/gamea-pki"
BACKUP_DIR="${BACKUP_ROOT}/app-admin-$(date -u +%Y%m%dT%H%M%SZ)"
CA_CONTAINER=""

section() { printf '\n== %s ==\n' "$*"; }
ok()   { printf '[ OK ]   %s\n' "$*"; }
warn() { printf '[WARN]   %s\n' "$*"; }
fail() { printf '[FAIL]   %s\n' "$*"; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

check_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    fail "Ejecutar como root"
  fi
}

find_ca_container() {
  CA_CONTAINER="$(docker ps --filter 'name=gamea-step-ca' --filter 'status=running' \
    --format '{{.Names}}' 2>/dev/null | head -n1 || true)"
}

check_running() {
  local name="$1"
  if docker ps --filter "name=^/${name}$" --format '{{.Names}}' 2>/dev/null | grep -qx "${name}"; then
    ok "${name} en ejecución"
    return 0
  fi
  return 1
}

# Un router con PathPrefix(/admin) sin barra final captura también
# /administrator y /adminX; authelia@file los deniega con 403 (default deny).
# El único origen conocido es el backend temporal A17 (gamea-pki-authz-echo).
check_admin_router_conflicts() {
  local conflicts=0 c rules dyn echo_state
  local re='PathPrefix\(.?/admin.?\)'
  if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx 'gamea-pki-authz-echo'; then
    echo_state="$(docker inspect -f '{{.State.Status}}' gamea-pki-authz-echo 2>/dev/null || echo '?')"
    warn "Backend temporal A17 presente: gamea-pki-authz-echo (${echo_state})"
    warn "Retirar: sudo docker compose -f ${AUTH_DIR}/test/forwardauth/docker-compose.yml down"
    conflicts=$((conflicts + 1))
  fi
  for c in $(docker ps --format '{{.Names}}' 2>/dev/null); do
    [[ "${c}" == "${APP_CONTAINER}" || "${c}" == "gamea-pki-authz-echo" ]] && continue
    rules="$(docker inspect -f '{{range $k, $v := .Config.Labels}}{{printf "%s=%s\n" $k $v}}{{end}}' "${c}" 2>/dev/null \
      | grep -E "^traefik\\.http\\.routers\\..*\\.rule=.*${re}" || true)"
    if [[ -n "${rules}" ]]; then
      warn "Router en conflicto en ${c}: ${rules}"
      conflicts=$((conflicts + 1))
    fi
  done
  if [[ -d /data/coolify/proxy/dynamic ]]; then
    dyn="$(grep -RlE "${re}" /data/coolify/proxy/dynamic 2>/dev/null || true)"
    if [[ -n "${dyn}" ]]; then
      warn "Archivo dinámico con PathPrefix(/admin): $(printf '%s' "${dyn}" | tr '\n' ' ')"
      conflicts=$((conflicts + 1))
    fi
  fi
  [[ "${conflicts}" -eq 0 ]]
}

check_middleware() {
  if [[ ! -f "${MIDDLEWARE_FILE}" ]]; then
    fail "No existe ${MIDDLEWARE_FILE} (middleware authelia@file)"
  fi
  if ! grep -q 'forwardAuth' "${MIDDLEWARE_FILE}"; then
    fail "${MIDDLEWARE_FILE} no define forwardAuth"
  fi
  local header
  for header in Remote-User Remote-Groups Remote-Name Remote-Email; do
    if ! grep -q "${header}" "${MIDDLEWARE_FILE}"; then
      fail "${MIDDLEWARE_FILE} no declara authResponseHeaders ${header}"
    fi
  done
  ok "Middleware Authelia con Remote-User/Groups/Name/Email"
}

check_prereqs() {
  section "Preflight (solo lectura)"
  have docker || fail "Docker no disponible"
  docker compose version >/dev/null 2>&1 || fail "docker compose no disponible"
  ok "Docker y docker compose disponibles"

  [[ -f "${COMPOSE_FILE}" ]] || fail "No existe ${COMPOSE_FILE}"
  [[ -f "${APP_DIR}/Dockerfile" ]] || fail "No existe ${APP_DIR}/Dockerfile"
  [[ -f "${APP_DIR}/app.py" ]] || fail "No existe ${APP_DIR}/app.py"
  [[ -f "${APP_DIR}/templates/dashboard.html" ]] || fail "No existe ${APP_DIR}/templates/dashboard.html"
  ok "Archivos de la app v2 presentes"

  if [[ -s "${DB_SECRET_FILE}" && "$(stat -c '%a' "${DB_SECRET_FILE}")" == "640" && "$(stat -c '%g' "${DB_SECRET_FILE}")" == "10001" ]]; then
    ok "Secreto de PostgreSQL presente (${DB_SECRET_FILE}, 0640 root:10001)"
  else
    fail "Falta ${DB_SECRET_FILE} o no tiene modo 0640 y GID 10001 (legible por appuser; crear rol pki_admin_ro antes de desplegar)"
  fi

  if docker network inspect "${APP_NETWORK}" >/dev/null 2>&1; then
    ok "Red de la app PKI presente: ${APP_NETWORK}"
  else
    fail "No existe la red ${APP_NETWORK} (necesaria para consultar gamea-step-db)"
  fi

  check_middleware

  find_ca_container
  if [[ -z "${CA_CONTAINER}" ]]; then
    fail "Contenedor de la CA no está en ejecución (gamea-step-ca)"
  fi
  ok "Contenedor de la CA: ${CA_CONTAINER}"
  if docker exec "${CA_CONTAINER}" test -s /home/step/certs/root_ca.crt; then
    ok "Raíz pública disponible dentro de la CA"
  else
    fail "No se encontró /home/step/certs/root_ca.crt en ${CA_CONTAINER}"
  fi

  if [[ -s "${ROOT_CERT_FILE}" ]] && head -n1 "${ROOT_CERT_FILE}" | grep -q 'BEGIN CERTIFICATE'; then
    ok "Raíz de la CA instalada en ${ROOT_CERT_FILE}"
  else
    warn "Raíz de la CA ausente en ${ROOT_CERT_FILE}; --apply la prepara desde la CA"
  fi

  check_running 'coolify-proxy' || warn "coolify-proxy no está en ejecución"
  check_running 'gamea-authelia' || warn "gamea-authelia no está en ejecución"

  docker compose -f "${COMPOSE_FILE}" config -q || fail "Compose inválido"
  ok "Compose válido"

  if check_admin_router_conflicts; then
    ok "Sin routers en conflicto con PathPrefix(/admin)"
  else
    warn "Hay routers en conflicto con PathPrefix(/admin); --apply se rechazará hasta retirarlos"
  fi
}

prepare_root_cert() {
  section "Preparando raíz pública de la CA"
  install -d -m 755 "${ROOT_CERT_DIR}"
  local tmp
  tmp="$(mktemp)"
  if ! docker cp "${CA_CONTAINER}:/home/step/certs/root_ca.crt" "${tmp}" >/dev/null 2>&1; then
    rm -f "${tmp}"
    fail "No se pudo copiar root_ca.crt desde ${CA_CONTAINER}"
  fi
  if ! head -n1 "${tmp}" | grep -q 'BEGIN CERTIFICATE'; then
    rm -f "${tmp}"
    fail "El archivo copiado no es un certificado PEM"
  fi
  install -m 644 "${tmp}" "${ROOT_CERT_FILE}"
  rm -f "${tmp}"
  if have openssl; then
    openssl x509 -in "${ROOT_CERT_FILE}" -noout -subject -enddate \
      | sed 's/^/         /'
  fi
  ok "Raíz pública instalada en ${ROOT_CERT_FILE} (0644)"
}

backup_state() {
  section "Registro previo (sin secretos)"
  install -d -m 700 "${BACKUP_DIR}"
  {
    echo "fecha_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    if [[ -d /root/gamea-pki/.git ]]; then
      echo "git_head=$(git -C /root/gamea-pki rev-parse HEAD 2>/dev/null || echo desconocido)"
    fi
    echo "ca_container=${CA_CONTAINER}"
    docker inspect -f 'contenedor_previo={{.Name}} imagen={{.Image}} estado={{.State.Status}}' \
      "${APP_CONTAINER}" 2>/dev/null || echo "contenedor_previo=ausente"
    echo "app_network=${APP_NETWORK}"
  } > "${BACKUP_DIR}/pre-state.txt"
  chmod 600 "${BACKUP_DIR}/pre-state.txt"
  cp -a "${COMPOSE_FILE}" "${BACKUP_DIR}/docker-compose.yml.pre" 2>/dev/null || true
  if docker ps -a --filter "name=^/${APP_CONTAINER}$" --format '{{.Names}}' | grep -qx "${APP_CONTAINER}"; then
    docker cp "${APP_CONTAINER}:/data/audit.log" "${BACKUP_DIR}/audit.log.pre" >/dev/null 2>&1 || true
    # Archivos rotados (.1 el más reciente); termina en el primero que no existe.
    local i=1
    while docker cp "${APP_CONTAINER}:/data/audit.log.${i}" "${BACKUP_DIR}/audit.log.${i}.pre" >/dev/null 2>&1; do
      i=$((i + 1))
    done
  fi
  chmod -R go-rwx "${BACKUP_DIR}" 2>/dev/null || true
  ok "Estado previo en ${BACKUP_DIR} (sin secretos)"
}

wait_healthy() {
  local i status
  for i in $(seq 1 30); do
    status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' \
      "${APP_CONTAINER}" 2>/dev/null || echo missing)"
    case "${status}" in
      healthy) ok "Contenedor healthy"; return 0 ;;
      unhealthy|exited|dead) break ;;
    esac
    sleep 2
  done
  warn "Estado del contenedor: ${status}"
  docker logs --tail 25 "${APP_CONTAINER}" 2>&1 | sed 's/^/         /' || true
  return 1
}

check_internal_ready() {
  local out
  if out="$(docker exec "${APP_CONTAINER}" python -c '
import sys, urllib.request, urllib.error
try:
    with urllib.request.urlopen("http://127.0.0.1:8080/admin/readyz", timeout=10) as r:
        print(r.status, r.read().decode("utf-8"))
except urllib.error.HTTPError as e:
    print(e.code, e.read().decode("utf-8"))
' 2>&1)"; then
    if [[ "${out}" == 200* ]]; then
      ok "readyz interno: ${out}"
    else
      warn "readyz interno degradado: ${out}"
      warn "Revisar extra_hosts (IP del servidor) y alcanzabilidad de la CA; el panel sigue disponible en modo degradado"
    fi
  else
    warn "No se pudo ejecutar readyz dentro del contenedor: ${out}"
  fi
}

external_code() {
  local path="${1:-/admin/}"
  curl -k -sS -o /dev/null -w '%{http_code}' --max-time 10 \
    "https://ssl.ca.elalto.gob.bo${path}" 2>/dev/null || true
}

abort_deploy() {
  warn "Retirando el despliegue para no dejar un estado parcial"
  docker compose -f "${COMPOSE_FILE}" down >/dev/null 2>&1 || true
  fail "$1"
}

apply() {
  section "Aplicando despliegue (clase C)"
  check_admin_router_conflicts \
    || fail "Router en conflicto con PathPrefix(/admin); retirar el backend temporal A17 antes de desplegar"
  prepare_root_cert
  backup_state

  if docker image inspect 'gamea-pki-admin:local' >/dev/null 2>&1; then
    ROLLBACK_TAG="gamea-pki-admin:rollback-$(date -u +%Y%m%dT%H%M%SZ)"
    docker tag 'gamea-pki-admin:local' "${ROLLBACK_TAG}"
    echo "${ROLLBACK_TAG}" > "${BACKUP_DIR}/rollback-image-tag.txt"
    chmod 600 "${BACKUP_DIR}/rollback-image-tag.txt"
    ok "Imagen previa etiquetada para rollback: ${ROLLBACK_TAG}"
  fi

  docker compose -f "${COMPOSE_FILE}" config -q || fail "Compose inválido"
  ok "Compose validado"

  section "Construyendo imagen"
  docker compose -f "${COMPOSE_FILE}" build || fail "Build falló"
  ok "Imagen construida"

  section "Desplegando contenedor"
  docker compose -f "${COMPOSE_FILE}" up -d || fail "Up falló"
  wait_healthy || fail "El contenedor no quedó healthy"

  check_internal_ready

  section "Validación externa (sin sesión)"
  local code
  code="$(external_code)"
  case "${code}" in
    302|401)
      ok "/admin/ sin sesión responde ${code} (interceptado por Authelia)"
      ;;
    200)
      abort_deploy "/admin/ respondió 200 sin sesión: middleware no aplicado; despliegue retirado"
      ;;
    *)
      abort_deploy "/admin/ respondió ${code} (se esperaba 302/401): router/middleware no operativo; despliegue retirado"
      ;;
  esac

  local prefix_code
  prefix_code="$(external_code '/adminX')"
  case "${prefix_code}" in
    200|404)
      ok "/adminX sin sesión responde ${prefix_code} (portal; sin conflicto de prefijo /admin)"
      ;;
    *)
      abort_deploy "/adminX respondió ${prefix_code}: router en conflicto con PathPrefix(/admin); despliegue retirado"
      ;;
  esac

  section "Resultado"
  docker ps --filter "name=^/${APP_CONTAINER}$" \
    --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
  echo ""
  ok "Despliegue completado"
  echo "Siguiente paso: abrir https://ssl.ca.elalto.gob.bo/admin/ con sesión 2FA y"
  echo "capturar Remote-User/Remote-Groups/Remote-Name/Remote-Email (A17, docs/17 §2.3.2)."
}

show_status() {
  section "Estado de la app administrativa"
  if docker ps -a --filter "name=^/${APP_CONTAINER}$" --format '{{.Names}}' | grep -qx "${APP_CONTAINER}"; then
    docker inspect -f 'estado={{.State.Status}} salud={{if .State.Health}}{{.State.Health.Status}}{{else}}n/a{{end}} imagen={{.Image}}' "${APP_CONTAINER}"
    docker inspect -f 'redes={{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}' "${APP_CONTAINER}"
    docker inspect -f 'puertos_publicados={{json .NetworkSettings.Ports}}' "${APP_CONTAINER}"
    local code
    code="$(external_code)"
    echo "https://ssl.ca.elalto.gob.bo/admin/ sin sesión -> ${code} (esperado 302/401 si está desplegada)"
  else
    echo "Contenedor ${APP_CONTAINER} ausente"
  fi
}

remove_app() {
  section "Retirando app administrativa"
  if [[ -f "${COMPOSE_FILE}" ]]; then
    docker compose -f "${COMPOSE_FILE}" down || fail "Down falló"
    ok "Contenedor retirado (volumen pki-admin-data conservado)"
  else
    warn "No existe ${COMPOSE_FILE}; nada que retirar"
  fi
  local code
  code="$(external_code)"
  echo "/admin/ tras retirar -> ${code} (esperado 200/404 del portal)"
}

ACTION="${1:---preflight}"

case "${ACTION}" in
  --preflight|--apply|--status|--remove) ;;
  -h|--help)
    sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0
    ;;
  *) fail "Acción desconocida: ${ACTION} (use --preflight, --apply, --status o --remove)" ;;
esac

check_root

# --status y --remove no exigen el preflight completo: la reversión debe poder
# ejecutarse aunque falten la CA, la red, el secreto o el middleware.
case "${ACTION}" in
  --preflight|--apply) check_prereqs ;;
  *) have docker || fail "Docker no disponible" ;;
esac

case "${ACTION}" in
  --preflight)
    echo ""
    echo "Preflight OK. Plan (--apply):"
    echo "  1. Copiar la raíz pública de la CA a ${ROOT_CERT_FILE} (0644)"
    echo "  2. docker compose -f ${COMPOSE_FILE} build"
    echo "  3. docker compose -f ${COMPOSE_FILE} up -d"
    echo "  4. Verificar /admin/healthz y /admin/readyz dentro del contenedor"
    echo "  5. Verificar /admin/ sin sesión -> 302/401 (si no, se retira automáticamente)"
    echo "Reversión: sudo bash ${BASH_SOURCE[0]} --remove"
    ;;
  --status)
    show_status
    ;;
  --remove)
    remove_app
    ;;
  --apply)
    if [[ "${CONFIRM_DEPLOY:-}" != "YES" ]]; then
      fail "Requiere CONFIRM_DEPLOY=YES (clase C)"
    fi
    apply
    ;;
esac
