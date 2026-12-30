#!/usr/bin/env bash
# Exporta a un directorio de tránsito el respaldo cifrado más reciente de
# GAMEA PKI, junto con su .sha256, verificando el hash antes y después de copiar.
# Pensado para ejecutarse con sudo durante una ventana autorizada; no descifra
# el respaldo ni toca la CA. El directorio de destino debe limpiarse al finalizar.
#
# Uso:
#   sudo bash scripts/exportar-respaldo.sh \
#     --dest-dir /home/cponce/export-respaldo --owner cponce
#
# Opciones:
#   --source-dir DIR  Directorio de respaldos (por defecto /var/backups/gamea-pki)
#   --dest-dir DIR    Directorio de exportación (por defecto /home/cponce/export-respaldo)
#   --owner USUARIO   Propietario del directorio/archivos (por defecto SUDO_USER o usuario actual)
#   --file ARCHIVO    Respaldo concreto (por defecto el más reciente)
#   --dry-run         Solo selecciona y verifica el respaldo de origen
set -euo pipefail
umask 077

SOURCE_DIR="${BACKUP_DIR:-/var/backups/gamea-pki}"
DEST_DIR="/home/cponce/export-respaldo"
DEFAULT_OWNER="${SUDO_USER:-$(id -un)}"
OWNER="${DEFAULT_OWNER}"
FILE_NAME=""
DRY_RUN=0

