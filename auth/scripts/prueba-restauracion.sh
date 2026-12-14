#!/usr/bin/env bash
# Prueba de restauración aislada de Authelia (B2) y control negativo (B3).
#
# - Toma el estado de Authelia del respaldo cifrado más reciente (o del
#   contenedor en marcha con --from-live).
# - Lo arranca en un contenedor temporal, SIN red y SIN puertos publicados.
# - Comprueba que la base descifra y que el dispositivo TOTP sobrevive (B2).
# - Repite con una clave de cifrado distinta para confirmar que el control
#   negativo falla (B3).
# - Nunca detiene ni modifica el Authelia de producción ni su volumen.
#
# Uso:
#   sudo bash scripts/prueba-restauracion.sh
#   sudo bash scripts/prueba-restauracion.sh --from-live
#   sudo bash scripts/prueba-restauracion.sh --from-backup /ruta/archivo.tar.gz.gpg
#   sudo bash scripts/prueba-restauracion.sh --keep          # conserva el temporal
#   sudo bash scripts/prueba-restauracion.sh --skip-negative # solo B2
#
# Requisitos: root, docker, gpg. Con --from-live el contenedor debe estar arriba.
set -euo pipefail
umask 077

AUTH_DIR="${AUTH_DIR:-/root/gamea-pki/auth}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/gamea-pki}"
PASS_FILE="${BACKUP_PASSPHRASE_FILE:-/root/.config/gamea-pki/backup.pass}"
PROD_CONTAINER="${PROD_CONTAINER:-gamea-authelia}"
USUARIO="${USUARIO:-cponce}"
URL_POLITICA="${URL_POLITICA:-https://ssl.ca.elalto.gob.bo/admin/}"
CT_B2="gamea-authelia-restore-test"
CT_B3="gamea-authelia-restore-neg"

die() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }
ok() { printf '[ OK ] %s\n' "$*"; }
info() { printf '[INFO] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }

ORIGEN="backup"
ARCHIVO=""
KEEP=0
NEGATIVO=1
for arg in "$@"; do
  case "${arg}" in
    --from-live) ORIGEN="live" ;;
    --from-backup) ORIGEN="backup" ;;
    --keep) KEEP=1 ;;
    --skip-negative) NEGATIVO=0 ;;
    -h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) die "Argumento no reconocido: ${arg}" ;;
    *) ARCHIVO="${arg}" ;;
  esac
done

[[ "${EUID}" -eq 0 ]] || die "Ejecutar como root (sudo)."
command -v docker >/dev/null || die "docker no está disponible."
[[ "${PROD_CONTAINER}" != "${CT_B2}" && "${PROD_CONTAINER}" != "${CT_B3}" ]] || die "Nombre de contenedor inseguro."

docker inspect -f '{{.State.Status}}' "${PROD_CONTAINER}" >/dev/null 2>&1 \
  || die "No existe el contenedor de producción ${PROD_CONTAINER}."
IMAGE="$(docker inspect -f '{{.Config.Image}}' "${PROD_CONTAINER}")"
[[ -n "${IMAGE}" ]] || die "No se pudo determinar la imagen de ${PROD_CONTAINER}."
info "imagen: ${IMAGE}"

TMP="$(mktemp -d /var/tmp/authelia-restore.XXXXXXXX)"
R="${TMP}/restore"
cleanup() {
  docker rm -f "${CT_B2}" "${CT_B3}" >/dev/null 2>&1 || true
  if [[ "${KEEP}" -eq 1 ]]; then
    warn "directorio temporal conservado: ${TMP}"
  else
    rm -rf "${TMP}"
  fi
}
trap cleanup EXIT

mkdir -p "${R}/config" "${R}/secrets" "${R}/data"

# --- 1) Origen del estado -------------------------------------------------
if [[ "${ORIGEN}" == "live" ]]; then
  info "origen: contenedor ${PROD_CONTAINER}"
  docker cp "${PROD_CONTAINER}:/config/configuration.yml" "${R}/config/" >/dev/null
  docker cp "${PROD_CONTAINER}:/config/users.yml" "${R}/config/" >/dev/null
  docker cp "${PROD_CONTAINER}:/secrets/." "${R}/secrets/" >/dev/null
  for f in db.sqlite3 db.sqlite3-wal db.sqlite3-shm; do
    docker cp "${PROD_CONTAINER}:/data/${f}" "${R}/data/" 2>/dev/null || true
  done
