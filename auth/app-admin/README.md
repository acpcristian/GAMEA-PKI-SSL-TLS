# App Administrativa GAMEA PKI — Panel v3 (solicitudes y hosts locales)

Panel de consulta, auditoría, solicitudes y gestión de hosts protegido por
Authelia (MFA obligatorio). **No emite, renueva ni revoca certificados y no
contiene secretos ni credenciales de step-ca.** La emisión sigue siendo por CLI
con aprobación humana (`docs/05-provisioners.md`); las solicitudes aprobadas
generan el comando `step ca certificate` para ejecución controlada.

> **Actualización 2026-12-27 (`docs/30`):** desplegado el bloque 2.3 (flujo
> Solicitudes con CSRF/Origin, RBAC y aprobación separada) y el bloque 5.3
> (pestaña Hosts con inventario local). Los datos nuevos viven en el volumen
> `pki-admin-data` (`/data/hosts-inventario.json`, `/data/admin-requests.db`,
> `/data/.csrf_key`). La emisión/revocación directa sigue fuera del panel.

> **Actualización 2026-12-27 (`docs/31`, opción A):** clasificación explícita
> de certificados de prueba/diagnóstico y exclusión de alertas, resumen e
> inventario visible. La clasificación auditada viaja en la imagen
> (`/app/cert-meta.default.json`) y puede ampliarse mediante
> `/data/cert-meta.json`; no modifica PostgreSQL, CRL ni la CA.

> **Actualización 2026-12-27 (`docs/32`):** el resumen y el inventario agrupan
> visualmente los certificados por dominio: una fila por dominio y las
> emisiones se conservan en un detalle desplegable (`Ver N emisiones`). La API
> mantiene una entrada por emisión y no se modificaron PostgreSQL, CRL ni CA.

> **Actualización 2026-12-30 (repositorio; pendiente desplegar en `srv-sslpanel`):**
> el formulario y `POST /admin/api/requests` aceptan un `csr` PEM opcional
> (máximo 16 KiB, validado con `cryptography` y guardado en SQLite). La
> migración añade la columna `csr` a bases existentes. El CSR solo se registra
> para revisión manual: el panel sigue sin firmar ni emitir certificados.

> Reescrita el 2026-12-15 tras la auditoría del primer borrador (clase B):
> se eliminaron el token estático, los endpoints inexistentes en step-ca
> (`/1.0/certificates`), el `verify=False` de respaldo y el secret de Swarm.
> Detalle en `docs/16-auth-mfa.md` §14.4.

## Arquitectura

```
Navegador admin (MFA: contraseña + TOTP)
       |
       | HTTPS 443
       v
Traefik (Coolify) -- middleware authelia@file --> Authelia (valida sesión 2FA)
       |
       | authResponseHeaders: Remote-User, Remote-Groups, Remote-Name, Remote-Email
       v
gamea-pki-admin (gunicorn + Flask, v3, sin credenciales de step-ca)
       |
       | GET con TLS verificado contra /etc/gamea-pki/root_ca.crt (0644, solo lectura)
       v
step-ca :9000 (endpoints públicos: /health, /1.0/version, /1.0/roots, /1.0/crl, /1.0/provisioners)
```

## Seguridad

- **Sin credenciales**: no hay token ni clave de provisioner en el contenedor;
  no puede firmar ni revocar.
- **TLS obligatorio y falla cerrado**: `CA_URL` debe ser `https://`; la app no
  arranca si falta la raíz montada. Nunca usa `verify=False`.
- **Identidad**: solo cabeceras `Remote-*` que Traefik inyecta desde Authelia.
  El panel no lee cookies. Si el middleware no está aplicado, el despliegue se
  retira automáticamente (verificación externa `302/401`).
- **Escritura acotada**: con `ENABLE_WRITE_ACTIONS=true` solo se permiten
  `POST`/`DELETE` en `/admin/api/requests...` y `/admin/api/hosts...`; el resto
  de métodos de escritura bajo `/admin` responde `405 read_only_panel`.
  Toda escritura exige `Origin`/`Referer` del portal, `X-CSRF-Token` derivado
  del usuario y permiso RBAC; se audita `CSRF_BLOCKED` cuando falla.
- **Aprobación separada**: `ALLOW_SELF_APPROVAL=false` bloquea que el solicitante
  apruebe su propia solicitud (`403 self_approval_forbidden`).