usage() {
  cat <<'EOF'
Uso: sudo bash scripts/exportar-respaldo.sh [OPCIONES]

Opciones:
  --source-dir DIR  Directorio de respaldos (por defecto /var/backups/gamea-pki)
  --dest-dir DIR    Directorio de exportación (por defecto /home/cponce/export-respaldo)
  --owner USUARIO   Propietario del directorio/archivos (por defecto SUDO_USER o usuario actual)
  --file ARCHIVO    Respaldo concreto (por defecto el más reciente)
  --dry-run         Solo selecciona y verifica el respaldo de origen
  -h, --help        Muestra esta ayuda
EOF
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source-dir)
      [[ $# -ge 2 && -n "$2" ]] || die "falta valor para --source-dir"
      SOURCE_DIR="$2"
      shift 2
      ;;
    --dest-dir)
      [[ $# -ge 2 && -n "$2" ]] || die "falta valor para --dest-dir"
      DEST_DIR="$2"
      shift 2
      ;;
    --owner)
      [[ $# -ge 2 && -n "$2" ]] || die "falta valor para --owner"
      OWNER="$2"
      shift 2
      ;;
    --file)
      [[ $# -ge 2 && -n "$2" ]] || die "falta valor para --file"
      FILE_NAME="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      die "opción no reconocida: $1"
      ;;
  esac
done

command -v sha256sum >/dev/null 2>&1 || die "se requiere sha256sum"
command -v cp >/dev/null 2>&1 || die "se requiere cp"
command -v chmod >/dev/null 2>&1 || die "se requiere chmod"
command -v id >/dev/null 2>&1 || die "se requiere id"
if [[ "$(id -u)" -eq 0 ]]; then
  command -v chown >/dev/null 2>&1 || die "se requiere chown"
fi

[[ -d "$SOURCE_DIR" ]] || die "no existe el directorio de respaldos: $SOURCE_DIR"
id -u "$OWNER" >/dev/null 2>&1 || die "el propietario no existe: $OWNER"
OWNER_GID="$(id -g "$OWNER")"
[[ "$OWNER_GID" =~ ^[0-9]+$ ]] || die "no se pudo resolver el GID de $OWNER"
IS_ROOT=0
if [[ "$(id -u)" -eq 0 ]]; then
  IS_ROOT=1
elif [[ "$OWNER" != "$(id -un)" ]]; then
  die "se requiere root para copiar con el propietario $OWNER"
fi

if [[ -z "$FILE_NAME" ]]; then
  latest=""
  for f in "$SOURCE_DIR"/gamea-stepca-*.tar.gz.gpg; do
    [[ -f "$f" ]] || continue
    if [[ -z "$latest" || "$f" -nt "$latest" ]]; then
      latest="$f"
    fi
  done
  [[ -n "$latest" ]] || die "no hay respaldos gamea-stepca-*.tar.gz.gpg en $SOURCE_DIR"
  FILE_NAME="$(basename "$latest")"
fi

if [[ "$FILE_NAME" == */* || "$FILE_NAME" == *\\* ]] || \
   [[ ! "$FILE_NAME" =~ ^gamea-stepca-[0-9]{8}-[0-9]{6}\.tar\.gz\.gpg$ ]]; then
  die "nombre de respaldo no permitido: $FILE_NAME"
fi

SRC="${SOURCE_DIR}/${FILE_NAME}"
SHA_SRC="${SRC}.sha256"
[[ -f "$SRC" && -s "$SRC" ]] || die "no existe o está vacío el respaldo: $SRC"
[[ -f "$SHA_SRC" && -s "$SHA_SRC" ]] || die "falta el archivo .sha256: $SHA_SRC"

EXPECTED="$(awk 'NF {print $1; exit}' "$SHA_SRC" | tr 'A-F' 'a-f')"
[[ "$EXPECTED" =~ ^[0-9a-f]{64}$ ]] || die "hash inválido en $SHA_SRC"
ACTUAL="$(sha256sum "$SRC" | awk '{print $1}')"
[[ "$ACTUAL" == "$EXPECTED" ]] || die "el hash del respaldo no coincide con su .sha256"

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "DRY_RUN_OK"
  echo "backup=$SRC"
  echo "sha256=$EXPECTED"
  exit 0
fi

[[ "$DEST_DIR" != "/" ]] || die "destino no permitido: /"
[[ ! -L "$DEST_DIR" ]] || die "el directorio de destino no puede ser un enlace simbólico"
if [[ ! -e "$DEST_DIR" ]]; then
  mkdir -p -- "$DEST_DIR"
  chmod 700 -- "$DEST_DIR"
  if [[ "$IS_ROOT" -eq 1 ]]; then
    chown -- "$OWNER:$OWNER_GID" -- "$DEST_DIR"
  fi
elif [[ ! -d "$DEST_DIR" ]]; then
  die "el destino existe y no es un directorio: $DEST_DIR"
elif [[ ! -w "$DEST_DIR" ]]; then
  die "el directorio de destino no es escribible: $DEST_DIR"
fi

DST="${DEST_DIR}/${FILE_NAME}"
DST_SHA="${DST}.sha256"
[[ ! -L "$DST" && ! -L "$DST_SHA" ]] || die "el destino contiene un enlace simbólico"
TMP_DST=""
TMP_SHA=""
cleanup() {
  [[ -z "$TMP_DST" ]] || rm -f -- "$TMP_DST"
  [[ -z "$TMP_SHA" ]] || rm -f -- "$TMP_SHA"
}
trap cleanup EXIT

TMP_DST="$(mktemp "${DEST_DIR}/.${FILE_NAME}.tmp.XXXXXX")"
TMP_SHA="$(mktemp "${DEST_DIR}/.${FILE_NAME}.sha256.tmp.XXXXXX")"
cp -- "$SRC" "$TMP_DST"
cp -- "$SHA_SRC" "$TMP_SHA"
chmod 600 -- "$TMP_DST" "$TMP_SHA"
if [[ "$IS_ROOT" -eq 1 ]]; then
  chown -- "$OWNER:$OWNER_GID" -- "$TMP_DST" "$TMP_SHA"
fi

ACTUAL_DST="$(sha256sum "$TMP_DST" | awk '{print $1}')"
[[ "$ACTUAL_DST" == "$EXPECTED" ]] || die "el hash de la copia temporal no coincide"

mv -f -- "$TMP_DST" "$DST"
TMP_DST=""
mv -f -- "$TMP_SHA" "$DST_SHA"
TMP_SHA=""

echo "EXPORT_OK"
echo "backup=$DST"
echo "checksum=$DST_SHA"
echo "sha256=$EXPECTED"
echo "owner=${OWNER}:${OWNER_GID}"
