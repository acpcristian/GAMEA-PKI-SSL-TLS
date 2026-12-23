#!/usr/bin/env bash
# Simulacro cronometrado de recuperacion (DR) en entorno aislado (clase B).
# - Descifra el respaldo cifrado mas reciente (o el indicado) en /dev/shm.
# - Restaura PostgreSQL y /home/step en una red Docker interna sin puertos.
# - Arranca un step-ca temporal, valida health y emite un certificado de prueba.
# - Mide RTO (inicio -> CA sana + emision verificada) y RPO (edad del respaldo).
# - No toca contenedores, volumenes, puertos ni la base de produccion.
# Uso:
#   BACKUP_PASSPHRASE_FILE=/root/.config/gamea-pki/backup.pass \
#     sudo bash scripts/simulacro-dr.sh [respaldo.tar.gz.gpg]
set -euo pipefail
umask 077

BACKUP="${1:-}"
PASSFILE="${BACKUP_PASSPHRASE_FILE:-/root/.config/gamea-pki/backup.pass}"
if [[ -z "${BACKUP}" ]]; then
  BACKUP="$(ls -t /var/backups/gamea-pki/gamea-stepca-*.tar.gz.gpg 2>/dev/null | head -n1 || true)"
fi
[[ -n "${BACKUP}" && -f "${BACKUP}" ]] || { echo "ERROR: no se encontro respaldo." >&2; exit 1; }
[[ -r "${PASSFILE}" ]] || { echo "ERROR: no se puede leer BACKUP_PASSPHRASE_FILE=${PASSFILE}" >&2; exit 1; }

for cmd in docker gpg tar openssl; do
  command -v "${cmd}" >/dev/null 2>&1 || { echo "ERROR: falta ${cmd}" >&2; exit 1; }
done

TS="$(date -u +%Y%m%dT%H%M%SZ)"
PROD_CA="$(docker ps --filter 'publish=9000' --format '{{.Names}}' | head -n1)"
PROD_DB="$(docker ps --filter 'name=gamea-step-db' --format '{{.Names}}' | head -n1)"
[[ -n "${PROD_CA}" && -n "${PROD_DB}" ]] || { echo "ERROR: no se encontraron CA/DB de produccion." >&2; exit 1; }
CA_IMG="$(docker inspect -f '{{.Config.Image}}' "${PROD_CA}")"
DB_IMG="$(docker inspect -f '{{.Config.Image}}' "${PROD_DB}")"
[[ -n "${CA_IMG}" && -n "${DB_IMG}" ]] || { echo "ERROR: no se pudo obtener imagen de CA/DB." >&2; exit 1; }

WORK="$(mktemp -d /dev/shm/gamea-drill.XXXXXX)"
NET="gamea-drill-net-${TS}-$$"
DB="gamea-drill-db-${TS}-$$"
CA="gamea-drill-ca-${TS}-$$"
TMP_PW="$(openssl rand -hex 16)"

cleanup() {
  docker rm -f "${CA}" "${DB}" >/dev/null 2>&1 || true
  docker network rm "${NET}" >/dev/null 2>&1 || true
  rm -rf "${WORK}"
}
trap cleanup EXIT

T0="$(date +%s)"
echo "==> Inicio simulacro DR aislado ${TS}"
echo "backup=${BACKUP}"
echo "ca_image=${CA_IMG}"
echo "db_image=${DB_IMG}"

gpg --batch --yes --pinentry-mode loopback --passphrase-file "${PASSFILE}" \
  -o "${WORK}/backup.tar.gz" -d "${BACKUP}" >/dev/null 2>&1
tar -tzf "${WORK}/backup.tar.gz" > "${WORK}/list.txt"
for required in 'step/config/ca.json' 'step/secrets/intermediate_ca_key' 'step/secrets/password' 'stepca.dump'; do
  grep -qx "${required}" "${WORK}/list.txt" || { echo "ERROR: falta ${required} en el respaldo." >&2; exit 1; }
done
if grep -q 'step/secrets/root_ca_key' "${WORK}/list.txt"; then
  echo "ERROR: el respaldo contiene root_ca_key; no es operativo valido." >&2
  exit 1
fi
tar -C "${WORK}" -xzf "${WORK}/backup.tar.gz" step stepca.dump
chown -R 1000:1000 "${WORK}/step"

