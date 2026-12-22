#!/usr/bin/env bash
# Validación de solo lectura de la app administrativa GAMEA PKI (panel v2).
#
# Clase A: no crea, retira ni reinicia contenedores; no modifica configuración,
# firewall ni DNS. No solicita ni imprime cookies, tokens ni códigos TOTP.
#
# Uso:
#   sudo bash auth/scripts/validar-app-admin.sh
#
# Comprueba:
#   1. Routers/archivos en conflicto con el prefijo /admin
#   2. Respuestas externas sin sesión (todo /admin debe ser 302/401)
#   3. Aislamiento del contenedor (puertos, usuario, rootfs, capacidades)
#   4. readyz interno y auditoría reciente
#   5. Regresión del portal y de la CA
#
# La captura de Remote-* con sesión 2FA es aparte, en el navegador:
#   https://ssl.ca.elalto.gob.bo/admin/  y  /admin/api/me
# No pegar cookies ni TOTP en logs, chat ni documentos.

set -uo pipefail

DOMAIN="${DOMAIN:-ssl.ca.elalto.gob.bo}"
APP_CONTAINER="${APP_CONTAINER:-gamea-pki-admin}"
ECHO_CONTAINER="gamea-pki-authz-echo"
DYNAMIC_DIR="/data/coolify/proxy/dynamic"
PASS=0
WARN=0
FAIL=0

section() { printf '\n== %s ==\n' "$*"; }
ok()   { PASS=$((PASS + 1)); printf '[ OK ]   %s\n' "$*"; }
warn() { WARN=$((WARN + 1)); printf '[WARN]   %s\n' "$*"; }
fail() { FAIL=$((FAIL + 1)); printf '[FAIL]   %s\n' "$*"; }

[[ "${EUID}" -eq 0 ]] || { printf '[FAIL] Ejecutar como root (sudo).\n' >&2; exit 1; }
command -v docker >/dev/null 2>&1 || { printf '[FAIL] Docker no disponible.\n' >&2; exit 1; }
command -v curl >/dev/null 2>&1 || { printf '[FAIL] curl no disponible.\n' >&2; exit 1; }

probe() {
  curl -k -sS -o /dev/null -w '%{http_code}' --max-time 10 --noproxy '*' \
    --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}$1" 2>/dev/null || echo '000'
}

# ---------------------------------------------------------------------------
section "1. Conflictos de router con prefijo /admin"

# Regla PathPrefix(/admin) o PathPrefix(`/admin`) SIN barra final: captura
# también /administrator y /adminX. No debe existir otro router así.
ADMIN_PREFIX_RE='PathPrefix\(.?/admin.?\)'
conflicts=0

if docker ps -a --format '{{.Names}}' | grep -qx "${ECHO_CONTAINER}"; then
  conflicts=$((conflicts + 1))
  echo_state="$(docker inspect -f '{{.State.Status}}' "${ECHO_CONTAINER}" 2>/dev/null || echo '?')"
  warn "Backend temporal A17 presente: ${ECHO_CONTAINER} (${echo_state})."
  warn "Retirar: sudo docker compose -f auth/test/forwardauth/docker-compose.yml down"
fi

for c in $(docker ps --format '{{.Names}}'); do
  [[ "${c}" == "${APP_CONTAINER}" || "${c}" == "${ECHO_CONTAINER}" ]] && continue
  rules="$(docker inspect -f '{{range $k, $v := .Config.Labels}}{{printf "%s=%s\n" $k $v}}{{end}}' "${c}" 2>/dev/null \
    | grep -E "^traefik\\.http\\.routers\\..*\\.rule=.*${ADMIN_PREFIX_RE}" || true)"
  if [[ -n "${rules}" ]]; then
    conflicts=$((conflicts + 1))
    warn "El contenedor ${c} declara un router con prefijo /admin: ${rules}"
  fi
done

if [[ -d "${DYNAMIC_DIR}" ]]; then
  dyn="$(grep -RlE "${ADMIN_PREFIX_RE}" "${DYNAMIC_DIR}" 2>/dev/null || true)"
  if [[ -n "${dyn}" ]]; then
    conflicts=$((conflicts + 1))
    warn "Archivo dinámico con PathPrefix(/admin): $(printf '%s' "${dyn}" | tr '\n' ' ')"
  fi
fi

if [[ "${conflicts}" -eq 0 ]]; then
  ok "Sin routers ni archivos dinámicos en conflicto con PathPrefix(/admin)"
fi

# ---------------------------------------------------------------------------
section "2. Respuestas externas sin sesión (esperado 302/401 en /admin)"

for p in /admin /admin/ /admin/healthz /admin/readyz /admin/api/me /admin/api/ca/health /admin/api/audit /admin/api/system/health /admin/api/inventory /admin/root-ca.crt; do
  code="$(probe "$p")"
  case "${code}" in
    302|401) ok "${p} -> ${code} (interceptado por Authelia)" ;;
    *)       fail "${p} -> ${code} (esperado 302/401)" ;;
  esac
