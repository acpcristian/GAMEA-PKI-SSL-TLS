# App Administrativa GAMEA PKI — Panel de solo lectura (v1)

Panel de consulta y auditoría protegido por Authelia (MFA obligatorio).
**No emite, renueva ni revoca certificados y no contiene secretos ni
credenciales de step-ca.** La emisión sigue siendo por CLI con aprobación
humana (`docs/05-provisioners.md`).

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
gamea-pki-admin (gunicorn + Flask, solo lectura, sin secretos)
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
- **Solo lectura**: cualquier método distinto de `GET/HEAD/OPTIONS` bajo
  `/admin` responde `405 read_only_panel`.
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
| `audit:read` (log local del panel) | ✓ | ✓ | ✓ |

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

Todas las respuestas de API son `{ "ok": true|false, ... }`. Si la CA deniega
un endpoint público (`401/403`), se devuelve `502` con
`error: ca_requires_auth`; otros fallos usan `error: ca_error`. El cuerpo del
error upstream no se reenvía.

Excepción informativa: si `GET /1.0/crl` responde `404` porque la CRL no está
habilitada en `ca.json`, el panel devuelve `200` con
`{"ok":true,"enabled":false,"upstream_status":404,"message":"CRL no habilitada
en step-ca"}`. No es una caída de la CA y no se muestra como error rojo.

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
| `AUDIT_LOG_FILE` | `/data/audit.log` | Log JSONL en el volumen |
| `AUDIT_MAX_BYTES` | `5242880` | Umbral de rotación por archivo |
| `AUDIT_BACKUPS` | `5` | Archivos rotados que se conservan (`.1` … `.N`) |
| `RATE_LIMIT_PER_MINUTE` | `60` | Límite por IP real |
| `TRUSTED_PROXY_HOPS` | `1` | Saltos de proxy confiados (`ProxyFix`) |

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
4. **CA**: botones de health/version/roots y, solo `pki-admins`, provisioners.
   **CRL** debe informar `enabled:false` (sin error rojo) mientras la CA tenga
   `"crl": null`. `/api/audit` devuelve el log; las escrituras (`POST`) dan `405`.
5. **Auditoría**: `docker exec gamea-pki-admin tail -n 5 /data/audit.log`
   (JSONL con usuario, grupos, IP real, acción y resultado).
6. **Sin puertos publicados**: `docker inspect -f '{{json .NetworkSettings.Ports}}' gamea-pki-admin` → `null`.
7. **Regresión**: `/`, `/roots.pem`, `/health` del portal y `:9000/health` de
   la CA sin cambios; `/auth/` sigue respondiendo.

## Pruebas

Aisladas, sin red, base de datos ni CA real (requieren `requirements.txt`):

```bash
cd auth/app-admin && python -m unittest discover -s tests -v
```

## Limitaciones conocidas (v1)

- **Sin inventario de certificados**: step-ca no expone listado de emitidos
  (`api/api.go` solo tiene `/sign`, `/renew`, `/rekey`, `/revoke`, `/crl`,
  `/provisioners`, `/roots`, `/health`, `/version`). El inventario debe seguir
  en el registro institucional.
- **Sin emisión**: requiere un provisioner JWK dedicado y decidir la custodia
  de su clave en el contenedor (decisión de clase C sobre la CA, no tomada).
- **Confianza en el borde**: si alguien retirara el middleware `authelia@file`
  del router, las cabeceras `Remote-*` podrían falsificarse. Mitigación: la
  verificación externa del despliegue y las pruebas periódicas `302/401`.
- **CRL deshabilitada en la CA**: `ca.json` tiene `"crl": null`; por eso
  `/1.0/crl` responde `404`. El panel lo reporta como estado informativo
  (`enabled:false`), no como error. Habilitar la CRL y añadir
  `crlDistributionPoints` a los certificados es un cambio de CA (clase C/D),
  fuera de la v1; no se hace desde el panel.
- **`/1.0/provisioners`** puede requerir autenticación según la configuración de
  la CA; el panel lo reporta como `ca_requires_auth` sin romperse.
- **Rate limit en memoria** de un solo worker de gunicorn (suficiente para un
  panel interno; no es un control perimetral).

## Rollback

```bash
sudo bash auth/scripts/desplegar-app-admin.sh --remove
curl -k -sS -o /dev/null -w '%{http_code}\n' https://ssl.ca.elalto.gob.bo/admin/
# debe volver al portal (200/404)
```

La app no modifica Authelia, `configuration.yml`, la CA ni los certificados.
El cambio en el repo se revierte con `git revert <commit>`.

## Logs

```bash
docker logs gamea-pki-admin              # acceso y auditoría (json-file 10m x3)
docker exec gamea-pki-admin tail -n 50 /data/audit.log
docker logs coolify-proxy | grep pki-admin
```