- **Persistencia local**: hosts en `/data/hosts-inventario.json` (si falta usa
  `/app/hosts-inventario.default.json`), solicitudes en SQLite
  `/data/admin-requests.db` y clave CSRF en `/data/.csrf_key` (`0600`).
- **Respuestas de la CA acotadas**: timeout, tope de tamaño (256 KiB) y sin
  reenviar cuerpos de error del upstream (solo estado y código corto).
- **Cabeceras**: CSP con nonce por petición, `X-Frame-Options: DENY`,
  `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`,
  `Cache-Control: no-store`, HSTS. La plantilla no usa recursos externos ni
  estilos inline.
- **Contenedor**: usuario no root (uid 10001), `read_only`, `cap_drop: ALL`,
  `no-new-privileges`, sin puertos publicados, red `coolify` únicamente.
- **Rate limit**: 60 req/min por IP real (`X-Forwarded-For` con `ProxyFix`,
  un salto de confianza: ignora valores inyectados a la izquierda).
- **Auditoría**: JSONL en `/data/audit.log` (volumen `pki-admin-data`) con
  rotación a 5 MiB y 5 archivos anteriores (`.1` a `.5`, ~30 MiB en total);
  la consulta y la exportación los incluyen todos. Al superar ese tope se
  descarta el más antiguo: exportar antes si se necesita más historial. Cada entrada registra `user`,
  `name`, `email`, `groups` e `ip` tomados de las cabeceras `Remote-*` que
  inyecta Traefik/Authelia; así el primer acceso autenticado deja evidencia de
  las cuatro cabeceras (cierre de A17 sin consultar el navegador dos veces).

## Permisos (RBAC)

| Permiso | pki-admins | pki-operators | pki-auditors |
|---|---|---|---|
| `ca:read` (health, version, roots, CRL) | ✓ | ✓ | ✓ |
| `provisioners:read` (lista de provisioners) | ✓ | ✗ | ✗ |
| `audit:read` (log local y exportación) | ✓ | ✓ | ✓ |
| `inventory:read` / `system:read` | ✓ | ✓ | ✓ |
| `hosts:read` | ✓ | ✓ | ✓ |
| `hosts:write` (alta/edición/baja de hosts) | ✓ | ✓ | ✗ |
| `requests:read` | ✓ | ✓ | ✓ |
| `requests:create` (registrar solicitud) | ✓ | ✓ | ✗ |
| `requests:approve` (aprobar/rechazar) | ✓ | ✗ | ✗ |

Los grupos se definen en Authelia (`users.yml`) y llegan en `Remote-Groups`.
Un usuario autenticado sin grupo reconocido recibe `403`.

## Endpoints

| Método | Ruta | Permiso | Descripción |
|---|---|---|---|
| GET | `/admin/healthz` | (interno) | Health check de Docker; sin datos sensibles |
| GET | `/admin/readyz` | (interno) | Comprueba la CA desde el contenedor; `503` si no responde |
| GET | `/admin/` | autenticado | Dashboard web |
| GET | `/admin/api/me` | autenticado | Identidad, grupos y permisos efectivos |
| GET | `/admin/api/ca/health` | `ca:read` | Proxy a `GET /health` de la CA |
| GET | `/admin/api/ca/version` | `ca:read` | Proxy a `GET /1.0/version` |
| GET | `/admin/api/ca/roots` | `ca:read` | Proxy a `GET /1.0/roots` |
| GET | `/admin/api/ca/crl` | `ca:read` | Proxy a `GET /1.0/crl`; si la CA no tiene CRL habilitada (`404`), devuelve `200 {ok:true, enabled:false, ...}` |
| GET | `/admin/api/ca/provisioners` | `provisioners:read` | Proxy a `GET /1.0/provisioners` |
| GET | `/admin/api/audit` | `audit:read` | Log del panel (`limit` 1-200, `offset`, `user`, `action`, `success`, `since`) |
| GET | `/admin/api/audit/export` | `audit:read` | Exportación CSV/JSON del log |
| GET | `/admin/api/system/health` | `system:read` | Salud de CA/PostgreSQL/portal/Traefik, monitor, timers y alertas de inventario (solo `production`; informa `excluded_test`) |
| GET | `/admin/api/inventory` | `inventory:read` | Inventario real paginado (`limit`, `offset`, `q`, `status`); `classification=production\|test\|all` (por defecto `production`) |
| GET | `/admin/api/hosts` | `hosts:read` | Inventario de hosts enriquecido con certificado del inventario PKI (excluye clasificados `test`) |
| POST | `/admin/api/hosts` | `hosts:write` | Alta/actualización de host; exige `Origin`/`Referer` + `X-CSRF-Token` |
| DELETE | `/admin/api/hosts/<id>` | `hosts:write` | Baja de host; exige `Origin`/`Referer` + `X-CSRF-Token` |
| GET | `/admin/api/requests` | `requests:read` | Solicitudes (`status=pending\|approved\|rejected`) |
| POST | `/admin/api/requests` | `requests:create` | Registrar solicitud para FQDN/SAN de `elalto.gob.bo` o `gamea.gob.bo`, con `csr` PEM opcional (máx. 16 KiB); exige CSRF/Origin |
| POST | `/admin/api/requests/<id>/approve` | `requests:approve` | Aprobar solicitud pendiente; bloquea autoaprobación y genera comando `step` |
| POST | `/admin/api/requests/<id>/reject` | `requests:approve` | Rechazar solicitud pendiente con motivo obligatorio; exige CSRF/Origin |

