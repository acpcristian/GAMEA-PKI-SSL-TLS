#!/bin/sh
set -eu

CA_JSON="/home/step/config/ca.json"

configure_postgres() {
  if [ -z "${STEPCA_DB_PASSWORD:-}" ]; then
    echo "ADVERTENCIA: STEPCA_DB_PASSWORD no esta definida; se mantiene configuracion actual de DB."
    return 0
  fi

  if [ ! -f "${CA_JSON}" ]; then
    return 0
  fi

  cp "${CA_JSON}" "${CA_JSON}.bak"
  DSN="postgresql://stepca:${STEPCA_DB_PASSWORD}@gamea-step-db:5432/stepca?sslmode=disable"

  awk -v dsn="${DSN}" '
    BEGIN { in_db = 0 }
    /"db"[[:space:]]*:[[:space:]]*\{/ {
      print "\t\"db\": {"
      print "\t\t\"type\": \"postgresql\","
      print "\t\t\"dataSource\": \"" dsn "\""
      print "\t},"
      in_db = 1
      next
    }
    in_db == 1 {
      if ($0 ~ /\},?[[:space:]]*$/) {
        in_db = 0
      }
      next
    }
    { print }
  ' "${CA_JSON}.bak" > "${CA_JSON}"

  echo "Configuracion PostgreSQL aplicada en ${CA_JSON}."
}

# Si ya existe ca.json, asegurar configuracion PostgreSQL antes de iniciar
if [ -f "${CA_JSON}" ]; then
  configure_postgres
  exec /entrypoint.sh "$@"
fi

# Si es primer arranque, inicializar primero y luego migrar ca.json a PostgreSQL
if [ ! -f "${CA_JSON}" ] && [ -n "${STEPCA_DB_PASSWORD:-}" ]; then
  /entrypoint.sh "$@" &
  PID=$!
  i=0
  while [ ! -f "${CA_JSON}" ] && [ $i -lt 30 ]; do
    sleep 1
    i=$((i + 1))
  done
  kill "${PID}" 2>/dev/null || true
  wait "${PID}" 2>/dev/null || true
  configure_postgres
fi

exec /entrypoint.sh "$@"
