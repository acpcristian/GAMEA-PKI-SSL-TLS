#!/usr/bin/env bash
set -euo pipefail

# Pruebas aisladas de linux/renovar-certificado.sh con comandos simulados.
# No toca systemd, nginx/apache ni la CA real. Requiere bash y openssl.
# Uso: bash linux/test/test-renovar.sh

export MSYS2_ARG_CONV_EXCL='/CN'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RENEW="${SCRIPT_DIR}/../renovar-certificado.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

mkdir -p "${WORK}/bin" "${WORK}/fixtures" "${WORK}/cases"
FQDN="app.test.elalto.gob.bo"

quiet() { "$@" >/dev/null 2>&1; }

# --- PKI de prueba (raiz -> intermedia -> hoja) --------------------------------
quiet openssl genrsa -out "${WORK}/fixtures/root.key" 2048
quiet openssl req -x509 -new -key "${WORK}/fixtures/root.key" -sha256 -days 30 \
  -out "${WORK}/fixtures/root.crt" -subj "/CN=GAMEA Test Root" \
  -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,keyCertSign,cRLSign"

quiet openssl genrsa -out "${WORK}/fixtures/inter.key" 2048
quiet openssl req -new -key "${WORK}/fixtures/inter.key" \
  -out "${WORK}/fixtures/inter.csr" -subj "/CN=GAMEA Test Intermediate"
printf 'basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\n' \
  > "${WORK}/fixtures/inter.ext"
quiet openssl x509 -req -in "${WORK}/fixtures/inter.csr" \
  -CA "${WORK}/fixtures/root.crt" -CAkey "${WORK}/fixtures/root.key" -CAcreateserial \
  -out "${WORK}/fixtures/inter.crt" -days 30 -sha256 -extfile "${WORK}/fixtures/inter.ext"

quiet openssl genrsa -out "${WORK}/fixtures/app.key" 2048
quiet openssl req -new -key "${WORK}/fixtures/app.key" \
  -out "${WORK}/fixtures/app.csr" -subj "/CN=${FQDN}"

make_leaf() {
  local name="$1" san="$2" serial="$3"
  printf 'basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:%s\n' "${san}" \
    > "${WORK}/fixtures/leaf.ext"
  quiet openssl x509 -req -in "${WORK}/fixtures/app.csr" \
    -CA "${WORK}/fixtures/inter.crt" -CAkey "${WORK}/fixtures/inter.key" \
    -set_serial "${serial}" -out "${WORK}/fixtures/${name}.leaf.crt" \
    -days 10 -sha256 -extfile "${WORK}/fixtures/leaf.ext"
  cat "${WORK}/fixtures/${name}.leaf.crt" "${WORK}/fixtures/inter.crt" \
    > "${WORK}/fixtures/${name}.crt"
}

make_leaf old "${FQDN}" 1001
make_leaf new "${FQDN}" 1002
make_leaf bad "other.elalto.gob.bo" 1003

# --- Mocks de comandos ---------------------------------------------------------
cat > "${WORK}/bin/step" <<'MOCK'
#!/usr/bin/env bash
echo "step $*" >> "${MOCK_LOG}"
mode="${MOCK_STEP_MODE:-renew}"
crt=""
skip_next=0
for a in "$@"; do
  if [[ "${skip_next}" == "1" ]]; then skip_next=0; continue; fi
  case "${a}" in
    --expires-in|--ca-url|--root) skip_next=1 ;;
    --*) ;;
    *)
      if [[ "${a}" == "ca" || "${a}" == "renew" || "${a}" == "${MOCK_ROOT}" ]]; then
        continue
      fi
      if [[ -z "${crt}" && "${a}" == *.crt ]]; then
        crt="${a}"
      fi
      ;;
  esac
done
[[ -n "${crt}" ]] || { echo "mock step: sin argumento de certificado" >&2; exit 2; }
# Como el CLI real: sin --force pregunta antes de sobrescribir y falla sin terminal.
if [[ "${mode}" != "notdue" && " $* " != *" --force "* ]]; then
  echo "mock step: se requiere confirmacion para sobrescribir ${crt}" >&2
  exit 1
