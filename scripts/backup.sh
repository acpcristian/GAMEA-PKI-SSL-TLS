#!/usr/bin/env bash
# Respaldo cifrado de Smallstep CA + PostgreSQL (+ Authelia y panel admin si están desplegados).
# - Copia /home/step (certificados, configuracion y claves de la CA intermedia).
# - Genera un pg_dump consistente de la base stepca (provisioners, revocaciones, historial).
# - Incluye docker inspect (entorno) para reconstruccion; todo el archivo se cifra.
# - Si /root/gamea-pki/auth existe, agrega configuration.yml, users.yml, .env,
#   secrets/ y la base SQLite de Authelia (identidades, sesiones y dispositivos MFA).
# - Si existe el contenedor del panel administrativo, agrega su volumen /data
#   (hosts-inventario.json, admin-requests.db con WAL/SHM, .csrf_key, audit.log
#   y cert-meta.json si existe) y /etc/gamea-pki/{admin-db.pass,root_ca.crt}.
# - Falla si root_ca_key sigue en /home/step; la raiz debe estar en custodia offline.
#   Para un respaldo de contingencia, definir ALLOW_ROOT_KEY_IN_BACKUP=1.
set -euo pipefail
umask 077

CA_CONTAINER="${CA_CONTAINER:-$(docker ps --filter 'name=gamea-step-ca' --format '{{.Names}}' | head -n1)}"
DB_CONTAINER="${DB_CONTAINER:-$(docker ps --filter 'name=gamea-step-db' --format '{{.Names}}' | head -n1)}"
AUTH_DIR="${AUTH_DIR:-/root/gamea-pki/auth}"
AUTHELIA_CONTAINER="${AUTHELIA_CONTAINER:-$(docker ps --filter 'name=gamea-authelia' --format '{{.Names}}' | head -n1)}"
PANEL_CONTAINER="${PANEL_CONTAINER:-$(docker ps -a --filter 'name=gamea-pki-admin' --format '{{.Names}}' | head -n1)}"
HOST_CONFIG_DIR="${HOST_CONFIG_DIR:-/etc/gamea-pki}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/gamea-pki}"
RETENTION_DAYS="${RETENTION_DAYS:-30}"
TIMESTAMP=$(date +%Y%m%d-%H%M%S)
ARCHIVE="${BACKUP_DIR}/gamea-stepca-${TIMESTAMP}.tar.gz"

if [[ -z "${CA_CONTAINER}" || -z "${DB_CONTAINER}" ]]; then
  echo "ERROR: no se encontraron los contenedores activos de la CA o PostgreSQL." >&2
  echo "  CA_CONTAINER=${CA_CONTAINER:-<vacio>}" >&2
  echo "  DB_CONTAINER=${DB_CONTAINER:-<vacio>}" >&2
  exit 1
fi

if [[ -z "${BACKUP_PASSPHRASE_FILE:-}" && -z "${BACKUP_PASSPHRASE:-}" ]]; then
  echo "ERROR: defina BACKUP_PASSPHRASE_FILE (recomendado) o BACKUP_PASSPHRASE." >&2
  exit 1
fi

if [[ -n "${BACKUP_PASSPHRASE_FILE:-}" && ! -r "${BACKUP_PASSPHRASE_FILE}" ]]; then
  echo "ERROR: no se puede leer BACKUP_PASSPHRASE_FILE=${BACKUP_PASSPHRASE_FILE}" >&2
  exit 1
fi

mkdir -p "${BACKUP_DIR}"
chmod 700 "${BACKUP_DIR}"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "${TMP_DIR}"' EXIT

echo "==> Copiando /home/step desde ${CA_CONTAINER}"
docker cp "${CA_CONTAINER}:/home/step" "${TMP_DIR}/step"

