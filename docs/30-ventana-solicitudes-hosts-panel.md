# 30. Ventana clase C: despliegue del panel v3 — Solicitudes (2.3) y Hosts (5.3)

> **Estado: ejecutada y validada técnicamente el 2026-12-27 (03:19–03:22 UTC).**
> Clase **C**, autorizada mediante la instrucción expresa del operador de ejecutar los
> tres pasos (`preflight`, `--apply` condicionado a preflight limpio y validación),
> con el repositorio del servidor actualizado al commit `8edae44`.
> Evidencia de la ventana: `/var/backups/gamea-pki/ventana-solicitudes-hosts-20261227T0320Z/` (modo `0700`).

## 1. Alcance

| Elemento | Cambio ejecutado |
|---|---|
| Repositorio en `srv-sslpanel` | `/root/gamea-pki` actualizado en avance rápido de `5f0b5d6` a `8edae44` (`feat(panel,hosts): implementar flujo solicitudes/aprobacion (2.3) e inventario de hosts (5.3)`) |
| App administrativa | `gamea-pki-admin:local` reconstruida y contenedor `gamea-pki-admin` recreado con la implementación v3 |
| Interfaz `/admin` | Nuevas pestañas **Solicitudes** (`data-tab="solicitudes"`) y **Hosts** (`data-tab="hosts"`) en `templates/dashboard.html` |
| Datos locales de la app | `/data` conserva `audit.log`; la app usa valores por defecto de hosts (`/app/hosts-inventario.default.json`) y crea `/data/hosts-inventario.json`, `/data/admin-requests.db` y `/data/.csrf_key` cuando corresponda |
| No modificado | `ca.json`, política, CRL, certificados, provisioners, CA `step-ca`, PostgreSQL, portal, Authelia, DNS y firewall |

La ventana no ejecutó emisión ni revocación desde el panel: la app sigue sin
credenciales de provisioner de `step-ca`; las solicitudes aprobadas generan el
comando `step ca certificate` para ejecución humana controlada.

## 2. Preflight y aplicación

- **Preflight (2026-12-27T03:19:35Z):** `PREFLIGHT_RC=0`; 12 comprobaciones `[ OK ]`
  (Docker/Compose, archivos de la app, secreto `/etc/gamea-pki/admin-db.pass`
  `0640 root:10001`, red `j68uqracufs0utok9sompah0`, middleware `authelia@file` con
  `Remote-User/Groups/Name/Email`, contenedor y raíz pública de la CA, raíz instalada
  en `/etc/gamea-pki/root_ca.crt`, `coolify-proxy` y `gamea-authelia` en ejecución,
  compose válido y sin conflictos de `PathPrefix(/admin)`).
  Evidencia: `01-preflight.txt`.
- **Estado previo:** `gamea-pki-admin` `running/healthy`, imagen
  `gamea-pki-admin:local` (`0b024e653ebf`, creada `2026-12-23T20:06:12Z`);
  `https://ssl.ca.elalto.gob.bo/admin/` sin sesión `302`.
- **Aplicación (2026-12-27T03:20:22Z):** `CONFIRM_DEPLOY=YES bash auth/scripts/desplegar-app-admin.sh --apply`
  → `APPLY_RC=0`.
  - Estado previo respaldado en `/var/backups/gamea-pki/app-admin-20261227T032023Z/`
    (`pre-state.txt`, `docker-compose.yml.pre`, `audit.log.pre`, sin secretos).
  - Imagen previa etiquetada para rollback:
    `gamea-pki-admin:rollback-20261227T032029Z` (`0b024e653ebf`).
  - Imagen nueva construida y desplegada (`c126d9dba010`); contenedor
    `gamea-pki-admin` `Up ... (healthy)` (creado `2026-12-27T03:21:22Z`).
  - `readyz` interno: `200 {"ca":"ok","status":"ready","upstream_status":200}`.
  - Externo sin sesión: `/admin/` → `302` (Authelia); `/adminX` → `200` (portal).
  - CA `:9000/health` → `{"status":"ok"}`.
  - Evidencia: `02-apply.txt`.