else
  [[ -n "${ARCHIVO}" ]] || ARCHIVO="$(ls -t "${BACKUP_DIR}"/gamea-stepca-*.tar.gz.gpg 2>/dev/null | head -n1)"
  [[ -n "${ARCHIVO}" && -f "${ARCHIVO}" ]] || die "No hay archivo de respaldo en ${BACKUP_DIR}."
  [[ -f "${PASS_FILE}" ]] || die "Falta la passphrase del respaldo: ${PASS_FILE}"
  info "origen: ${ARCHIVO}"
  gpg --batch --quiet --passphrase-file "${PASS_FILE}" -d "${ARCHIVO}" \
    | tar -xz -C "${TMP}" authelia
  cp -a "${TMP}/authelia/configuration.yml" "${R}/config/"
  cp -a "${TMP}/authelia/users.yml" "${R}/config/"
  cp -a "${TMP}/authelia/secrets/." "${R}/secrets/"
  # Restaurar la base con su WAL/SHM si el respaldo los incluye: sin ellos se
  # pierden las transacciones pendientes (p. ej. el último TOTP enrolado).
  for f in db.sqlite3 db.sqlite3-wal db.sqlite3-shm; do
    if [[ -f "${TMP}/authelia/${f}" ]]; then
      cp -a "${TMP}/authelia/${f}" "${R}/data/"
    fi
  done
  if [[ ! -f "${TMP}/authelia/db.sqlite3-wal" ]]; then
    warn "el respaldo no incluye db.sqlite3-wal; puede faltar el último estado (TOTP/sesiones)."
  fi
fi

[[ -s "${R}/config/configuration.yml" ]] || die "configuration.yml vacío."
[[ -s "${R}/config/users.yml" ]] || die "users.yml vacío."
[[ -s "${R}/data/db.sqlite3" ]] || die "db.sqlite3 ausente o vacío."
[[ -s "${R}/secrets/storage_encryption_key" ]] || die "falta secrets/storage_encryption_key."
ok "estado copiado (config, usuarios, secretos y base)"

# --- 2) Arranque aislado (B2) ---------------------------------------------
docker rm -f "${CT_B2}" >/dev/null 2>&1 || true
docker run -d --name "${CT_B2}" \
  --network none \
  --security-opt 'no-new-privileges:true' \
  -e TZ="${TZ:-America/La_Paz}" \
  -e AUTHELIA_IDENTITY_VALIDATION_RESET_PASSWORD_JWT_SECRET_FILE=/secrets/jwt_secret \
  -e AUTHELIA_SESSION_SECRET_FILE=/secrets/session_secret \
  -e AUTHELIA_STORAGE_ENCRYPTION_KEY_FILE=/secrets/storage_encryption_key \
  -v "${R}/config/configuration.yml:/config/configuration.yml:ro" \
  -v "${R}/config/users.yml:/config/users.yml" \
  -v "${R}/secrets:/secrets:ro" \
  -v "${R}/data:/data" \
  "${IMAGE}" >/dev/null

arrancado=0
for _ in $(seq 1 40); do
  if docker logs "${CT_B2}" 2>&1 | grep -q 'Startup complete'; then arrancado=1; break; fi
  sleep 1
done
if [[ "${arrancado}" -ne 1 ]]; then
  docker logs "${CT_B2}" 2>&1 | tail -20 >&2 || true
  die "Authelia restaurado no llegó a 'Startup complete' (B2)."
fi
ok "B2a: Authelia restaurado arranca (Startup complete)"

salida="$(docker exec "${CT_B2}" authelia storage encryption check --verbose \
  --config /config/configuration.yml 2>&1)" && rc=0 || rc=$?
# La CLI imprime el veredicto y devuelve 0 aunque el resultado sea FAILURE:
# la evidencia válida es el texto 'Storage Encryption Key Validation: SUCCESS'.
if [[ "${rc}" -eq 0 ]] && grep -q 'Storage Encryption Key Validation: SUCCESS' <<<"${salida}"; then
  ok "B2b: todas las filas cifradas descifran (encryption check --verbose)"