if [[ -f "${TMP_DIR}/step/secrets/root_ca_key" ]]; then
  if [[ "${ALLOW_ROOT_KEY_IN_BACKUP:-0}" != "1" ]]; then
    echo "ERROR: root_ca_key presente en /home/step." >&2
    echo "       Retírela a custodia offline antes de respaldar (scripts/retirar-root-key.sh)." >&2
    echo "       Para un respaldo de contingencia, defina ALLOW_ROOT_KEY_IN_BACKUP=1." >&2
    exit 1
  fi
  echo "ADVERTENCIA: incluyendo root_ca_key por ALLOW_ROOT_KEY_IN_BACKUP=1." >&2
fi

echo "==> Generando pg_dump de stepca desde ${DB_CONTAINER}"
docker exec "${DB_CONTAINER}" pg_dump -U stepca -d stepca -Fc > "${TMP_DIR}/stepca.dump"
if [[ ! -s "${TMP_DIR}/stepca.dump" ]]; then
  echo "ERROR: pg_dump genero un archivo vacio." >&2
  exit 1
fi

echo "==> Capturando metadatos de contenedores"
inspect_targets=("${CA_CONTAINER}" "${DB_CONTAINER}")
if [[ -n "${AUTHELIA_CONTAINER}" ]]; then
  inspect_targets+=("${AUTHELIA_CONTAINER}")
fi
if [[ -n "${PANEL_CONTAINER}" ]]; then
  inspect_targets+=("${PANEL_CONTAINER}")
fi
docker inspect "${inspect_targets[@]}" > "${TMP_DIR}/docker-inspect.json" 2>/dev/null || true

# Authelia es opcional: si no está desplegado, el respaldo de la CA sigue igual.
EXTRA_PATHS=()
if [[ -d "${AUTH_DIR}" ]]; then
  echo "==> Copiando configuración de Authelia desde ${AUTH_DIR}"
  mkdir -p "${TMP_DIR}/authelia"
  chmod 700 "${TMP_DIR}/authelia"
  for f in configuration.yml users.yml .env; do
    if [[ -f "${AUTH_DIR}/${f}" ]]; then
      cp -a "${AUTH_DIR}/${f}" "${TMP_DIR}/authelia/${f}"
    fi
  done
  if [[ -d "${AUTH_DIR}/secrets" ]]; then
    cp -a "${AUTH_DIR}/secrets" "${TMP_DIR}/authelia/secrets"
  fi
  if [[ -n "${AUTHELIA_CONTAINER}" ]]; then
    echo "==> Copiando estado de Authelia desde ${AUTHELIA_CONTAINER}"
    # La base se copia junto con su WAL y su SHM. Omitirlos descarta las
    # transacciones aún no consolidadas (por ejemplo, un TOTP recién enrolado
    # o una sesión nueva) y la restauración devuelve un estado anterior.
    # Para una copia totalmente consistente, detener gamea-authelia durante el
    # respaldo (solo afecta /auth); ver docs/11-respaldos.md.
    for f in db.sqlite3 db.sqlite3-wal db.sqlite3-shm; do
      if docker cp "${AUTHELIA_CONTAINER}:/data/${f}" "${TMP_DIR}/authelia/${f}" 2>/dev/null; then
        :
      elif [[ "${f}" == "db.sqlite3" ]]; then
        echo "ADVERTENCIA: no se pudo copiar /data/db.sqlite3 de ${AUTHELIA_CONTAINER}." >&2
      fi
    done
    docker cp "${AUTHELIA_CONTAINER}:/data/notifications.txt" \
      "${TMP_DIR}/authelia/notifications.txt" 2>/dev/null || true
    echo "ADVERTENCIA: db.sqlite3 se copió en caliente con su WAL/SHM; si Authelia escribía durante la copia, validar con auth/scripts/prueba-restauracion.sh antes de confiar en el respaldo." >&2
  else
    echo "ADVERTENCIA: Authelia no está corriendo; se respaldan solo archivos de configuración." >&2
  fi
  EXTRA_PATHS+=("authelia")
else
  echo "==> Authelia no desplegado en ${AUTH_DIR}; se omite"
fi