done

for p in /administrator /adminX; do
  code="$(probe "$p")"
  case "${code}" in
    200|404) ok "${p} -> ${code} (no interceptado por /admin)" ;;
    *)       fail "${p} -> ${code} (esperado 200/404; 302/401/403 indica router con PathPrefix(/admin))" ;;
  esac
done

# ---------------------------------------------------------------------------
section "3. Contenedor ${APP_CONTAINER}"

if ! docker ps --filter "name=^/${APP_CONTAINER}$" --format '{{.Names}}' | grep -qx "${APP_CONTAINER}"; then
  fail "El contenedor ${APP_CONTAINER} no está en ejecución"
else
  ok "Contenedor en ejecución"

  state="$(docker inspect -f '{{.State.Status}}/{{if .State.Health}}{{.State.Health.Status}}{{else}}sin-healthcheck{{end}}' "${APP_CONTAINER}")"
  if [[ "${state}" == "running/healthy" ]]; then
    ok "estado/salud: ${state}"
  else
    fail "estado/salud: ${state} (esperado running/healthy)"
  fi

  cfg_user="$(docker inspect -f '{{.Config.User}}' "${APP_CONTAINER}")"
  ident="$(docker exec "${APP_CONTAINER}" id 2>&1 | head -n1 || true)"
  if [[ "${ident}" == *"uid=10001"* && "${ident}" != *"uid=0("* ]]; then
    ok "usuario no root: Config.User=${cfg_user}; id: ${ident}"
  else
    fail "usuario inesperado: Config.User=${cfg_user}; id: ${ident:-sin salida}"
  fi

  published="$(docker inspect -f '{{range $p, $conf := .NetworkSettings.Ports}}{{if $conf}}{{range $conf}}{{printf "%s->%s:%s " $p .HostIp .HostPort}}{{end}}{{end}}{{end}}' "${APP_CONTAINER}")"
  bindings="$(docker inspect -f '{{range $p, $conf := .HostConfig.PortBindings}}{{printf "%s=%v " $p $conf}}{{end}}' "${APP_CONTAINER}")"
  exposed="$(docker inspect -f '{{json .Config.ExposedPorts}}' "${APP_CONTAINER}")"
  if [[ -z "${published// /}" && -z "${bindings// /}" ]]; then
    ok "sin puertos publicados (exposed internos: ${exposed})"
  else
    fail "puertos publicados detectados: ${published} ${bindings}"
  fi

  readonly="$(docker inspect -f '{{.HostConfig.ReadonlyRootfs}}' "${APP_CONTAINER}")"
  capdrop="$(docker inspect -f '{{json .HostConfig.CapDrop}}' "${APP_CONTAINER}")"
  secopt="$(docker inspect -f '{{json .HostConfig.SecurityOpt}}' "${APP_CONTAINER}")"
  if [[ "${readonly}" == "true" && "${capdrop}" == *'"ALL"'* && "${secopt}" == *"no-new-privileges"* ]]; then
    ok "aislamiento: read_only=${readonly} cap_drop=${capdrop} security_opt=${secopt}"
  else
    fail "aislamiento: read_only=${readonly} cap_drop=${capdrop} security_opt=${secopt}"
  fi

  nets="$(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' "${APP_CONTAINER}" | tr -s ' ' | sed 's/ *$//')"
  app_net="${GAMEA_APP_NETWORK:-j68uqracufs0utok9sompah0}"
  if [[ " ${nets} " == *" coolify "* && " ${nets} " == *" ${app_net} "* ]]; then
    ok "redes: ${nets} (coolify + red de la app PKI)"
  else
    fail "redes: ${nets:-?} (esperadas coolify y ${app_net})"
  fi

  rule="$(docker inspect -f '{{index .Config.Labels "traefik.http.routers.pki-admin.rule"}}' "${APP_CONTAINER}")"
  prio="$(docker inspect -f '{{index .Config.Labels "traefik.http.routers.pki-admin.priority"}}' "${APP_CONTAINER}")"
  mw="$(docker inspect -f '{{index .Config.Labels "traefik.http.routers.pki-admin.middlewares"}}' "${APP_CONTAINER}")"
  if [[ "${prio}" == "300" && "${mw}" == *"authelia@file"* && "${rule}" == *"PathPrefix(\`/admin/\`)"* ]]; then
    ok "router pki-admin: priority=${prio} middleware=${mw} rule=${rule}"
  else
    fail "router pki-admin inesperado: priority=${prio} middleware=${mw} rule=${rule}"
  fi
fi

# ---------------------------------------------------------------------------
section "4. readyz interno y auditoría reciente"

