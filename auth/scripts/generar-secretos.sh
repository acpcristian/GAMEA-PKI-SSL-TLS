#!/usr/bin/env bash
# Genera los tres secretos de Authelia en auth/secrets/.
# No imprime valores y no sobrescribe archivos existentes.
#
# Uso: bash auth/scripts/generar-secretos.sh
# Requiere openssl. En Windows usar WSL o el servidor Linux.

set -euo pipefail
umask 077

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
auth_dir="$(cd "${script_dir}/.." && pwd)"
secrets_dir="${auth_dir}/secrets"

if ! command -v openssl >/dev/null 2>&1; then
  echo "ERROR: openssl no está disponible." >&2
  exit 1
fi

mkdir -p "${secrets_dir}"
chmod 700 "${secrets_dir}"

for name in jwt_secret session_secret storage_encryption_key; do
  file="${secrets_dir}/${name}"
  if [[ -e "${file}" ]]; then
    echo "Ya existe: ${file} (no se sobrescribe)"
    continue
  fi
  openssl rand -base64 48 > "${file}"
  chmod 600 "${file}"
  echo "Creado: ${file}"
done

echo "Listo. No commitear auth/secrets/."