fi
case "${mode}" in
  renew)
    cp "${MOCK_NEW_CERT}" "${crt}"
    chmod 600 "${crt}"
    ;;
  notdue) : ;;
  badhost)
    cp "${MOCK_BAD_CERT}" "${crt}"
    chmod 600 "${crt}"
    ;;
  fail_partial)
    printf 'garbage\n' > "${crt}"
    exit 1
    ;;
  *)
    echo "mock step: modo desconocido ${mode}" >&2
    exit 2
    ;;
esac
MOCK

cat > "${WORK}/bin/systemctl" <<'MOCK'
#!/usr/bin/env bash
echo "systemctl $*" >> "${MOCK_LOG}"
if [[ "${1:-}" == "is-active" ]]; then
  exit "${MOCK_ACTIVE_RC:-0}"
fi
if [[ "${1:-}" == "reload" ]]; then
  exit "${MOCK_RELOAD_RC:-0}"
fi
exit 0
MOCK

cat > "${WORK}/bin/nginx" <<'MOCK'
#!/usr/bin/env bash
echo "nginx $*" >> "${MOCK_LOG}"
exit "${MOCK_NGINX_RC:-0}"
MOCK

cat > "${WORK}/bin/apache2ctl" <<'MOCK'
#!/usr/bin/env bash
echo "apache2ctl $*" >> "${MOCK_LOG}"
exit "${MOCK_APACHE_RC:-0}"
MOCK

chmod +x "${WORK}/bin/"*

PASS=0
FAIL=0
CURRENT_DIR=""
CURRENT_RC=0
CURRENT_LOG=""

ok() {
  PASS=$((PASS + 1))
  echo "  PASS: $1"
}

bad() {
  FAIL=$((FAIL + 1))
  echo "  FAIL: $1"
}

assert_eq() {
  local expected="$1" actual="$2" msg="$3"
  if [[ "${expected}" == "${actual}" ]]; then ok "${msg}"; else bad "${msg} (esperado=${expected} actual=${actual})"; fi
}

assert_mode() {
  local expected="$1" file="$2" msg="$3"
  if [[ "${OSTYPE:-}" == msys* || "${OSTYPE:-}" == cygwin* ]]; then
    if [[ -f "${file}" ]]; then ok "${msg} (modo no verificable en Windows)"; else bad "${msg}"; fi
    return
  fi
  assert_eq "${expected}" "$(stat -c '%a' "${file}")" "${msg}"
}

assert_rc_zero() { assert_eq "0" "${CURRENT_RC}" "$1"; }
assert_rc_nonzero() {
  if [[ "${CURRENT_RC}" -ne 0 ]]; then ok "$1"; else bad "$1 (rc=0)"; fi
}
assert_cert_is() {
  local fixture="$1" msg="$2"
  if cmp -s "${CURRENT_DIR}/${FQDN}.crt" "${WORK}/fixtures/${fixture}.crt"; then ok "${msg}"; else bad "${msg}"; fi
}
assert_log_has() {
  local pattern="$1" msg="$2"
  if grep -q -- "${pattern}" "${CURRENT_LOG}"; then ok "${msg}"; else bad "${msg}"; fi
}
assert_log_lacks() {
  local pattern="$1" msg="$2"
  if grep -q -- "${pattern}" "${CURRENT_LOG}"; then bad "${msg}"; else ok "${msg}"; fi
}

run_case() {
  local name="$1" service="$2"
  shift 2
  CURRENT_DIR="${WORK}/cases/${name}"
  mkdir -p "${CURRENT_DIR}"
  cp "${WORK}/fixtures/old.crt" "${CURRENT_DIR}/${FQDN}.crt"
  cp "${WORK}/fixtures/app.key" "${CURRENT_DIR}/${FQDN}.key"
  chmod 644 "${CURRENT_DIR}/${FQDN}.crt"
  chmod 600 "${CURRENT_DIR}/${FQDN}.key"
  CURRENT_LOG="${CURRENT_DIR}/mock.log"
  : > "${CURRENT_LOG}"

  set +e
  env PATH="${WORK}/bin:${PATH}" \
    MOCK_LOG="${CURRENT_LOG}" \
    MOCK_ROOT="${WORK}/fixtures/root.crt" \
    MOCK_NEW_CERT="${WORK}/fixtures/new.crt" \
    MOCK_BAD_CERT="${WORK}/fixtures/bad.crt" \
    CERT_DIR="${CURRENT_DIR}" \
    ROOT_CRT="${WORK}/fixtures/root.crt" \
    CA_URL="https://ca.test:9000" \
    SKIP_LOCK=1 \
    "$@" \
    bash "${RENEW}" "${FQDN}" "${service}" \
    > "${CURRENT_DIR}/out.log" 2>&1
  CURRENT_RC=$?
  set -e
}

