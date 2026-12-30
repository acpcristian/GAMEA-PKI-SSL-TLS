#!/usr/bin/env bash
# Pruebas aisladas de scripts/exportar-respaldo.sh con archivos temporales.
# No requiere root, Docker, CA ni respaldos reales.
# Uso: bash scripts/test/test-exportar-respaldo.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXPORT="${SCRIPT_DIR}/../exportar-respaldo.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL: $1"; }

RC=0
OUT=""
run_export() {
  set +e
  OUT="$(bash "${EXPORT}" "$@" 2>&1)"
  RC=$?
  set -e
}

OLD_NAME="gamea-stepca-20260101-010101.tar.gz.gpg"
NEW_NAME="gamea-stepca-20260102-020202.tar.gz.gpg"
SRC="${WORK}/src"
mkdir -p "${SRC}"
printf 'old-backup\n' > "${SRC}/${OLD_NAME}"
printf 'new-backup\n' > "${SRC}/${NEW_NAME}"
touch -t 202601010101 "${SRC}/${OLD_NAME}"
touch -t 202601020202 "${SRC}/${NEW_NAME}"
(
  cd "${SRC}"
  sha256sum "${OLD_NAME}" > "${OLD_NAME}.sha256"
  sha256sum "${NEW_NAME}" > "${NEW_NAME}.sha256"
)

OWNER="$(id -un)"

echo "== exportación del respaldo más reciente =="
DEST1="${WORK}/out1"
run_export --source-dir "${SRC}" --dest-dir "${DEST1}" --owner "${OWNER}"
if [[ ${RC} -eq 0 && "${OUT}" == *"EXPORT_OK"* ]]; then
  pass "exportación exitosa devuelve 0 y EXPORT_OK"
else
  fail "exportación exitosa (rc=${RC}): ${OUT}"
fi
if [[ -f "${DEST1}/${NEW_NAME}" && -f "${DEST1}/${NEW_NAME}.sha256" ]]; then
  pass "copia el respaldo más reciente y su .sha256"
else
  fail "no copió los archivos esperados"
fi
if [[ ! -e "${DEST1}/${OLD_NAME}" ]]; then
  pass "no copia respaldos más antiguos"
else
  fail "copió un respaldo antiguo no solicitado"
fi
EXPECTED="$(awk 'NF {print $1; exit}' "${SRC}/${NEW_NAME}.sha256" | tr 'A-F' 'a-f')"
if [[ -f "${DEST1}/${NEW_NAME}" ]]; then
  ACTUAL="$(sha256sum "${DEST1}/${NEW_NAME}" | awk '{print $1}')"
  if [[ "${EXPECTED}" == "${ACTUAL}" && "${OUT}" == *"sha256=${EXPECTED}"* ]]; then
    pass "hash de la copia coincide"
  else
    fail "hash de la copia no coincide"
  fi
else
  fail "no existe la copia para verificar hash"
fi
if [[ "${OSTYPE:-}" == msys* || "${OSTYPE:-}" == cygwin* ]]; then
  if [[ -f "${DEST1}/${NEW_NAME}" ]]; then
    pass "archivo exportado presente (modo no verificable en Windows)"
  else
    fail "no existe el archivo exportado"
  fi
else
  if [[ -f "${DEST1}/${NEW_NAME}" ]]; then
    MODE="$(stat -c '%a' "${DEST1}/${NEW_NAME}")"
    if [[ "${MODE}" == "600" ]]; then
      pass "archivo exportado con modo 600"
    else
      fail "modo inesperado: ${MODE}"
    fi
  else
    fail "no existe el archivo exportado para verificar modo"
  fi
fi

echo "== selección explícita de respaldo antiguo =="
DEST2="${WORK}/out2"
run_export --source-dir "${SRC}" --dest-dir "${DEST2}" --owner "${OWNER}" --file "${OLD_NAME}"
if [[ ${RC} -eq 0 && -f "${DEST2}/${OLD_NAME}" && ! -e "${DEST2}/${NEW_NAME}" ]]; then
  pass "--file selecciona el respaldo indicado"
else
  fail "--file no seleccionó el respaldo indicado (rc=${RC}): ${OUT}"
fi

echo "== dry-run no crea destino =="
DEST3="${WORK}/out3"
run_export --source-dir "${SRC}" --dest-dir "${DEST3}" --owner "${OWNER}" --dry-run
if [[ ${RC} -eq 0 && "${OUT}" == *"DRY_RUN_OK"* && ! -e "${DEST3}" ]]; then
  pass "--dry-run verifica y no crea destino"
else
  fail "--dry-run inesperado (rc=${RC}): ${OUT}"
fi

echo "== hash de origen incorrecto =="
BAD="${WORK}/bad"
mkdir -p "${BAD}"
cp "${SRC}/${NEW_NAME}" "${BAD}/${NEW_NAME}"
printf '%064d  %s\n' 0 "${NEW_NAME}" > "${BAD}/${NEW_NAME}.sha256"
DEST_BAD="${WORK}/outbad"
run_export --source-dir "${BAD}" --dest-dir "${DEST_BAD}" --owner "${OWNER}"
if [[ ${RC} -ne 0 && "${OUT}" == *"no coincide"* && ! -e "${DEST_BAD}" ]]; then
  pass "rechaza hash incorrecto sin crear destino"
else
  fail "no rechazó hash incorrecto (rc=${RC}): ${OUT}"
fi

echo "== falta .sha256 =="
NOSHA="${WORK}/nosha"
mkdir -p "${NOSHA}"
cp "${SRC}/${NEW_NAME}" "${NOSHA}/${NEW_NAME}"
run_export --source-dir "${NOSHA}" --dest-dir "${WORK}/outnosha" --owner "${OWNER}"
if [[ ${RC} -ne 0 && "${OUT}" == *".sha256"* ]]; then
  pass "rechaza respaldo sin .sha256"
else
  fail "no rechazó respaldo sin .sha256 (rc=${RC}): ${OUT}"
fi

echo "== nombre con traversal =="
run_export --source-dir "${SRC}" --dest-dir "${WORK}/outtraversal" --owner "${OWNER}" \
  --file "../${NEW_NAME}"
if [[ ${RC} -ne 0 && "${OUT}" == *"no permitido"* ]]; then
  pass "rechaza nombre con traversal"
else
  fail "no rechazó nombre con traversal (rc=${RC}): ${OUT}"
fi

echo "== propietario inexistente =="
run_export --source-dir "${SRC}" --dest-dir "${WORK}/outowner" --owner "usuario-inexistente-gamea-test"
if [[ ${RC} -ne 0 && "${OUT}" == *"propietario no existe"* ]]; then
  pass "rechaza propietario inexistente"
else
  fail "no rechazó propietario inexistente (rc=${RC}): ${OUT}"
fi

echo "== ayuda =="
run_export --help
if [[ ${RC} -eq 0 && "${OUT}" == *"--source-dir"* ]]; then
  pass "--help devuelve 0"
else
  fail "--help inesperado (rc=${RC})"
fi

echo
echo "Resultado: PASS=${PASS} FAIL=${FAIL}"
[[ ${FAIL} -eq 0 ]]