Todas las respuestas de API son `{ "ok": true|false, ... }`. Si la CA deniega
un endpoint público (`401/403`), se devuelve `502` con
`error: ca_requires_auth`; otros fallos usan `error: ca_error`. El cuerpo del
error upstream no se reenvía.

Excepción informativa: si `GET /1.0/crl` responde `404` porque la CRL no está
habilitada en `ca.json`, el panel devuelve `200` con
`{"ok":true,"enabled":false,"upstream_status":404,"message":"CRL no habilitada
en step-ca"}`. No es una caída de la CA y no se muestra como error rojo.

### Umbral de vencimiento

- Los certificados productivos se clasifican como `expiring` con severidad
  `warning` cuando `days_left <= EXPIRY_WARN_DAYS` (por defecto **15 días**) y
  con severidad `critical` cuando `days_left <= EXPIRY_CRIT_DAYS` (por defecto
  **7 días**). Antes de esos umbrales quedan `active`.
- El umbral de aviso se alinea con la renovación del portal (`<= 15 días`) y
  evita que un certificado nuevo de 30 días aparezca como `expiring` desde su
  emisión. Los umbrales efectivos se exponen en `inventory.thresholds` de
  `/admin/api/system/health` y `/admin/api/inventory`, y la plantilla usa el
  valor de aviso para las etiquetas y la barra de avance.
- El monitor (`scripts/monitor-salud.sh`) y las verificaciones de hosts y
  preflight usan el mismo aviso a 15 días y el crítico a 7 días.

### Clasificación de inventario (prueba/diagnóstico)

- La imagen incluye `cert-meta.default.json`, catálogo auditado de los 33
  certificados históricos de prueba/diagnóstico de la CA, con clave por serial
  y `"classification": "test"`. El serial del certificado productivo
  `ssl.ca.elalto.gob.bo` (`298036346518290325296776895091163522316`) no está
  incluido.
- Si existe `/data/cert-meta.json` (`INVENTORY_META_FILE`), sus entradas se
  fusionan por clave y campo sobre el catálogo incluido. Sirve para metadatos
  institucionales y clasificaciones futuras sin reconstruir la imagen.
- Se reconoce como prueba/diagnóstico el metadato con `"classification"` igual
  a `test`, `prueba`, `diagnostic` o `diagnostico` (sin distinguir mayúsculas),
  o con `"test": true`. Cualquier otro valor queda como `production`. Cada
  elemento de inventario expone `classification` (`production` o `test`).
- Los elementos `test` se excluyen de `summary`, de `alerts`/contadores de
  `/admin/api/system/health`, del inventario visible y predeterminado de
  `/admin/api/inventory`, y del enriquecimiento de certificados de hosts.
  `excluded_test` informa cuántos registros clasificados se omitieron.
- Para auditoría de solo lectura: `GET /admin/api/inventory?classification=test`
  (o `classification=all`); `production` es el valor predeterminado. Un valor
  inválido responde `400 bad_request`. Esta consulta no modifica la base de
  datos ni la CA.

## Despliegue (clase C — ventana y autorización)

```bash
cd /root/gamea-pki

# 1) Preflight (solo lectura): middleware, CA en ejecución, compose válido
sudo bash auth/scripts/desplegar-app-admin.sh

# 2) Aplicar en ventana
sudo CONFIRM_DEPLOY=YES bash auth/scripts/desplegar-app-admin.sh --apply

# 3) Estado
sudo bash auth/scripts/desplegar-app-admin.sh --status

# 4) Retirar (el volumen de auditoría se conserva)
sudo bash auth/scripts/desplegar-app-admin.sh --remove
```