if docker ps --format '{{.Names}}' | grep -qx "${APP_CONTAINER}"; then
  ready="$(docker exec "${APP_CONTAINER}" python -c '
import sys, urllib.request, urllib.error
try:
    with urllib.request.urlopen("http://127.0.0.1:8080/admin/readyz", timeout=10) as r:
        print(r.status, r.read().decode("utf-8").strip())
except urllib.error.HTTPError as e:
    print(e.code, e.read().decode("utf-8").strip())
' 2>&1 | tail -n1 || true)"
  if [[ "${ready}" == 200* ]]; then
    ok "readyz interno: ${ready}"
  else
    warn "readyz interno: ${ready:-sin salida} (revisar alcanzabilidad de la CA)"
  fi

  audit="$(docker exec "${APP_CONTAINER}" tail -n 5 /data/audit.log 2>&1 || true)"
  if [[ -n "${audit}" && "${audit}" != *"No such file"* ]]; then
    ok "audit.log (últimas 5 entradas):"
    printf '%s\n' "${audit}" | sed 's/^/         /'

    # Evidencia A17: última entrada con identidad. Con la app actual name/email
    # se registran; en entradas antiguas pueden faltar y se reporta como WARN.
    remote_check="$(docker exec "${APP_CONTAINER}" python -c '
import json
rows = []
try:
    with open("/data/audit.log", encoding="utf-8") as fh:
        for line in fh:
            try:
                e = json.loads(line)
            except Exception:
                continue
            if isinstance(e, dict) and e.get("action") in ("PANEL_VIEW", "ME_READ"):
                rows.append(e)
except OSError:
    pass
if not rows:
    print("sin_entradas")
else:
    e = rows[-1]
    flags = []
    for k in ("name", "email"):
        v = e.get(k)
        flags.append(f"{k}=" + ("ok" if isinstance(v, str) and v and v != "-" else "vacio"))
    g = e.get("groups")
    flags.append("groups=" + ("ok" if isinstance(g, list) and g else "vacio"))
    act = str(e.get("action", "-"))
    usr = str(e.get("user", "-"))
    print(act + " user=" + usr + " " + " ".join(flags))
' 2>&1 | tail -n1 || true)"
    case "${remote_check}" in
      *"name=ok"*"email=ok"*) ok "Remote-* en auditoría: ${remote_check}" ;;
      sin_entradas)           warn "sin PANEL_VIEW/ME_READ autenticados todavía; abrir /admin/ y /admin/api/me con 2FA" ;;
      *)                      warn "Remote-Name/Remote-Email aún no evidenciados: ${remote_check:-sin salida}" ;;
    esac
  else
    warn "audit.log sin entradas legibles todavía (normal si no hubo acceso autenticado)"
  fi
fi

# ---------------------------------------------------------------------------
section "5. Regresión portal y CA"

for p in / /roots.pem /health /pki-test; do
  code="$(probe "$p")"
  if [[ "${code}" == "200" ]]; then
    ok "${p} -> ${code}"
  else
    fail "${p} -> ${code} (esperado 200)"
  fi
done

auth_code="$(probe /auth/)"
case "${auth_code}" in
  200|302) ok "/auth/ -> ${auth_code}" ;;
  *)       fail "/auth/ -> ${auth_code} (esperado 200/302)" ;;
esac

ca_health="$(curl -k -sS --max-time 10 --noproxy '*' "https://${DOMAIN}:9000/health" 2>/dev/null || true)"
if [[ "${ca_health}" == *'"status":"ok"'* || "${ca_health}" == *'"status": "ok"'* ]]; then
  ok "CA :9000/health -> ${ca_health}"
else
  fail "CA :9000/health -> ${ca_health:-sin respuesta}"
fi

ca_version="$(curl -k -sS --max-time 10 --noproxy '*' "https://${DOMAIN}:9000/1.0/version" 2>/dev/null || true)"
if [[ -n "${ca_version}" ]]; then
  ok "CA :9000/1.0/version -> ${ca_version}"
else
  warn "CA :9000/1.0/version sin respuesta"
fi

# ---------------------------------------------------------------------------
section "Resumen"

printf 'OK=%d WARN=%d FAIL=%d\n' "${PASS}" "${WARN}" "${FAIL}"
if [[ "${FAIL}" -gt 0 ]]; then
  echo "Hay fallos; resolverlos antes de cerrar la validación (docs/16 §14.2)."
  exit 1
fi
echo "Validación de solo lectura completada."
case "${remote_check:-}" in
  *"name=ok"*"email=ok"*"groups=ok"*)
    echo "A17 completo: Remote-User/Groups/Name/Email evidenciados en auditoría."
    ;;
  *)
    echo "Pendiente en navegador (sesión 2FA): abrir /admin/ y /admin/api/me,"
    echo "anotar Remote-User/Remote-Groups/Remote-Name/Remote-Email. Sin cookies ni TOTP."
    ;;
esac
