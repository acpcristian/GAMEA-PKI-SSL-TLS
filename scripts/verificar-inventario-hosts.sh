#!/usr/bin/env bash
# Verificación de solo lectura (Clase A) del inventario institucional de hosts.
# Comprueba DNS interno, conectividad TCP y certificado TLS servido por cada host.
#
# Uso:
#   bash scripts/verificar-inventario-hosts.sh [ruta/hosts-inventario.json]

set -uo pipefail

INVENTARIO="${1:-config/hosts-inventario.example.json}"
DNS_SERVER="${DNS_SERVER:-172.16.100.2}"
WARN_DAYS="${WARN_DAYS:-15}"

if [[ ! -f "${INVENTARIO}" ]]; then
  echo "ERROR: No existe el archivo de inventario: ${INVENTARIO}" >&2
  exit 1
fi

for cmd in python3 openssl timeout; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "ERROR: Falta el comando requerido: ${cmd}" >&2
    exit 1
  fi
done

OK=0
WARN=0
FAIL=0

while IFS=$'\t' read -r hid fqdn ip so servicio puerto entorno; do
  printf '\n== Host: %s (%s -> %s:%s | %s/%s | %s) ==\n' \
    "${hid}" "${fqdn}" "${ip}" "${puerto}" "${so}" "${servicio}" "${entorno}"

  if command -v dig >/dev/null 2>&1; then
    dns_ip="$(dig +short +time=3 +tries=1 @"${DNS_SERVER}" "${fqdn}" A 2>/dev/null | head -n1 || true)"
    if [[ "${dns_ip}" == "${ip}" ]]; then
      printf '[OK]   DNS %s -> %s\n' "${fqdn}" "${dns_ip}"
    elif [[ -n "${dns_ip}" ]]; then
      printf '[WARN] DNS %s -> %s (esperado %s)\n' "${fqdn}" "${dns_ip}" "${ip}"
      WARN=$((WARN + 1))
    else
      printf '[WARN] DNS sin respuesta para %s en %s\n' "${fqdn}" "${DNS_SERVER}"
      WARN=$((WARN + 1))
    fi
  fi

  if ! timeout 4 bash -c "</dev/tcp/${ip}/${puerto}" 2>/dev/null; then
    printf '[FAIL] TCP %s:%s sin conexión\n' "${ip}" "${puerto}"
    FAIL=$((FAIL + 1))
    continue
  fi
  printf '[OK]   TCP %s:%s accesible\n' "${ip}" "${puerto}"

  cert_info="$(echo | timeout 6 openssl s_client -servername "${fqdn}" -connect "${ip}:${puerto}" 2>/dev/null \
    | openssl x509 -noout -subject -enddate 2>/dev/null || true)"
  if [[ -z "${cert_info}" ]]; then
    printf '[FAIL] No se pudo leer certificado TLS en %s:%s\n' "${ip}" "${puerto}"
    FAIL=$((FAIL + 1))
    continue
  fi

  end_raw="$(printf '%s\n' "${cert_info}" | sed -n 's/^notAfter=//p')"
  end_epoch="$(date -d "${end_raw}" +%s 2>/dev/null || echo 0)"
  now_epoch="$(date +%s)"
  days_left=$(( (end_epoch - now_epoch) / 86400 ))

  if [[ "${end_epoch}" -eq 0 ]]; then
    printf '[WARN] Fecha de expiración no parseable: %s\n' "${end_raw}"
    WARN=$((WARN + 1))
  elif [[ "${days_left}" -le 0 ]]; then
    printf '[FAIL] Certificado EXPIRADO (%s, %s días)\n' "${end_raw}" "${days_left}"
    FAIL=$((FAIL + 1))
  elif [[ "${days_left}" -le "${WARN_DAYS}" ]]; then
    printf '[WARN] Certificado próximo a vencer (%s, %s días)\n' "${end_raw}" "${days_left}"
    WARN=$((WARN + 1))
  else
    printf '[OK]   Certificado vigente (%s, %s días restantes)\n' "${end_raw}" "${days_left}"
    OK=$((OK + 1))
  fi
done < <(python3 -c '
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for h in data.get("hosts", []):
    print("\t".join([
        str(h.get("id", "-")),
        str(h.get("fqdn", "")),
        str(h.get("ip", "")),
        str(h.get("so", "-")),
        str(h.get("servicio", "-")),
        str(h.get("puerto", 443)),
        str(h.get("entorno", "-")),
    ]))
' "${INVENTARIO}")

printf '\nResumen inventario hosts: OK=%d WARN=%d FAIL=%d\n' "${OK}" "${WARN}" "${FAIL}"
if [[ "${FAIL}" -gt 0 ]]; then
  exit 1
fi