else
  printf '%s\n' "${salida}" >&2
  die "B2b: la base restaurada no descifra completo (rc=${rc})."
fi

# El mensaje esperado es "already has a TOTP"; si la generación funcionara,
# significaría que el dispositivo no sobrevivió al respaldo. No se imprime la
# salida de este comando: un éxito incluiría el URI con el secreto.
salida="$(docker exec "${CT_B2}" authelia storage user totp generate "${USUARIO}" \
  --config /config/configuration.yml 2>&1)" && rc=0 || rc=$?
if [[ "${rc}" -ne 0 ]] && grep -qi 'already has a TOTP' <<<"${salida}"; then
  ok "B2c: el dispositivo TOTP de '${USUARIO}' sobrevive al respaldo"
else
  die "B2c: el TOTP de '${USUARIO}' no está presente o la base no descifró (rc=${rc}); salida oculta."
fi

salida="$(docker exec "${CT_B2}" authelia access-control check-policy \
  --config /config/configuration.yml \
  --url "${URL_POLITICA}" --username "${USUARIO}" 2>&1)" || true
if grep -q "policy 'two_factor'" <<<"${salida}"; then
  ok "B2c: users.yml restaurado se carga y la política two_factor se evalúa"
else
  printf '%s\n' "${salida}" >&2
  die "B2c: la política no devolvió two_factor."
fi

# --- 3) Control negativo (B3): clave de cifrado distinta -------------------
if [[ "${NEGATIVO}" -eq 1 ]]; then
  R3="${TMP}/restore-neg"
  mkdir -p "${R3}/config" "${R3}/secrets" "${R3}/data"
  cp -a "${R}/config/." "${R3}/config/"
  cp -a "${R}/secrets/." "${R3}/secrets/"
  cp -a "${R}/data/." "${R3}/data/"
  head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "${R3}/secrets/storage_encryption_key"
  chmod 600 "${R3}/secrets/storage_encryption_key"

  # Con la clave incorrecta el servidor aborta al arrancar, así que no sirve
  # lanzarlo en segundo plano y hacer exec (el contenedor ya no está vivo).
  # Se ejecuta la CLI una sola vez; además imprime SUCCESS/FAILURE y devuelve 0
  # en ambos casos, por lo que la evidencia es el texto, no el código de salida.
  salida="$(docker run --rm \
    --network none \
    --security-opt 'no-new-privileges:true' \
    -e TZ="${TZ:-America/La_Paz}" \
    -e AUTHELIA_IDENTITY_VALIDATION_RESET_PASSWORD_JWT_SECRET_FILE=/secrets/jwt_secret \
    -e AUTHELIA_SESSION_SECRET_FILE=/secrets/session_secret \
    -e AUTHELIA_STORAGE_ENCRYPTION_KEY_FILE=/secrets/storage_encryption_key \
    -v "${R3}/config/configuration.yml:/config/configuration.yml:ro" \
    -v "${R3}/config/users.yml:/config/users.yml" \
    -v "${R3}/secrets:/secrets:ro" \
    -v "${R3}/data:/data" \
    "${IMAGE}" authelia storage encryption check --verbose \
    --config /config/configuration.yml 2>&1)" && rc=0 || rc=$?
  if ! grep -q 'Storage Encryption Key Validation: SUCCESS' <<<"${salida}" \
     && grep -qE 'Storage Encryption Key Validation: (FAILURE|UNKNOWN)' <<<"${salida}"; then
    ok "B3: con clave distinta la base no descifra (control negativo correcto)"
  else
    printf '%s\n' "${salida}" >&2
    die "B3: el control negativo no falló como se esperaba (rc=${rc})."
  fi
else
  warn "B3 omitido por --skip-negative."
fi

echo
printf '[PASS] restauración verificada con %s\n' "${IMAGE}"
echo "       producción intacta: ${PROD_CONTAINER} sigue en $(docker inspect -f '{{.State.Status}}' "${PROD_CONTAINER}")"
