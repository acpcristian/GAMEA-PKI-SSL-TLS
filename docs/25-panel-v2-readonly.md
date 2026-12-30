# 25. Panel administrativo v2 — inventario y salud en modo solo lectura

> **Documento histórico de la versión v2; superado por el panel v3**
> (`docs/30-ventana-solicitudes-hosts-panel.md`). v3 añade solicitudes y hosts
> locales sin habilitar emisión/revocación directa. Se conserva como evidencia
> del bloque 2.2 y de la línea base de solo lectura.

> **Fecha:** 2026-12-22 (actualizado 2026-12-23)
> **Clase:** C (despliegue de aplicación detrás de Authelia; sin escritura sobre la CA).  
> **Alcance:** cierre del bloque 2.2 de `docs/24-plan-implementacion-fases-olas.md`.  
> **Repositorio:** `auth/app-admin/` y `auth/scripts/desplegar-app-admin.sh` (commit `1cd1909`).

---

## 1. Arquitectura desplegada

- **Aplicación:** `gamea-pki-admin:local` v2, Flask + gunicorn, usuario no root `appuser` (`uid/gid 10001`), rootfs de solo lectura, `cap_drop: ALL`, `no-new-privileges`, sin puertos publicados.
- **Acceso:** exclusivamente a través de Traefik + Authelia (`authelia@file`, prioridad 300). Sin sesión, todo `/admin*` responde `302/401`.
- **Redes:**
  - `coolify`: entrada de Traefik y resolución de `coolify-proxy`.
  - `j68uqracufs0utok9sompah0`: red de la app PKI para resolver `gamea-step-db` sin publicar PostgreSQL.
- **PostgreSQL:** rol dedicado `pki_admin_ro` con `LOGIN`, `NOSUPERUSER`, `NOCREATEDB`, `NOCREATEROLE`, `NOINHERIT`, `default_transaction_read_only=on` y `statement_timeout=5s`.
  - `SELECT` únicamente sobre `x509_certs`, `x509_certs_data` y `revoked_x509_certs`.
  - Sin acceso a `provisioners` (verificado: `permission denied for table provisioners`).
  - La contraseña se genera en el host, no se imprime ni se guarda en el repositorio; reside en `/etc/gamea-pki/admin-db.pass` con modo `0640 root:10001` y se monta como Docker secret en `/run/secrets/admin_db_password`.
- **Montajes de solo lectura:** raíz pública de la CA, `/var/lib/gamea-pki-monitor`, `/etc/systemd/system/timers.target.wants` y `/var/lib/systemd/timers` (para estado del monitor y último disparo de timers).
- **Auditoría:** JSONL en volumen `pki-admin-data` (`/data/audit.log`), rotación acotada y exportación CSV/JSON.
- **Solo lectura:** todos los métodos distintos de `GET/HEAD/OPTIONS` responden `405` con `Allow: GET, HEAD, OPTIONS`.

## 2. Funcionalidad entregada

| Módulo | Implementación |
|---|---|
| Resumen y salud | Comprobaciones en vivo de CA (`/health`, `/1.0/version`), PostgreSQL, portal HTTPS, Traefik interno; estado e historial del monitor; timers systemd habilitados y último disparo; alertas de certificados ≤15 días (configurable; ver `docs/33`) / vencidos |
| Inventario | Consulta real a PostgreSQL; parseo X.509 con `cryptography`; serial, CN, SAN DNS/IP, emisor, fechas, días restantes, estado (`active`, `expiring`, `expired`, `revoked`), provisioner y metadatos opcionales |
| Búsqueda/filtros | Filtro por texto (`q`) y estado; paginación (`limit`/`offset`); resumen por estado |
| CA | Consultas de solo lectura existentes (`health`, `version`, `roots`, `crl`, `provisioners`) |
| Distribución | Información y descarga de `GAMEA-Root-CA.crt` con SHA-256; generador de comandos Linux/Windows sin secretos |
| Auditoría | Consulta filtrada y exportación JSON/CSV |
| RBAC | `pki-admins`: todos los permisos; `pki-operators`/`pki-auditors`: sin `provisioners:read`; grupo desconocido: `403`; sin `Remote-User`: `401` |

## 3. Evidencia de despliegue y validación (2026-12-22 UTC)