## 3. Validación

### 3.1 `validar-app-admin.sh`

Resultado final: **`OK=30 WARN=0 FAIL=0`** (`VALIDAR_RC=0`), evidencia en
`03-validar-inventario.txt`:

- Sin conflictos de router con `PathPrefix(/admin)`; las rutas `/admin`, `/admin/`,
  `/admin/healthz`, `/admin/readyz`, `/admin/api/me`, `/admin/api/ca/health`,
  `/admin/api/audit`, `/admin/api/system/health`, `/admin/api/inventory` y
  `/admin/root-ca.crt` sin sesión responden `302`; `/administrator` y `/adminX`
  responden `200`.
- Contenedor en ejecución y `running/healthy`, usuario `appuser` (`uid=10001`), sin
  puertos publicados, `read_only`, `cap_drop=ALL`, `no-new-privileges`; redes
  `coolify` + red de la app PKI; router `pki-admin` con prioridad `300` y middleware
  `authelia@file`.
- Auditoría reciente conserva las entradas previas (últimas 5 de `2026-12-23`) con
  `Remote-*` evidenciados.
- Regresión portal y CA: `/`, `/roots.pem`, `/health`, `/pki-test`, `/auth/` → `200`;
  CA `:9000/health` OK y versión `0.31.0`.

### 3.2 Pestañas y rutas desplegadas

Comprobado dentro del contenedor desplegado:

- `templates/dashboard.html`: `data-tab="solicitudes"` (línea 174) y
  `data-tab="hosts"` (línea 175); secciones y funciones `Solicitudes (Bloque 2.3)` y
  `Hosts (Bloque 5.3)`.
- `app.py`: rutas `GET/POST /api/hosts`, `DELETE /api/hosts/<host_id>`,
  `GET/POST /api/requests`, `POST /api/requests/<id>/approve` y
  `POST /api/requests/<id>/reject`.
- Hosts por defecto en la imagen: `srv-sslpanel` y `siregar-app`.
- `/data`: solo `audit.log` al cierre; aún no se había creado el archivo persistente
  de hosts ni la base local de solicitudes (se crean con la primera escritura).

### 3.3 `verificar-inventario-hosts.sh`

Ejecutado con el inventario de ejemplo por defecto
(`config/hosts-inventario.example.json`); salida íntegra en
`03-validar-inventario.txt`:

| Host | DNS | TCP | Certificado | Resultado |
|---|---|---|---|---|
| `srv-sslpanel` (`ssl.ca.elalto.gob.bo` → `172.16.100.120:443`) | OK | OK | WARN: vence `Jan 11 03:13:35 2027 GMT` (14 días) | `WARN=1` |
| `siregar-app` (`siregar.elalto.gob.bo` → `172.16.0.41:443`) | OK | FAIL: sin conexión | No evaluado | `FAIL=1` |

Resumen del script: **`OK=0 WARN=1 FAIL=1`**, exit `1`. El fallo TCP de `siregar-app`
corresponde al bloqueo externo ya documentado en `docs/27` y no es una regresión
del despliegue. La advertencia de vencimiento de 14 días es real y debe vigilarse:
el `gamea-pki-portal-tls.timer` está activo y su próxima ejecución quedó programada
para `2026-12-27T04:26:29Z`; confirmar que renueve antes de la fecha límite.

### 3.4 Verificación visual

Se abrió `https://ssl.ca.elalto.gob.bo/admin/` en el navegador de la estación de
trabajo. La sesión exige autenticación 2FA del operador; no se solicitaron ni
registraron contraseñas, TOTP, cookies ni tokens. **El 2026-12-28 el operador
confirmó el acceso con 2FA a `/admin/` y la comprobación visual del panel; se
cierra la verificación pendiente de las pestañas Solicitudes y Hosts.**

## 4. Riesgos y pendientes

- **Verificación funcional autenticada:** confirmada por el operador el 2026-12-28
  con sesión 2FA en `/admin/`; la evidencia técnica es despliegue `healthy`,
  plantilla y rutas presentes, y `validar-app-admin.sh` sin fallos.