echo "== renovacion nginx OK =="
run_case ok nginx MOCK_STEP_MODE=renew
assert_rc_zero "renovacion exitosa devuelve 0"
assert_cert_is new "instala el certificado renovado"
assert_mode "644" "${CURRENT_DIR}/${FQDN}.crt" "certificado queda 0644"
assert_mode "600" "${CURRENT_DIR}/${FQDN}.key" "clave queda 0600"
assert_log_has "^step ca renew --force --expires-in" "usa umbral --expires-in automatico"
assert_log_has "^step ca renew --force --expires-in [^ ]* --ca-url https://ca.test:9000 --root .*crt .*crt .*key$" "pasa opciones antes de los argumentos posicionales"
assert_log_has "^nginx -t$" "valida configuracion nginx"
assert_log_has "^systemctl reload nginx$" "recarga nginx"

echo "== certificado vigente (sin recarga) =="
run_case notdue nginx MOCK_STEP_MODE=notdue
assert_rc_zero "sin renovacion devuelve 0"
assert_cert_is old "conserva el certificado original"
assert_log_lacks "nginx -t" "no valida nginx si no cambio el certificado"
assert_log_lacks "systemctl reload" "no recarga si no cambio el certificado"

echo "== certificado nuevo con SAN incorrecto =="
run_case badhost nginx MOCK_STEP_MODE=badhost
assert_rc_nonzero "falla si el certificado no cubre el FQDN"
assert_cert_is old "restaura el certificado previo"
assert_log_lacks "systemctl reload" "no recarga si el certificado es invalido"

echo "== configuracion nginx invalida =="
run_case nginxfail nginx MOCK_STEP_MODE=renew MOCK_NGINX_RC=1
assert_rc_nonzero "falla si nginx -t falla"
assert_cert_is old "restaura el certificado previo"
assert_log_lacks "systemctl reload" "no recarga si la configuracion falla"

echo "== fallo de step con escritura parcial =="
run_case stepfail nginx MOCK_STEP_MODE=fail_partial
assert_rc_nonzero "falla si step ca renew falla"
assert_cert_is old "restaura el certificado previo"
assert_mode "600" "${CURRENT_DIR}/${FQDN}.key" "conserva la clave 0600"

echo "== fallo de recarga =="
run_case reloadfail nginx MOCK_STEP_MODE=renew MOCK_RELOAD_RC=1
assert_rc_nonzero "falla si systemctl reload falla"
assert_cert_is old "restaura el certificado previo"

echo "== apache2 OK =="
run_case apache apache2 MOCK_STEP_MODE=renew
assert_rc_zero "renovacion apache2 devuelve 0"
assert_cert_is new "instala el certificado renovado"
assert_log_has "^apache2ctl configtest$" "valida configuracion apache2"
assert_log_has "^systemctl reload apache2$" "recarga apache2"

echo "== FORCE=1 =="
run_case force nginx MOCK_STEP_MODE=renew FORCE=1
assert_rc_zero "renovacion forzada devuelve 0"
assert_log_has "^step ca renew --force " "usa --force"
assert_log_has "^step ca renew --force --ca-url https://ca.test:9000 --root .*crt .*crt .*key$" "pasa opciones antes de los argumentos posicionales al forzar"
assert_log_lacks "--expires-in" "omite --expires-in al forzar"

echo "== servicio no soportado =="
run_case badsvc ftp MOCK_STEP_MODE=renew
assert_rc_nonzero "rechaza servicio no soportado"
assert_log_lacks "^step " "no invoca step si el servicio es invalido"

echo
echo "Resultado: PASS=${PASS} FAIL=${FAIL}"
[[ "${FAIL}" -eq 0 ]]