- **Respaldo previo verificado:** `gamea-stepca-20261222-040126.tar.gz.gpg`; `sha256sum -c` OK; `verificar-respaldo.sh --restore-test` OK (`provisioners=2`).
- **Respaldo de la app previa:** `/var/backups/gamea-pki/app-admin-20261222T040640Z/`; imagen previa etiquetada `gamea-pki-admin:rollback-20261222T040646Z`.
- **Rol PostgreSQL:** prueba TCP como `pki_admin_ro`: `x509_certs=17`, `x509_certs_data=17`, `revoked_x509_certs=2`; `provisioners` denegado.
- **Despliegue:** `CONFIRM_DEPLOY=YES bash auth/scripts/desplegar-app-admin.sh --apply`; contenedor `healthy`; `/admin/readyz` interno `200 {"ca":"ok","status":"ready","upstream_status":200}`; `/admin/` sin sesión `302`; `/adminX` `200` (portal).
- **Pruebas internas con cabeceras `Remote-*` simuladas (solo desde dentro del contenedor):**
  - `/admin/` → `200`, CSP con nonce presente.
  - `/admin/api/me` → `200`, permisos `audit:read, ca:read, inventory:read, provisioners:read, system:read`.
  - `/admin/api/system/health` → `200`; `ca_health`, `ca_version`, `postgres`, `portal_https`, `traefik` en `ok`; monitor con 8 entradas de estado y 15 de historial; 3 timers habilitados con último disparo.
  - `/admin/api/inventory?limit=5` → `200`; total `17`; resumen `active=0, expired=5, expiring=10, revoked=2, parse_errors=0`; CN/SAN/fechas/estado/provisioner presentes.
  - `/admin/api/inventory?status=revoked` → `200`, total `2`.
  - `/admin/api/root-ca` → `200`; `/admin/root-ca.crt` → `200`, `application/x-pem-file`, 814 bytes.
  - `/admin/api/audit/export?format=csv` → `200`, `text/csv`; `/admin/api/audit?limit=2` → `200`.
  - `pki-auditors` en `/admin/api/ca/provisioners` → `403`; grupo desconocido → `403`; sin `Remote-User` → `401`; `POST /admin/api/inventory` → `405` (`Allow: GET, HEAD, OPTIONS`).
- **Validación de solo lectura:** `auth/scripts/validar-app-admin.sh` → `OK=30 WARN=0 FAIL=0`; `Remote-* en auditoría: ME_READ user=test-admin name=ok email=ok groups=ok`.
- **Regresión:** portal `/`, `/roots.pem`, `/health`, `/pki-test` → `200`; `/auth/` → `200`; CA `:9000/health` → `{"status":"ok"}`; `:9000/1.0/version` → `{"version":"0.31.0"}`.

## 4. Notas y límites

- El estado de salud general figura como `degraded` porque el inventario contiene 5 certificados históricos vencidos (pruebas previas) y 10 próximos a vencer; las comprobaciones de infraestructura están todas en `ok`. Es una señal de inventario, no una caída de la CA.
- **Corregido y desplegado en la ventana del 2026-12-23 (commit `5f0b5d6`):**
  - Los vencidos históricos ya no dejan el estado en `degraded`; siguen en el resumen y en las alertas, después de los próximos a vencer. `degraded_by` indica la causa cuando el estado es `degraded`.
  - Si no se puede leer `revoked_x509_certs`, `/admin/api/inventory` responde `503 revocation_data_unavailable` y la salud pasa a `degraded`; antes los revocados aparecían como activos.
  - La huella mostrada es la del certificado (SHA-256 del DER, la de `step certificate fingerprint`), en el campo `fingerprint_sha256` (antes `sha256`, que era el hash del archivo PEM). El portal usa el mismo criterio.
  - La auditoría conserva 5 archivos rotados (`AUDIT_BACKUPS`) y la consulta y la exportación los incluyen; antes solo se leía el archivo actual.
  - Pruebas: `auth/app-admin/tests/` (`14 passed, 1 skipped` el 2026-12-23; la que invoca `openssl` se omite si no está en el `PATH`).