El preflight (y `--apply`) copia la raíz **pública** de la CA desde el
contenedor `gamea-step-ca` a `/etc/gamea-pki/root_ca.crt` (0644) para que la
app verifique TLS. Antes de desplegar se registra el estado previo en
`/var/backups/gamea-pki/app-admin-<UTC>/pre-state.txt` (sin secretos).

`--apply` verifica al final:
1. contenedor `healthy`;
2. `readyz` interno contra la CA (si la CA no es alcanzable avisa y sigue en
   modo degradado; revisar `extra_hosts` y el camino de red);
3. `https://ssl.ca.elalto.gob.bo/admin/` **sin sesión** debe responder
   `302` o `401`. Si respondiera `200` (o `404`), el middleware/router no está
   operativo y el despliegue **se retira automáticamente**.

## Variables de entorno

| Variable | Default | Descripción |
|---|---|---|
| `APP_ENV` | `production` | `production` no permite `python app.py` (usar gunicorn) |
| `APP_PORT` | `8080` | Puerto interno |
| `CA_URL` | `https://ssl.ca.elalto.gob.bo:9000` | Debe ser `https://` |
| `CA_ROOT_CERT` | `/etc/gamea-pki/root_ca.crt` | Raíz pública montada `:ro`; obligatoria |
| `CA_TIMEOUT_SECONDS` | `5` | Timeout por consulta a la CA |
| `CA_MAX_RESPONSE_BYTES` | `262144` | Tope de respuesta upstream |
| `EXPIRY_WARN_DAYS` | `15` | Días restantes a partir de los cuales un certificado se marca `expiring` (aviso); debe ser `>= EXPIRY_CRIT_DAYS` |
| `EXPIRY_CRIT_DAYS` | `7` | Días restantes a partir de los cuales `expiring` es crítico |
| `AUDIT_LOG_FILE` | `/data/audit.log` | Log JSONL en el volumen |
| `AUDIT_MAX_BYTES` | `5242880` | Umbral de rotación por archivo |
| `AUDIT_BACKUPS` | `5` | Archivos rotados que se conservan (`.1` … `.N`) |
| `RATE_LIMIT_PER_MINUTE` | `60` | Límite por IP real |
| `TRUSTED_PROXY_HOPS` | `1` | Saltos de proxy confiados (`ProxyFix`) |
| `ENABLE_WRITE_ACTIONS` | `false` (compose producción: `true`) | Habilita escritura solo en `/api/requests` y `/api/hosts` |
| `ALLOW_SELF_APPROVAL` | `false` | Bloquea que el solicitante apruebe su propia solicitud |
| `HOSTS_INVENTORY_FILE` | `/data/hosts-inventario.json` | Inventario de hosts persistente |
| `HOSTS_DEFAULT_FILE` | `/app/hosts-inventario.default.json` | Respaldo de solo lectura incluido en la imagen |
| `REQUESTS_DB_FILE` | `/data/admin-requests.db` | Base SQLite local de solicitudes |
| `CSRF_SECRET_FILE` | `/data/.csrf_key` | Clave de firma de tokens CSRF (`0600`) |

## Validación en ventana

1. **Sin sesión**: `curl -k -sS -o /dev/null -w '%{http_code}\n' https://ssl.ca.elalto.gob.bo/admin/` → `302` (o `401`).
2. **Con sesión 2FA** (navegador): abrir `https://ssl.ca.elalto.gob.bo/admin/` y
   `/admin/api/me`; las cuatro cabeceras `Remote-User`, `Remote-Groups`,
   `Remote-Name` y `Remote-Email` quedan en la respuesta y en la entrada
   `PANEL_VIEW`/`ME_READ` de `/data/audit.log` (cierra A17,
   `docs/17-pruebas-authelia.md` §2.3.2). Verificado en host el
   2026-12-17T02:39Z tras el redeploy del panel (`validar-app-admin.sh`
   `OK=27 WARN=0 FAIL=0`).
3. **RBAC**: `/admin/api/me` devuelve los permisos esperados; un grupo no
   reconocido recibe `403` (registrado como `ACCESS_DENIED`).
4. **CA y CRL**: botones de health/version/roots y, solo `pki-admins`,
   provisioners. `/api/ca/crl` reporta el estado real (con CRL habilitada en la
   CA, `enabled:true`). `/api/audit` devuelve el log y su exportación funciona.