- **Certificado del portal:** `ssl.ca.elalto.gob.bo` vence el 2027-01-11 (14 días al
  2026-12-27). Verificar la renovación automática del timer y, si no se renueva,
  escalar en ventana autorizada.
- **`siregar-app`:** TCP `172.16.0.41:443` sin conexión; pendiente de apertura de red
  por el administrador (`docs/27`), sin cambios en esta ventana.
- **Escritura local:** las acciones nuevas persisten solicitudes y hosts en el
  volumen `pki-admin-data`; no hay emisión directa ni provisioner dedicado. Cualquier
  ampliación a emisión/revocación desde el panel sigue siendo clase C/D y requiere
  diseño de custodia y autorización expresa.
- **Restos previos (cerrados después):** en esa ventana seguían `PasswordAuthentication yes`
  por falta de clave de operador validada; reboot/kernel pendiente (`libc6`/`apparmor` y
  `6.8.0-163`); cuenta temporal `certificado` y `/tmp/gamea-export-20261224T041435Z/`
  presentes. **Actualización:** reboot/kernel atendidos el 2026-12-28 (`docs/18`);
  `PasswordAuthentication no`, clave del operador en `cponce`, retiro de `certificado`
  y verificación de `/tmp/gamea-export-20261224T041435Z` ausente ejecutados el
  2026-12-29 (`docs/29` §10).

## 5. Reversión

La CA no fue tocada. Para volver a la imagen previa v2 (se conserva el volumen de
auditoría y no se borran datos nuevos):

```bash
# En srv-sslpanel; rollback de la app administrativa
ROLLBACK_TAG='gamea-pki-admin:rollback-20261227T032029Z'
docker tag "$ROLLBACK_TAG" gamea-pki-admin:local
docker compose -f /root/gamea-pki/auth/app-admin/docker-compose.yml up -d --no-build --force-recreate
bash auth/scripts/validar-app-admin.sh
```

La imagen v2 ignora las variables nuevas del compose; si se desea restaurar también
el compose, usar `/var/backups/gamea-pki/app-admin-20261227T032023Z/docker-compose.yml.pre`.
Retiro de emergencia (conserva `pki-admin-data`):

```bash
sudo bash auth/scripts/desplegar-app-admin.sh --remove
```

Si el problema fuera de seguridad en `/admin` (por ejemplo, acceso sin sesión),
retirar el contenedor de inmediato y no reponerlo hasta diagnosticar. No borrar
`/data/hosts-inventario.json`, `/data/admin-requests.db`, `/data/.csrf_key` ni
`/data/audit.log` sin autorización expresa. El commit `8edae44` puede revertirse en
Git si además se quiere retirar el código v3 del repositorio.

## 6. Evidencia

| Evidencia | Valor |
|---|---|
| Ventana UTC | 2026-12-27T03:19:35Z–03:22Z |
| Commit desplegado | `8edae449e9ff2dc73198829524f3f611708ff9be` |
| Imagen nueva / rollback | `gamea-pki-admin:local` (`c126d9dba010`) / `gamea-pki-admin:rollback-20261227T032029Z` (`0b024e653ebf`) |
| Respaldo previo de app | `/var/backups/gamea-pki/app-admin-20261227T032023Z/` |
| Logs de ventana | `/var/backups/gamea-pki/ventana-solicitudes-hosts-20261227T0320Z/01-preflight.txt`, `02-apply.txt`, `03-validar-inventario.txt` |
| Validación | `OK=30 WARN=0 FAIL=0`; `PREFLIGHT_RC=0`; `APPLY_RC=0` |
| Inventario hosts | `OK=0 WARN=1 FAIL=1` (WARN vencimiento 14 días; FAIL TCP `siregar-app`, bloqueo externo `docs/27`) |
| CA/DB/portal | Sin cambios; CA `0.31.0`, `/health` `{"status":"ok"}`; 11 contenedores activos |
| Rollback ejecutado | No; ventana cerrada técnicamente; confirmación visual 2FA del operador confirmada 2026-12-28 |