- **Dashboard rediseñado y desplegado el 2026-12-23 (commit `5f0b5d6`):** navegación lateral, tema claro/oscuro, versión móvil, resumen con certificados que requieren atención, servicios y tareas, inventario con filtros/paginación/detalle y mensajes claros ante fallos, sesión caducada o falta de permisos. La prueba de compatibilidad con CSP comprueba que no hay estilos, scripts ni manejadores en línea. Procedimiento: `docs/28`.
- **Evidencia de despliegue 2026-12-23 (ventana `docs/28`):** panel `healthy`; rollback `gamea-pki-admin:rollback-20261223T200520Z`; `readyz` interno `200`; `/admin/` sin sesión `302`; `/adminX` `200`; `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`; monitor `Result=success`, `FAIL=0 WARN=1`. Comprobación interna: dashboard `200` con CSP/nonce y cinco secciones; `/api/system/health` `status=ok`, `degraded_by=[]`, huella raíz `7b7e00d9…6038a8`; inventario `36` (`15` vencidos, `10` por vencer, `11` revocados, `0` errores); auditoría `42` entradas y export CSV `200` (`44` líneas); `/api/me` con permisos esperados. Portal ya en `5f0b5d6` por despliegue previo `oprzudmdeytnmpjjyaqlwrfo`; página viva con `step certificate fingerprint`; CA sin cambio de imagen y `0.31.0`. El operador confirmó las seis comprobaciones visuales en navegador con sesión 2FA real el 2026-12-23T20:15Z.
- Los metadatos institucionales (servidor, IP, responsable, unidad, servicio) son opcionales: si existe `/data/cert-meta.json` con claves por serial o CN, se muestran; no se inventaron datos.
- **Clasificación prueba/diagnóstico (opción A, 2026-12-27, `docs/31`):** el catálogo auditado de 33 seriales históricos se incluye en la imagen (`/app/cert-meta.default.json`) y se fusiona con el override opcional `/data/cert-meta.json`; los registros `test` se excluyen de alertas, resumen, contadores e inventario visible (y del enriquecimiento de hosts), con `excluded_test=33` y consulta de auditoría `classification=test|all`. No modifica PostgreSQL, CRL ni CA; el inventario visible queda en 3 certificados `ssl.ca.elalto.gob.bo`.
- **Agrupado por dominio y renovación del portal (2026-12-27, `docs/32`):** el panel agrupa resumen e inventario por CN (una fila por dominio; las emisiones se conservan en un `group-detail` desplegable). La API mantiene una entrada por emisión. El commit `886dd7c` se desplegó con rollback `gamea-pki-admin:rollback-20261227T040031Z` y `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`; la renovación automática del portal se ejecutó a las 04:26:43Z con el timer, dejó el serial `FAA905FAAB73C8FAE936D9F961DF7EE0` servido por Traefik (vence 2027-01-26) y respaldó el par anterior. No se revocaron los certificados antiguos. Confirmación visual con sesión 2FA real del operador: 2026-12-28, dominio agrupado en una sola fila.
- El estado de timers muestra habilitado y último disparo visible por stamp file; el próximo disparo exacto requiere consultar systemd en el host.
- `state.tsv` del monitor pasa a modo `0644` (sin secretos) para lectura por el contenedor; el script `scripts/monitor-salud.sh` conserva ese modo en ejecuciones futuras.
- **Umbral de vencimiento (2026-12-28, `docs/33`):** el aviso se ajustó a 15 días y el crítico se mantiene en 7 (`EXPIRY_WARN_DAYS` / `EXPIRY_CRIT_DAYS`), exponiendo los umbrales en `/admin/api/system/health` e `/admin/api/inventory` y eliminando el valor fijo 30 de la plantilla. **Desplegado y validado técnicamente en `srv-sslpanel` el 2026-12-28T13:30–13:42Z** (repo `210cc93` y luego `85af65e`; respaldo `/var/backups/gamea-pki/app-admin-20261228T133040Z/`; rollback `gamea-pki-admin:rollback-20261228T133046Z`; `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`; contenedor con `EXPIRY_WARN_DAYS=15`, `EXPIRY_CRIT_DAYS=7` y marcador `expiry_warn_days` ×2; monitor `--dry-run` `FAIL=0 WARN=0` y corrida real `Result=success`, `ExecMainStatus=0`, `state.tsv` con `:443 ok` a las 13:42:27Z). **Confirmación visual 2FA del operador (2026-12-28):** `/admin/` confirmado con 2FA; comprobación visual de umbrales e inventario cerrada.
- **No se habilitaron acciones de escritura (2.3):** siguen pendientes aprobación expresa, CSRF/Origin, RBAC de escritura, provisioner dedicado y diseño de custodia.

## 5. Reversión

1. Restaurar la imagen previa:
   ```bash
   docker tag gamea-pki-admin:rollback-20261222T040646Z gamea-pki-admin:local
   docker compose -f /root/gamea-pki/auth/app-admin/docker-compose.yml up -d --force-recreate
   ```
   (si se revierte el compose, restaurar `/var/backups/gamea-pki/app-admin-20261222T040640Z/docker-compose.yml.pre` antes del `up`).
2. Opcionalmente retirar el rol de solo lectura:
   ```sql
   REVOKE ALL PRIVILEGES ON ALL TABLES IN SCHEMA public FROM pki_admin_ro;
   DROP ROLE pki_admin_ro;
   ```
   y borrar `/etc/gamea-pki/admin-db.pass` (con `shred -u`).
3. Retirar la app: `sudo bash auth/scripts/desplegar-app-admin.sh --remove` (conserva el volumen de auditoría).
