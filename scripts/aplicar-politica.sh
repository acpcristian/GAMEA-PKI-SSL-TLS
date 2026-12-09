#!/usr/bin/env bash
set -euo pipefail
umask 077

# Prepara (y opcionalmente aplica) authority.claims + authority.policy + tls.duration
# en el ca.json de la CA, preservando db, tls y el resto de la configuracion.
#
# Uso:
#   ./scripts/aplicar-politica.sh          # solo prepara y muestra; no toca la CA
#   ./scripts/aplicar-politica.sh --apply  # copia a la CA y reinicia (pide confirmacion)
#
# Variables:
#   CONTAINER_NAME  Nombre del contenedor de la CA (autodetectado).
#   TEMPLATE        Ruta de config/ca-policy-template.json.
#   TLS_DURATION    Duracion del certificado TLS propio de la CA (default 720h).
#   CA_URL          URL de salud (default nombre canonico).
#   ROOT_CERT       Certificado raiz dentro del contenedor.

CONTAINER_NAME="${CONTAINER_NAME:-$(docker ps --filter 'name=gamea-step-ca' --format '{{.Names}}' | head -n1)}"
REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
TEMPLATE="${TEMPLATE:-${REPO_ROOT}/config/ca-policy-template.json}"
TLS_DURATION="${TLS_DURATION:-720h}"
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

echo "==> Preparando ${NEW} (preserva db/tls; reemplaza claims/policy)"
python3 - "${TEMPLATE}" "${BACKUP}" "${NEW}" "${TLS_DURATION}" <<'PY'
import json
import os
import sys

tpl_path, src, dst, tls_duration = sys.argv[1:5]
tpl = json.load(open(tpl_path))
d = json.load(open(src))

tls = d.setdefault("tls", {})
tls["duration"] = tls_duration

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

echo "OK: claims/politica activos. El certificado TLS propio de la CA sigue siendo el anterior;"
echo "el siguiente paso es reemitirlo con --not-after ${TLS_DURATION} y reemplazar tls.certFile/tls.keyFile."
