#!/usr/bin/env bash
# Limpieza de restos de la puesta en marcha de Authelia (clase D).
#
# Restos objetivo:
#   /var/backups/gamea-pki/authelia-*   (copias puntuales anteriores al respaldo general)
#   /var/backups/gamea-pki/apply-*.log  (logs de ventanas fallidas)
#
# NUNCA toca los respaldos generales gamea-stepca-*.tar.gz.gpg ni su .sha256.
#
# Uso:
#   sudo bash auth/scripts/limpiar-restos.sh            # inventario + verificación (no borra)
#   sudo CONFIRM_CLEANUP=YES bash auth/scripts/limpiar-restos.sh --apply <ruta> [<ruta>...]
#
# --apply exige:
#   - CONFIRM_CLEANUP=YES (autorización expresa del responsable)
#   - rutas explícitas (sin comodines), una por una, impresas por el inventario
#   - que el respaldo general más reciente incluya Authelia (users.yml, db.sqlite3, secrets/)
#   - que cada ruta esté dentro de /var/backups/gamea-pki y sea:
#       * archivo regular authelia-* o apply-*.log, o
#       * directorio authelia-* (solo con --apply y confirmación)
#     Nunca sigue enlaces simbólicos.
#
# Procedimiento documentado: docs/17-pruebas-authelia.md §7.
set -euo pipefail

BACKUP_DIR="${BACKUP_DIR:-/var/backups/gamea-pki}"
PASS_FILE="${BACKUP_PASSPHRASE_FILE:-/root/.config/gamea-pki/backup.pass}"
APPLY=0
ARGS=()

die()  { printf '[FAIL] %s\n' "$*" >&2; exit 1; }
ok()   { printf '[OK]   %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }

usage() {
  sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'
}

for arg in "$@"; do
  case "${arg}" in
    --apply) APPLY=1 ;;
    -h|--help) usage; exit 0 ;;
    -*) die "Argumento no reconocido: ${arg}" ;;
    *) ARGS+=("${arg}") ;;
  esac
done

[[ "${EUID}" -eq 0 ]] || die "Ejecutar como root (sudo)."
[[ -d "${BACKUP_DIR}" ]] || die "No existe ${BACKUP_DIR}."
command -v gpg >/dev/null 2>&1 || die "Falta gpg."
command -v sha256sum >/dev/null 2>&1 || die "Falta sha256sum."

echo "== Inventario (solo lectura) =="
shopt -s nullglob
authelia_rests=("${BACKUP_DIR}"/authelia-*)
apply_logs=("${BACKUP_DIR}"/apply-*.log)
shopt -u nullglob

printf 'Respaldos generales:\n'
ls -lh "${BACKUP_DIR}"/gamea-stepca-*.tar.gz.gpg 2>/dev/null || echo '  (ninguno)'

printf 'Candidatos authelia-*:\n'
if [[ "${#authelia_rests[@]}" -eq 0 ]]; then
  echo '  (ninguno)'
else
  ls -ld "${authelia_rests[@]}"
fi

printf 'Candidatos apply-*.log:\n'
if [[ "${#apply_logs[@]}" -eq 0 ]]; then
  echo '  (ninguno)'
else
  ls -l "${apply_logs[@]}"
fi

echo
echo "== Verificación del respaldo general más reciente (B1) =="
LATEST=""
shopt -s nullglob
generals=("${BACKUP_DIR}"/gamea-stepca-*.tar.gz.gpg)
shopt -u nullglob
if [[ "${#generals[@]}" -eq 0 ]]; then
  die "No hay respaldo general gamea-stepca-*.tar.gz.gpg; no se puede autorizar limpieza."
fi
# Orden por mtime, más reciente primero.
LATEST="$(ls -1t "${generals[@]}" | head -n1)"
[[ -f "${LATEST}" ]] || die "No se pudo resolver el respaldo más reciente."

if [[ -f "${LATEST}.sha256" ]]; then
  (cd "${BACKUP_DIR}" && sha256sum -c "$(basename "${LATEST}.sha256")") \
    || die "Checksum del respaldo más reciente no coincide: ${LATEST}.sha256"
  ok "checksum verificado: $(basename "${LATEST}.sha256")"