# Panel administrativo: el estado local (solicitudes, hosts, auditoría y clave
# CSRF) vive solo en el volumen pki-admin-data. Si no se incluye aquí, una
# restauración del servidor pierde las solicitudes y el inventario de hosts.
if [[ -n "${PANEL_CONTAINER}" ]]; then
  echo "==> Copiando estado del panel desde ${PANEL_CONTAINER}:/data"
  mkdir -p "${TMP_DIR}/admin-data"
  chmod 700 "${TMP_DIR}/admin-data"
  if ! docker cp "${PANEL_CONTAINER}:/data/." "${TMP_DIR}/admin-data/"; then
    echo "ERROR: no se pudo copiar /data de ${PANEL_CONTAINER}." >&2
    exit 1
  fi
  EXTRA_PATHS+=("admin-data")
  echo "ADVERTENCIA: admin-requests.db se copió en caliente con su WAL/SHM; si el panel escribía durante la copia, validar con scripts/verificar-respaldo.sh antes de confiar en el respaldo." >&2
else
  echo "==> Panel administrativo no encontrado; se omite pki-admin-data"
fi

# Secretos/raíz del panel fuera del volumen: necesarios para recrear el
# contenedor y que pki_admin_ro pueda autenticarse en PostgreSQL restaurado.
if [[ -d "${HOST_CONFIG_DIR}" ]]; then
  echo "==> Copiando configuración del panel desde ${HOST_CONFIG_DIR}"
  mkdir -p "${TMP_DIR}/host-config"
  chmod 700 "${TMP_DIR}/host-config"
  copied_host_config=0
  for f in admin-db.pass root_ca.crt; do
    if [[ -f "${HOST_CONFIG_DIR}/${f}" ]]; then
      cp -a "${HOST_CONFIG_DIR}/${f}" "${TMP_DIR}/host-config/${f}"
      copied_host_config=1
      if [[ "${f}" == "admin-db.pass" ]]; then
        chmod 600 "${TMP_DIR}/host-config/${f}"
      fi
    fi
  done
  if [[ "${copied_host_config}" -eq 1 ]]; then
    EXTRA_PATHS+=("host-config")
  fi
fi
if [[ -n "${PANEL_CONTAINER}" && ! -f "${TMP_DIR}/host-config/admin-db.pass" ]]; then
  echo "ERROR: contenedor del panel presente pero falta ${HOST_CONFIG_DIR}/admin-db.pass; el respaldo sería incompleto." >&2
  exit 1
fi

echo "==> Empaquetando"
tar_paths=(step stepca.dump docker-inspect.json)
if [[ ${#EXTRA_PATHS[@]} -gt 0 ]]; then
  tar_paths+=("${EXTRA_PATHS[@]}")
fi
tar -C "${TMP_DIR}" -czf "${ARCHIVE}" "${tar_paths[@]}"
rm -f "${TMP_DIR}/stepca.dump"

echo "==> Cifrando con AES256"
GPG_ARGS=(--batch --yes --symmetric --cipher-algo AES256)
if [[ -n "${BACKUP_PASSPHRASE_FILE:-}" ]]; then
  GPG_ARGS+=(--passphrase-file "${BACKUP_PASSPHRASE_FILE}")
else
  echo "ADVERTENCIA: BACKUP_PASSPHRASE en variable de entorno puede quedar visible en la lista de procesos." >&2
  GPG_ARGS+=(--passphrase "${BACKUP_PASSPHRASE}")
fi
gpg "${GPG_ARGS[@]}" -o "${ARCHIVE}.gpg" "${ARCHIVE}"
rm -f "${ARCHIVE}"

sha256sum "${ARCHIVE}.gpg" > "${ARCHIVE}.gpg.sha256"
chmod 600 "${ARCHIVE}.gpg" "${ARCHIVE}.gpg.sha256"

find "${BACKUP_DIR}" -name "gamea-stepca-*.tar.gz.gpg*" -mtime +"${RETENTION_DAYS}" -delete
echo "Respaldo cifrado generado: ${ARCHIVE}.gpg"
echo "Verifique: sha256sum -c ${ARCHIVE}.gpg.sha256"
