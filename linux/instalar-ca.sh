#!/usr/bin/env bash
set -euo pipefail

# Instala la CA raiz institucional de GAMEA en Ubuntu/Debian
# Uso: sudo ./instalar-ca.sh <HUELLA_DIGITAL_SHA256>

CA_URL="${CA_URL:-https://ssl.ca.elalto.gob.bo:9000}"
FINGERPRINT="${1:-}"

if [[ -z "${FINGERPRINT}" ]]; then
  echo "ERROR: Debe proporcionar la huella digital SHA-256 oficial de la Root CA." >&2
  echo "Uso: sudo $0 <FINGERPRINT>" >&2
  exit 1
fi

if ! command -v step >/dev/null 2>&1; then
  echo "ERROR: step CLI no esta instalado en este equipo." >&2
  exit 1
fi

TMP_CRT=$(mktemp)
trap 'rm -f "${TMP_CRT}"' EXIT

step ca root "${TMP_CRT}" --ca-url "${CA_URL}" --fingerprint "${FINGERPRINT}"
sudo install -m 0644 "${TMP_CRT}" /usr/local/share/ca-certificates/gamea-root-ca.crt
sudo update-ca-certificates

echo "Root CA de GAMEA instalada y confiada en /usr/local/share/ca-certificates/gamea-root-ca.crt"