else
  warn "no existe ${LATEST}.sha256; se continúa solo con la verificación de contenido"
fi

PASS_TMP=""
cleanup() {
  if [[ -n "${PASS_TMP}" && -f "${PASS_TMP}" ]]; then
    shred -u "${PASS_TMP}" 2>/dev/null || rm -f "${PASS_TMP}"
  fi
}
trap cleanup EXIT

if [[ -r "${PASS_FILE}" ]]; then
  GPG_ARGS=(--batch --yes --pinentry-mode loopback --passphrase-file "${PASS_FILE}")
elif [[ -t 0 ]]; then
  PASS_TMP="$(mktemp)"
  chmod 600 "${PASS_TMP}"
  read -rsp 'Passphrase del respaldo: ' PW
  echo
  printf '%s' "${PW}" > "${PASS_TMP}"
  unset PW
  GPG_ARGS=(--batch --yes --pinentry-mode loopback --passphrase-file "${PASS_TMP}")
else
  die "No se puede leer ${PASS_FILE} y no hay terminal para pedir la passphrase."
fi

LIST="$(mktemp)"
trap 'cleanup; [[ -n "${LIST:-}" ]] && rm -f "${LIST}"' EXIT
gpg "${GPG_ARGS[@]}" -d "${LATEST}" 2>/dev/null | tar -tzf - > "${LIST}" \
  || die "No se pudo descifrar/listar ${LATEST}."
for f in authelia/users.yml authelia/db.sqlite3 authelia/secrets/storage_encryption_key; do
  grep -qx "${f}" "${LIST}" || die "El respaldo más reciente no contiene ${f}."
done
ok "respaldo general más reciente contiene authelia/users.yml, db.sqlite3 y secrets/"
rm -f "${LIST}"
LIST=""

echo
if [[ "${APPLY}" -eq 0 ]]; then
  echo "Dry-run: no se borró nada. Para borrar, ejecutar como root con:"
  echo "  sudo CONFIRM_CLEANUP=YES bash $0 --apply <ruta-exacta> [...]"
  exit 0
fi

[[ "${CONFIRM_CLEANUP:-}" == "YES" ]] \
  || die "--apply requiere CONFIRM_CLEANUP=YES (autorización expresa, clase D)."
[[ "${#ARGS[@]}" -gt 0 ]] || die "--apply requiere al menos una ruta explícita del inventario."

# Validar todas las rutas antes de borrar cualquiera.
for p in "${ARGS[@]}"; do
  case "${p}" in
    *'*'*|*'?'*|*'['*|*']'*) die "No se admiten comodines en la ruta: ${p}" ;;
  esac
  [[ -e "${p}" ]] || die "No existe: ${p}"
  [[ -L "${p}" ]] && die "Es un enlace simbólico y no se borra: ${p}"
  [[ "$(readlink -f -- "$(dirname -- "${p}")")" == "$(readlink -f -- "${BACKUP_DIR}")" ]] \
    || die "Fuera de ${BACKUP_DIR}: ${p}"
  base="$(basename -- "${p}")"
  if [[ -d "${p}" ]]; then
    case "${base}" in
      authelia-*) ;;
      *) die "Solo se permiten directorios authelia-*: ${p}" ;;
    esac
  elif [[ -f "${p}" ]]; then
    case "${base}" in
      authelia-*|apply-*.log) ;;
      *) die "Nombre no permitido (solo authelia-* o apply-*.log): ${p}" ;;
    esac
  else
    die "No es archivo regular ni directorio: ${p}"
  fi
  [[ "${p}" != "${LATEST}"* ]] || die "Se rechaza tocar el respaldo general: ${p}"
done

ok "verificación previa completa; borrando ${#ARGS[@]} ruta(s) autorizada(s)"
for p in "${ARGS[@]}"; do
  if [[ -d "${p}" ]]; then
    rm -rv -- "${p}"
  else
    rm -v -- "${p}"
  fi
done
echo "Limpieza completada. No hay reversión: borrado definitivo."
