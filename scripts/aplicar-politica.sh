#!/usr/bin/env bash
set -euo pipefail
umask 077

# Prepara (y opcionalmente aplica) authority.claims + authority.policy
# en el ca.json de la CA, preservando db, tls y el resto de la configuracion.
#
# IMPORTANTE (step-ca 0.31.0 con authority.enableAdmin=true):
#   step-ca carga provisioners, admins y la politica de emision desde
#   PostgreSQL (tabla authority_policies). En ese modo authority.policy de
#   ca.json NO se aplica. La politica activa se gestiona con:
#     step ca policy authority x509 ...
#   Ver docs/05-provisioners.md y docs/26-politica-crl-red.md.
#   Este script se niega a continuar si detecta enableAdmin=true, salvo que
#   se exporte FORCE_CA_JSON=1 (solo para claims/config, no para politica).
#
# Nota: el certificado TLS propio de step-ca NO se configura desde ca.json.
# Su vigencia es fija (24 h) y se renueva sola a 2/3 de la vida;
# tls.duration/type/certFile/keyFile solo aplican a apps embebidas.
#
# Uso:
#   ./scripts/aplicar-politica.sh          # solo prepara y muestra; no toca la CA
#   ./scripts/aplicar-politica.sh --apply  # copia a la CA y reinicia (pide confirmacion)
#
# Variables:
#   CONTAINER_NAME  Nombre del contenedor de la CA (autodetectado).
#   TEMPLATE        Ruta de config/ca-policy-template.json.
#   CA_URL          URL de salud (default nombre canonico).
#   ROOT_CERT       Certificado raiz dentro del contenedor.

CONTAINER_NAME="${CONTAINER_NAME:-$(docker ps --filter 'name=gamea-step-ca' --format '{{.Names}}' | head -n1)}"
REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
TEMPLATE="${TEMPLATE:-${REPO_ROOT}/config/ca-policy-template.json}"
CA_URL="${CA_URL:-https://ssl.ca.elalto.gob.bo:9000}"
ROOT_CERT="${ROOT_CERT:-/home/step/certs/root_ca.crt}"
APPLY=0
[[ "${1:-}" == "--apply" ]] && APPLY=1

if [[ -z "${CONTAINER_NAME}" ]]; then
  echo "ERROR: no se encontro un contenedor activo que coincida con 'gamea-step-ca'." >&2
  exit 1
fi
if [[ ! -r "${TEMPLATE}" ]]; then
  echo "ERROR: no se puede leer TEMPLATE=${TEMPLATE}" >&2
  exit 1
fi

TIMESTAMP=$(date +%Y%m%d-%H%M%S)
BACKUP="/root/ca.json.bak-${TIMESTAMP}"
NEW="/root/ca.json.new"

echo "==> Copiando ca.json actual a ${BACKUP}"
docker cp "${CONTAINER_NAME}:/home/step/config/ca.json" "${BACKUP}"
chmod 600 "${BACKUP}"

ENABLE_ADMIN=$(python3 - "${BACKUP}" <<'PY'
import json
import sys
d = json.load(open(sys.argv[1]))
print("true" if d.get("authority", {}).get("enableAdmin") is True else "false")
PY
)
if [[ "${ENABLE_ADMIN}" == "true" ]]; then
  echo "AVISO: authority.enableAdmin=true detectado." >&2
  echo "step-ca carga provisioners, admins y politica desde PostgreSQL; authority.policy de ca.json NO se aplica." >&2
  echo "La politica activa se gestiona con 'step ca policy authority x509 ...' (docs/05, docs/26)." >&2
  if [[ "${FORCE_CA_JSON:-0}" != "1" ]]; then
    echo "ERROR: no se modifica ca.json para evitar una falsa sensacion de politica aplicada." >&2
    echo "Si solo se desean actualizar claims en ca.json (la politica seguira en PostgreSQL), ejecutar con FORCE_CA_JSON=1." >&2
    exit 1
  fi
  echo "FORCE_CA_JSON=1: se actualizara claims/policy en ca.json, pero la politica activa sigue en PostgreSQL." >&2
fi

echo "==> Preparando ${NEW} (preserva db/tls; reemplaza claims/policy)"
python3 - "${TEMPLATE}" "${BACKUP}" "${NEW}" <<'PY'
import json
import os
import sys

tpl_path, src, dst = sys.argv[1:4]
tpl = json.load(open(tpl_path))
d = json.load(open(src))

authority = d.setdefault("authority", {})
authority["claims"] = tpl["authority"]["claims"]
authority["policy"] = tpl["authority"]["policy"]

with open(dst, "w") as f:
    json.dump(d, f, indent=2)
os.chmod(dst, 0o600)
PY

python3 -m json.tool "${NEW}" >/dev/null

echo "==> Secciones que se aplicarian (sin secretos)"
python3 - "${NEW}" <<'PY'
import json
import sys

d = json.load(open(sys.argv[1]))
print(json.dumps({
    "tls": d.get("tls", {}),
    "claims": d["authority"]["claims"],
    "policy": d["authority"]["policy"],
}, indent=2, ensure_ascii=False))
PY

echo
echo "Backup: ${BACKUP}"
echo "Nuevo:  ${NEW}"

if [[ "${APPLY}" -ne 1 ]]; then
  echo "Revisa la salida. Para aplicar y reiniciar: $0 --apply"
  exit 0
fi

read -rp '¿Aplicar ca.json y reiniciar la CA? escriba SI: ' OK < /dev/tty
if [[ "${OK}" != "SI" ]]; then
  echo "Cancelado; no se modifico la CA."
  exit 1
fi

echo "==> Copiando ca.json al contenedor (preserva owner/mode del archivo existente)"
docker exec -i "${CONTAINER_NAME}" sh -c 'cat > /home/step/config/ca.json' < "${NEW}"

echo "==> Reiniciando la CA para activar claims/politica"
docker restart "${CONTAINER_NAME}"

HEALTH_OK=0
for _ in $(seq 1 10); do
  if docker exec "${CONTAINER_NAME}" step ca health --ca-url "${CA_URL}" --root "${ROOT_CERT}"; then
    HEALTH_OK=1
    break
  fi
  sleep 3
done

if [[ "${HEALTH_OK}" -ne 1 ]]; then
  echo "ERROR: la CA no respondio con la nueva configuracion." >&2
  echo "Restaurar ${BACKUP} y reiniciar." >&2
  exit 1
fi

echo "OK: claims/politica activos."
echo "El certificado TLS propio de la CA es autogestionado por step-ca (24 h,"
echo "renovacion automatica a 2/3 de la vida); no se reemplaza por archivo."
