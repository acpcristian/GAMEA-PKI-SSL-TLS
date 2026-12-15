# App Administrativa GAMEA PKI

Panel de gestión de certificados protegido por Authelia (MFA obligatorio).

## Arquitectura

```
Navegador admin (MFA: contraseña + TOTP/WebAuthn)
       |
       | HTTPS 443
       v
Traefik (Coolify) -- middleware authelia@file --> Authelia (valida sesión 2FA)
       |
       | Inyecta Remote-User, Remote-Groups, Remote-Name, Remote-Email
       v
App Administrativa (Flask + Gunicorn)
       |
       | Proxy server-side con token provisioner admin
       v
step-ca API (9000)
```

## Características

- **RBAC**: Tres roles (pki-admins, pki-operators, pki-auditors) con permisos granulares
- **Auditoría**: Log JSON estructurado (quién, qué, cuándo, resultado, IP)
- **Proxy seguro**: Token de la CA NUNCA en el navegador; solo en secret Coolify
- **Rate limiting**: 100 req/min por IP
- **Health check**: `/healthz` para Traefik (sin autenticación)
- **Dashboard web**: Interfaz para listar, emitir, revocar, renovar certificados
- **API REST**: Para integración programática

## Permisos (RBAC)

| Permiso | pki-admins | pki-operators | pki-auditors |
|---|---|---|---|
| `certificates:read` | ✓ | ✓ | ✓ |
| `certificates:issue` | ✓ | ✓ | ✗ |
| `certificates:revoke` | ✓ | ✗ | ✗ |
| `certificates:renew` | ✓ | ✓ | ✗ |
| `audit:read` | ✓ | ✓ | ✓ |
| `users:manage` | ✓ | ✗ | ✗ |

Los grupos se definen en Authelia (`users.yml`) y se pasan via `Remote-Groups`.

## Despliegue

### Prerrequisitos

1. **Secret Coolify**: `admin_token` con el token del provisioner `admin` de step-ca
2. **Middleware Authelia**: `/data/coolify/proxy/dynamic/authelia.yml` instalado
3. **Traefik recargado**: `docker kill -s HUP coolify-proxy`
4. **Authelia corriendo**: `gamea-authelia` healthy

### Comandos

```bash
cd /root/gamea-pki

# Dry-run
sudo bash auth/scripts/desplegar-app-admin.sh

# Desplegar (requiere CONFIRM_DEPLOY=YES)
sudo CONFIRM_DEPLOY=YES bash auth/scripts/desplegar-app-admin.sh --apply

# Verificar
curl -k https://ssl.ca.elalto.gob.bo/admin/healthz
# Abrir https://ssl.ca.elalto.gob.bo/admin/ en navegador con sesión 2FA

# Retirar
sudo bash auth/scripts/desplegar-app-admin.sh --remove
```

### Variables de entorno

| Variable | Descripción | Default |
|---|---|---|
| `STEP_CA_URL` | URL de step-ca | `https://ssl.ca.elalto.gob.bo:9000` |
| `STEP_CA_ROOT_CA` | Certificado raíz para verificar TLS | `/home/step/certs/root_ca.crt` |
| `ADMIN_PROVISIONER` | Nombre del provisioner admin | `admin` |
| `ADMIN_TOKEN_FILE` | Archivo con token (secret Coolify) | `/run/secrets/admin_token` |
| `AUDIT_LOG_FILE` | Archivo de log de auditoría | `/data/audit.log` |
| `RATE_LIMIT` | Requests por minuto por IP | `100` |

## API Endpoints

| Método | Ruta | Permiso | Descripción |
|---|---|---|---|
| GET | `/healthz` | (público) | Health check |
| GET | `/` | `certificates:read` | Dashboard web |
| GET | `/api/certificates` | `certificates:read` | Listar certificados |
| GET | `/api/certificates/<serial>` | `certificates:read` | Detalle certificado |
| POST | `/api/certificates` | `certificates:issue` | Emitir certificado |
| POST | `/api/certificates/<serial>/revoke` | `certificates:revoke` | Revocar certificado |
| POST | `/api/certificates/<serial>/renew` | `certificates:renew` | Renovar certificado |
| GET | `/api/audit` | `audit:read` | Log de auditoría (con filtros) |

### Ejemplo: Emitir certificado

```bash
curl -k -X POST https://ssl.ca.elalto.gob.bo/admin/api/certificates \
  -H "Content-Type: application/json" \
  -d '{
    "sans": ["server1.elalto.gob.bo", "server2.elalto.gob.bo"],
    "not_after": "2027-12-31T23:59:59Z",
    "key_type": "ECDSA",
    "key_size": "P-256"
  }'
```

### Ejemplo: Consultar auditoría

```bash
curl -k "https://ssl.ca.elalto.gob.bo/admin/api/audit?limit=50&action=ISSUE_CERTIFICATE&success=true"
```

## Auditoría

Formato JSON Lines en `/data/audit.log`:

```json
{
  "timestamp": "2026-12-15T20:30:00.123456+00:00",
  "action": "ISSUE_CERTIFICATE",
  "resource": "certificates",
  "user": "cponce",
  "ip": "172.16.230.5",
  "success": true,
  "details": {
    "sans": ["server1.elalto.gob.bo"],
    "provisioner": "admin",
    "result": "success"
  }
}
```

## Seguridad

- **Sin token en navegador**: El token del provisioner `admin` vive solo en secret Coolify
- **Validación de entrada**: Sanitización de SANs, validación de fechas RFC3339
- **TLS a step-ca**: Verificación con certificado raíz
- **Usuario no root**: Contenedor corre como `appuser`
- **Read-only filesystem**: Sistema de archivos de solo lectura
- **No new privileges**: `security_opt: no-new-privileges:true`

## Rollback

```bash
# Detener app
docker compose -f auth/app-admin/docker-compose.yml down

# Verificar que /admin vuelve a dar 302/404
curl -k -I https://ssl.ca.elalto.gob.bo/admin/
```

## Logs

```bash
# Logs de la app
docker logs gamea-pki-admin

# Logs de auditoría
docker exec gamea-pki-admin cat /data/audit.log

# Logs de Traefik (verificar middleware)
docker logs coolify-proxy | grep authelia
```

## Pruebas de validación

1. **Sin sesión**: `GET /admin/` → `302` a `/auth/?rd=...`
2. **Con sesión 2FA**: `GET /admin/` → `200` dashboard con permisos
3. **Permisos**: Usuario en `pki-auditors` no ve botón "Emitir"
4. **Auditoría**: Cada acción genera entrada en `/data/audit.log`
5. **Rate limit**: >100 req/min → `429`
6. **step-ca down**: Respuesta `502` con error claro