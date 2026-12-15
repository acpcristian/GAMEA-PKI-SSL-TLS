#!/usr/bin/env bash
# Despliega la app administrativa GAMEA PKI.
#
# Requisitos:
# - Secret Coolify 'admin_token' creado con el token del provisioner admin
# - Middleware Authelia instalado en /data/coolify/proxy/dynamic/authelia.yml
# - Traefik recargado
# - Ventana de mantenimiento autorizada (clase C)
#
# Uso:
#   sudo bash auth/scripts/desplegar-app-admin.sh           # dry-run
#   sudo CONFIRM_DEPLOY=YES bash auth/scripts/desplegar-app-admin.sh --apply
#   sudo bash auth/scripts/desplegar-app-admin.sh --remove  # retirar

set -uo pipefail

COMPOSE_FILE="/root/gamea-pki/auth/app-admin/docker-compose.yml"
BACKUP_DIR="/var/backups/gamea-pki/app-admin-$(date -u +%Y%m%dT%H%M%SZ)"

section() { printf '\n== %s ==\n' "$*"; }
ok() { printf '[OK]   %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*"; exit 1; }

have() { command -v "$1" >/dev/null 2>&1; }

check_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        fail "Ejecutar como root"
    fi
}

check_prereqs() {
    section "Verificando prerrequisitos"

    # Docker compose
    if ! have docker; then
        fail "Docker no disponible"
    fi
    if ! docker compose version >/dev/null 2>&1; then
        fail "docker compose no disponible"
    fi
    ok "Docker compose disponible"

    # Archivo compose
    if [[ ! -f "${COMPOSE_FILE}" ]]; then
        fail "No existe ${COMPOSE_FILE}"
    fi
    ok "Compose file existe"

    # Middleware Authelia
    if [[ ! -f /data/coolify/proxy/dynamic/authelia.yml ]]; then
        fail "Middleware Authelia no instalado en /data/coolify/proxy/dynamic/authelia.yml"
    fi
    if ! grep -q 'authelia@file' /data/coolify/proxy/dynamic/authelia.yml; then
        warn "Middleware puede no tener 'authelia@file'"
    fi
    ok "Middleware Authelia presente"

    # Secret Coolify (verificar que existe en Docker)
    if ! docker secret ls --format '{{.Name}}' | grep -q '^admin_token$'; then
        warn "Secret 'admin_token' no encontrado en Docker; créalo en Coolify antes de --apply"
    else
        ok "Secret 'admin_token' existe"
    fi

    # Authelia corriendo
    if ! docker ps --filter "name=gamea-authelia" --format '{{.Status}}' | grep -q "Up"; then
        warn "Authelia no está corriendo"
    else
        ok "Authelia corriendo"
    fi

    # Traefik/Coolify proxy
    if ! docker ps --filter "name=coolify-proxy" --format '{{.Status}}' | grep -q "Up"; then
        warn "coolify-proxy no está corriendo"
    else
        ok "coolify-proxy corriendo"
    fi
}

dry_run() {
    section "DRY-RUN: Plan de despliegue"
    echo "1. Validar compose: docker compose -f ${COMPOSE_FILE} config"
    echo "2. Construir imagen: docker compose -f ${COMPOSE_FILE} build"
    echo "3. Desplegar: docker compose -f ${COMPOSE_FILE} up -d"
    echo "4. Verificar healthz: curl -k https://ssl.ca.elalto.gob.bo/admin/healthz"
    echo "5. Verificar dashboard: curl -k https://ssl.ca.elalto.gob.bo/admin/"
    echo ""
    echo "Rollback: docker compose -f ${COMPOSE_FILE} down"
}

apply() {
    section "Aplicando despliegue"

    # Validar compose
    ok "Validando compose..."
    docker compose -f "${COMPOSE_FILE}" config >/dev/null || fail "Compose inválido"

    # Construir
    ok "Construyendo imagen..."
    docker compose -f "${COMPOSE_FILE}" build || fail "Build falló"

    # Desplegar
    ok "Desplegando contenedor..."
    docker compose -f "${COMPOSE_FILE}" up -d || fail "Up falló"

    # Esperar health
    ok "Esperando health check..."
    for i in {1..30}; do
        if curl -k -sS -o /dev/null -w '%{http_code}' https://ssl.ca.elalto.gob.bo/admin/healthz 2>/dev/null | grep -q '^200$'; then
            ok "Health check OK"
            break
        fi
        sleep 2
        if [[ $i -eq 30 ]]; then
            fail "Health check timeout"
        fi
    done

    # Verificar dashboard (debe dar 302 sin sesión, 200 con sesión)
    code=$(curl -k -sS -o /dev/null -w '%{http_code}' https://ssl.ca.elalto.gob.bo/admin/ 2>/dev/null || echo "000")
    if [[ "${code}" == "302" || "${code}" == "200" ]]; then
        ok "Dashboard responde (${code})"
    else
        warn "Dashboard código inesperado: ${code}"
    fi

    ok "Despliegue completado"
}

remove() {
    section "Retirando app administrativa"
    docker compose -f "${COMPOSE_FILE}" down || fail "Down falló"
    ok "App retirada"
}

# =============================================================================
# Main
# =============================================================================

ACTION="${1:-dry-run}"

check_root
check_prereqs

case "${ACTION}" in
    --apply)
        if [[ "${CONFIRM_DEPLOY:-}" != "YES" ]]; then
            fail "Requiere CONFIRM_DEPLOY=YES"
        fi
        apply
        ;;
    --remove)
        remove
        ;;
    *)
        dry_run
        ;;
esac