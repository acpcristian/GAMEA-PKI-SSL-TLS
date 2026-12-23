#!/usr/bin/env bash
# Laboratorio aislado de rotacion de CA intermedia (clase B).
# - Genera una raiz sintetica, una intermedia "vieja" y una intermedia "nueva".
# - Emite hojas con cada intermedia y valida las cadenas contra la raiz sintetica.
# - Comprueba que una hoja de la intermedia vieja no valida con la nueva.
# No toca /home/step, contenedores, PostgreSQL ni la CA de produccion.
# Uso: bash scripts/lab-rotacion-intermedia.sh
set -euo pipefail
umask 077
export MSYS2_ARG_CONV_EXCL='/CN'

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); echo "  PASS: $*"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL: $*"; }
quiet() { "$@" >/dev/null 2>&1; }

cat > "${WORK}/ca.ext" <<'EOF'
basicConstraints=critical,CA:TRUE,pathlen:0
keyUsage=critical,keyCertSign,cRLSign
subjectKeyIdentifier=hash
authorityKeyIdentifier=keyid,issuer
EOF

cat > "${WORK}/leaf.ext" <<'EOF'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=DNS:app.test.elalto.gob.bo
subjectKeyIdentifier=hash
authorityKeyIdentifier=keyid,issuer
EOF

make_ca() {
  local name="$1" serial="$2"
  quiet openssl genrsa -out "${WORK}/${name}.key" 2048
  quiet openssl req -new -key "${WORK}/${name}.key" -out "${WORK}/${name}.csr" \
    -subj "/CN=GAMEA Lab ${name} Intermediate CA"
  quiet openssl x509 -req -in "${WORK}/${name}.csr" \
    -CA "${WORK}/root.crt" -CAkey "${WORK}/root.key" \
    -set_serial "${serial}" -days 1825 -sha256 \
    -extfile "${WORK}/ca.ext" -out "${WORK}/${name}.crt"
}

make_leaf() {
  local ca="$1" name="$2" serial="$3"
  quiet openssl genrsa -out "${WORK}/${name}.key" 2048
  quiet openssl req -new -key "${WORK}/${name}.key" -out "${WORK}/${name}.csr" \
    -subj "/CN=app.test.elalto.gob.bo"
  quiet openssl x509 -req -in "${WORK}/${name}.csr" \
    -CA "${WORK}/${ca}.crt" -CAkey "${WORK}/${ca}.key" \
    -set_serial "${serial}" -days 365 -sha256 \
    -extfile "${WORK}/leaf.ext" -out "${WORK}/${name}.crt"
}

verify_chain() {
  local ca="$1" leaf="$2"
  quiet openssl verify -CAfile "${WORK}/root.crt" -untrusted "${WORK}/${ca}.crt" "${WORK}/${leaf}.crt"
}

echo "== Raiz sintetica =="
quiet openssl genrsa -out "${WORK}/root.key" 2048
quiet openssl req -x509 -new -key "${WORK}/root.key" -sha256 -days 3650 \
  -out "${WORK}/root.crt" -subj "/CN=GAMEA Lab Root CA" \
  -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,keyCertSign,cRLSign"
openssl x509 -in "${WORK}/root.crt" -noout -text > "${WORK}/root.txt"
if grep -q 'CA:TRUE' "${WORK}/root.txt"; then
  ok "raiz sintetica creada con basicConstraints CA:TRUE"
else
  bad "raiz sintetica sin CA:TRUE"
fi

echo "== Intermedias vieja y nueva firmadas por la misma raiz =="
make_ca "inter-old" 0x1001
make_ca "inter-new" 0x1002
if openssl verify -CAfile "${WORK}/root.crt" "${WORK}/inter-old.crt" >/dev/null 2>&1; then
  ok "intermedia vieja valida contra la raiz"
else
  bad "intermedia vieja no valida contra la raiz"
fi
if openssl verify -CAfile "${WORK}/root.crt" "${WORK}/inter-new.crt" >/dev/null 2>&1; then
  ok "intermedia nueva valida contra la raiz"
else
  bad "intermedia nueva no valida contra la raiz"
fi
if [[ "$(openssl x509 -in "${WORK}/inter-old.crt" -noout -pubkey | openssl sha256)" != \
      "$(openssl x509 -in "${WORK}/inter-new.crt" -noout -pubkey | openssl sha256)" ]]; then
  ok "intermedia nueva usa una clave publica distinta"
else
  bad "intermedia nueva reutiliza la clave publica anterior"
fi

echo "== Hojas emitidas y validacion de cadenas =="
make_leaf "inter-old" "leaf-old" 0x2001
make_leaf "inter-new" "leaf-new" 0x2002
if verify_chain "inter-old" "leaf-old"; then
  ok "hoja de la intermedia vieja valida contra raiz + intermedia vieja"
else
  bad "hoja vieja no valida con su cadena"
fi
if verify_chain "inter-new" "leaf-new"; then
  ok "hoja de la intermedia nueva valida contra raiz + intermedia nueva"
else
  bad "hoja nueva no valida con su cadena"
fi

echo "== Frontera de rotacion =="
if verify_chain "inter-new" "leaf-old" 2>/dev/null; then
  bad "una hoja vieja no deberia validar con la intermedia nueva"
else
  ok "hoja vieja no valida con la intermedia nueva (reemision requerida)"
fi
if verify_chain "inter-old" "leaf-new" 2>/dev/null; then
  bad "una hoja nueva no deberia validar con la intermedia vieja"
else
  ok "hoja nueva no valida con la intermedia vieja"
fi

echo
echo "Resultado: PASS=${PASS} FAIL=${FAIL}"
[[ "${FAIL}" -eq 0 ]]