5. **Auditoría**: `docker exec gamea-pki-admin tail -n 5 /data/audit.log`
   (JSONL con usuario, grupos, IP real, acción y resultado).
6. **Sin puertos publicados**: `docker inspect -f '{{json .NetworkSettings.Ports}}' gamea-pki-admin` → `null`.
7. **Regresión**: `/`, `/roots.pem`, `/health` del portal y `:9000/health` de
   la CA sin cambios; `/auth/` sigue respondiendo.
8. **Pestañas v3 (2FA)**: abrir `https://ssl.ca.elalto.gob.bo/admin/` y verificar
   **Solicitudes** y **Hosts**; `GET /admin/api/hosts` y `GET /admin/api/requests`
   deben responder `200`; sin `X-CSRF-Token` o con `Origin` ajeno, las escrituras
   deben responder `403`. El despliegue del 2026-12-27 quedó validado con
   `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0` (`docs/30`).

## Pruebas

Aisladas, sin red, base de datos ni CA real (requieren `requirements.txt`):

```bash
cd auth/app-admin && python -m unittest discover -s tests -v
```

## Limitaciones conocidas (v3)

- **Sin emisión ni revocación directa**: requieren un provisioner JWK dedicado y
  decidir la custodia de su clave en el contenedor (decisión de clase C sobre
  la CA, no tomada). El panel solo registra/aprueba solicitudes y genera el
  comando `step` para ejecución humana.
- **CSR sin firma:** el `csr` PEM opcional se valida y almacena para revisión
  manual; el comando aprobado sigue generando clave y certificado con `step`, y
  no se firma el CSR desde el panel. La captura de CSR está implementada en el
  repositorio el 2026-12-30 y **pendiente de desplegar** en `srv-sslpanel`.
- **Solicitudes y hosts locales**: no hay sincronización automática con Ansible
  ni con un CMDB; el inventario de hosts vive en el volumen de la app y las
  solicitudes en SQLite local. Desde el 2026-12-30 `scripts/backup.sh` incluye
  `pki-admin-data` y `/etc/gamea-pki/{admin-db.pass,root_ca.crt}` en el respaldo
  cifrado; **falta desplegar y ejecutar el script actualizado en `srv-sslpanel`**
  (ventana autorizada) y validar el archivo resultante con
  `scripts/verificar-respaldo.sh` (ver `docs/11`).
- **Confianza en el borde**: si alguien retirara el middleware `authelia@file`
  del router, las cabeceras `Remote-*` podrían falsificarse. Mitigación: la
  verificación externa del despliegue y las pruebas periódicas `302/401`.
- **`/1.0/provisioners`** puede requerir autenticación según la configuración de
  la CA; el panel lo reporta como `ca_requires_auth` sin romperse.
- **Rate limit en memoria** de un solo worker de gunicorn (suficiente para un
  panel interno; no es un control perimetral).
- **Verificación visual**: confirmada por el operador con sesión 2FA el
  2026-12-28 (`docs/30` §3.4); el despliegue técnico del 2026-12-27 quedó
  validado con `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`.

## Rollback

```bash
# Volver a la imagen previa (el volumen de auditoría y los datos se conservan)
ROLLBACK_TAG='gamea-pki-admin:rollback-20261227T032029Z'
docker tag "$ROLLBACK_TAG" gamea-pki-admin:local
docker compose -f /root/gamea-pki/auth/app-admin/docker-compose.yml up -d --no-build --force-recreate
bash auth/scripts/validar-app-admin.sh

# O retirar la app por completo
sudo bash auth/scripts/desplegar-app-admin.sh --remove
curl -k -sS -o /dev/null -w '%{http_code}\n' https://ssl.ca.elalto.gob.bo/admin/
# debe volver al portal (200/404)
```

La app no modifica Authelia, `configuration.yml`, la CA ni los certificados.
No borrar `/data/hosts-inventario.json`, `/data/admin-requests.db`,
`/data/.csrf_key` ni `/data/audit.log` sin autorización expresa. El cambio en
el repo se revierte con `git revert <commit>`; la evidencia del despliegue está
en `docs/30-ventana-solicitudes-hosts-panel.md`.

## Logs

```bash
docker logs gamea-pki-admin              # acceso y auditoría (json-file 10m x3)
docker exec gamea-pki-admin tail -n 50 /data/audit.log
docker logs coolify-proxy | grep pki-admin
```