echo "==> Creando red y PostgreSQL temporal aislados"
docker network create --internal "${NET}" >/dev/null
docker run -d --name "${DB}" --network "${NET}" --network-alias gamea-step-db \
  --tmpfs /var/lib/postgresql/data \
  -e POSTGRES_USER=stepca -e POSTGRES_PASSWORD="${TMP_PW}" -e POSTGRES_DB=stepca \
  "${DB_IMG}" >/dev/null

READY=0
for _ in $(seq 1 45); do
  if docker exec "${DB}" psql -U stepca -d stepca -tAc 'SELECT 1' >/dev/null 2>&1; then
    sleep 2
    if docker exec "${DB}" psql -U stepca -d stepca -tAc 'SELECT 1' >/dev/null 2>&1; then READY=1; break; fi
  fi
  sleep 2
done
[[ "${READY}" -eq 1 ]] || { echo "ERROR: PostgreSQL temporal no respondio de forma estable." >&2; exit 1; }

docker cp "${WORK}/stepca.dump" "${DB}:/tmp/stepca.dump" >/dev/null
docker exec "${DB}" pg_restore -U stepca -d stepca --no-owner --no-privileges /tmp/stepca.dump >/dev/null
PROV="$(docker exec "${DB}" psql -U stepca -d stepca -tAc 'SELECT count(*) FROM provisioners;')"
POL="$(docker exec "${DB}" psql -U stepca -d stepca -tAc 'SELECT count(*) FROM authority_policies;' 2>/dev/null || echo n/a)"
echo "==> PostgreSQL restaurado: provisioners=${PROV} authority_policies=${POL}"

echo "==> Iniciando step-ca temporal desde el respaldo"
# La imagen base no usa ca-entrypoint.sh por defecto; se invoca como en el compose.
docker run -d --name "${CA}" --network "${NET}" --network-alias ssl.ca.elalto.gob.bo \
  --add-host ssl.ca.elalto.gob.bo:127.0.0.1 \
  -e STEPCA_DB_PASSWORD="${TMP_PW}" \
  -v "${WORK}/step:/home/step" \
  --entrypoint /bin/sh "${CA_IMG}" /usr/local/bin/ca-entrypoint.sh \
  step-ca --password-file /home/step/secrets/password /home/step/config/ca.json >/dev/null

HEALTH=0
for _ in $(seq 1 60); do
  if docker exec "${CA}" step ca health --ca-url https://ssl.ca.elalto.gob.bo:9000 \
      --root /home/step/certs/root_ca.crt >/dev/null 2>&1; then
    HEALTH=1
    break
  fi
  sleep 1
done
if [[ "${HEALTH}" -ne 1 ]]; then
  echo "ERROR: la CA temporal no respondio health." >&2
  docker logs --tail 30 "${CA}" 2>&1 | sed -E 's#postgresql://[^ ]+#postgresql://***#g' >&2 || true
  exit 1
fi
echo "==> CA temporal healthy"

DOMAIN="drill-${TS}.elalto.gob.bo"
if ! docker exec "${CA}" step ca certificate "${DOMAIN}" /tmp/drill.crt /tmp/drill.key \
    --ca-url https://ssl.ca.elalto.gob.bo:9000 \
    --root /home/step/certs/root_ca.crt \
    --provisioner clientes \
    --password-file /home/step/secrets/clientes-password >/dev/null 2>&1; then
  echo "ERROR: la CA temporal no pudo emitir un certificado de prueba." >&2
  exit 1
fi
docker cp "${CA}:/tmp/drill.crt" "${WORK}/drill.crt" >/dev/null
openssl verify -CAfile "${WORK}/step/certs/root_ca.crt" \
  -untrusted "${WORK}/step/certs/intermediate_ca.crt" "${WORK}/drill.crt" >/dev/null

T1="$(date +%s)"
MTIME="$(stat -c %Y "${BACKUP}")"
RTO=$((T1 - T0))
RPO=$((T0 - MTIME))
echo "RESULTADO: RTO=${RTO}s RPO=${RPO}s backup_mtime=$(date -u -d "@${MTIME}" +%FT%TZ) fin=$(date -u -d "@${T1}" +%FT%TZ) dominio_emitido=${DOMAIN}"
