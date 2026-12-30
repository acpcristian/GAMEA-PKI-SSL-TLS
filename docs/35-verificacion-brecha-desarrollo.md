# 35. Verificación exhaustiva de brecha de desarrollo (2026-12-30)

> **Clase:** A (auditoría de solo lectura y documentación); los cambios de
> scripts en el repositorio son clase B, reversibles y **no se ejecutaron en
> producción**. No hubo acceso `root`/`sudo` ni cambios en `srv-sslpanel`.
> **Fuentes revisadas:** `AGENTS.md`, `README.md`, `docs/05`–`docs/35`,
> `auth/app-admin/` (app, plantilla, compose, pruebas y README),
> `auth/scripts/`, `scripts/` y el workflow `.github/workflows/ci.yml`.

---

## 1. Resumen ejecutivo

El 2026-12-30 se revalidó el estado del desarrollo contra el código y la
documentación. La mayor brecha de continuidad encontrada fue que
`scripts/backup.sh` **no incluía el estado del panel v3** (`pki-admin-data`:
`solicitudes`, `hosts`, `.csrf_key`, auditoría y metadatos) ni
`/etc/gamea-pki/admin-db.pass`. Un respaldo/restauración del servidor habría
perdido las solicitudes aprobadas/pendientes, los hosts registrados y la clave
CSRF, y el panel restaurado no habría podido autenticarse en PostgreSQL.

Esa brecha quedó **implementada y probada en el repositorio**:

- `scripts/backup.sh` copia `admin-data/` desde `gamea-pki-admin` y
  `host-config/{admin-db.pass,root_ca.crt}`; falla si el panel existe y no puede
  copiar el volumen o falta el secreto.
- `scripts/verificar-respaldo.sh` valida el estado del panel, ejecuta
  `PRAGMA integrity_check` sobre `admin-requests.db` (tabla `cert_requests`) y
  valida que `admin-db.pass` esté presente y no vacío; mantiene compatibilidad
  con respaldos anteriores sin panel.
- Nueva prueba aislada `scripts/test/test-backup.sh` (`PASS=19 FAIL=0`) y paso
  nuevo en `.github/workflows/ci.yml`.

**Pendiente crítico inmediato:** desplegar el script actualizado en
`srv-sslpanel`, ejecutar un respaldo real y verificarlo, y luego actualizar la
copia externa. Hasta esa ventana, el respaldo diario del host sigue usando la
versión anterior del script.

También se corrigió la deriva documental detectada (referencias v1/v2,
verificación visual 2FA ya confirmada, `passphrase` anterior ya destruida,
texto del panel “solo lectura”, reintento de avisos del monitor y recuperación
del panel).

---

## 2. Matriz exhaustiva de estado

Leyenda de estado:

- **Hecho:** implementado y verificado con evidencia registrada.
- **Repo / pendiente host:** implementado en repositorio, sin desplegar/ejecutar
  todavía en producción.
- **Parcial:** existe base funcional, falta una parte concreta.
- **Bloqueado:** depende de decisión humana, acceso, ventana o tercero.
- **No iniciado:** no hay implementación todavía.

| # | Área / pendiente | Estado verificado | Evidencia / qué falta | Clase | Siguiente acción |
|---|---|---|---|---|---|
| 1 | Respaldo diario cifrado de CA, PostgreSQL y Authelia | **Hecho** | `gamea-pki-backup.timer`, respaldos verificados hasta `2026-12-24`; `docs/11`, `docs/20` §2 | B/C | Mantener y vigilar el timer |
| 2 | Respaldo de estado del panel (`pki-admin-data`) y secreto `admin-db.pass` | **Repo / pendiente host** | `scripts/backup.sh`, `scripts/verificar-respaldo.sh`, `test-backup.sh` `PASS=19 FAIL=0` (2026-12-30). **No desplegado aún en `srv-sslpanel`** | B (deploy/ejecución con ventana) | Desplegar script y ejecutar/verificar un respaldo real |
| 3 | Copia externa del respaldo reciente | **Parcial / bloqueada por acceso** | Copia vigente en `D:\respaldo`: `gamea-stepca-20261224-044618.tar.gz.gpg`. Los respaldos nuevos están en `/var/backups/gamea-pki` (`root`-only); falta ejecutar `scripts/exportar-respaldo.sh` y limpiar el directorio de tránsito | B (ventana con `sudo`) | Exportar tras el nuevo respaldo y verificar hash |
| 4 | Restauración/DR del panel v3 | **Parcial** | Incluido en `verificar-respaldo.sh` con SQLite; documentado en `docs/11`, `docs/12`, `docs/19`; sin simulacro de restauración del panel en host | B/C (ventana) | Probar restauración aislada de `admin-data/` y `host-config/` |
| 5 | Panel `/admin` v3: consulta, salud, solicitudes y hosts locales | **Hecho** | Desplegado/validado 2026-12-27 (`docs/30`); `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`; verificación visual 2FA confirmada por el operador el 2026-12-28 | C | Mantener y revisar cambios con CI |
| 6 | Emisión, renovación y revocación directa desde `/admin` | **No iniciado / bloqueado por decisión** | Requiere provisioner JWK dedicado, custodia de clave, política y prueba permitida/denegada. El panel v3 solo registra/aprueba solicitudes y genera comandos `step` | C/D | Decisión expresa del operador y diseño de custodia antes de codificar |
| 7 | Captura de CSR en el formulario de solicitudes | **Repo / pendiente host** | Implementado 2026-12-30 en `auth/app-admin/app.py` (columna `csr`, migración para bases existentes, validación PEM con límite 16 KiB), `templates/dashboard.html` (campo opcional y detalle) y pruebas (`test_request_csr_optional_validation_and_persistence`, `test_legacy_requests_db_migration_adds_csr`). `pytest` `25 passed, 1 skipped`. Commit `a2e5a0d`; CI run `52671292728` `success`. No desplegado en `srv-sslpanel`; el CSR no se firma desde el panel | B (sin tocar la CA); despliegue del panel: C con ventana | Desplegar el panel actualizado cuando se autorice ventana y verificar migración/UI |
| 8 | Auditoría central de emisión/renovación/distribución desde clientes (prueba 16) | **Parcial** | `/data/audit.log` cubre accesos y acciones del panel; PostgreSQL conserva `x509_certs` y revocaciones. La emisión/renovación/distribución por CLI desde clientes no queda en un log central | B/C | Diseñar correlación con logs de `step-ca`/scripts o registro de auditoría de despliegue; requiere decisión operativa |
| 9 | Cuentas nominales adicionales, MFA y prueba de baja | **Parcial / diferido por decisión** | `cponce` (`pki-admins`) con TOTP y 2FA verificado; recuperación break-glass documentada. La lista nominal fue diferida por el operador; falta prueba de baja/revocación | C (humana) | Retomar cuando el operador apruebe la lista nominal |
| 10 | SSH, acceso temporal y hardening | **Hecho** | `PasswordAuthentication no`; cuenta `certificado` retirada; `cponce` con clave; `root` solo con clave de Coolify; `fail2ban`/`auditd` activos (`docs/29` §10) | C/D | Sin acción; no reintroducir contraseña sin decisión expresa |
| 11 | Monitor de salud y avisos | **Hecho (local) / SMTP bloqueado** | Timer cada 6 h, deduplicación, historial y reintento en `notify-pending.log` (`docs/21`). `NOTIFY_CMD` desactivado por timeout SMTP `25/465/587` | B/C; bloqueo externo | Configurar `NOTIFY_CMD` cuando Redes confirme relay/credenciales |
| 12 | Respaldo de configuración/estado del monitor | **No iniciado (opcional)** | `backup.sh` no incluye `monitor.env`, `smtp.pass` ni `/var/lib/gamea-pki-monitor`; el estado es reconstruible, pero perder configuración/secretos complica DR | B | Decidir si se amplía `host-config/` y el respaldo del estado del monitor |
| 13 | `step-ca 0.31.1` y CVEs Go embebidos | **Bloqueado upstream** | Última estable `v0.31.0`; `v0.31.1-rc1` prerelease; residuo de 5 críticas/34 altas aceptado con excepción temporal | C | Actualizar solo cuando exista estable y probar en ventana |
| 14 | `crlDistributionPoints` en certificados hoja | **Bloqueado por limitación de `step-ca 0.31.0`** | CRL operativa y regenerada al revocar; hojas sin `crlDistributionPoints` (`docs/26` §2) | C/D | Requiere soporte upstream/plantilla X.509 o reemisión gradual con decisión |
| 15 | DNS público, NAT, Cert Warden y `acme-dns` (bloque 4) | **Bloqueado externo** | `ssl.ca.elalto.gob.bo` NXDOMAIN público; IP pública/NAT entrante y mecanismo DNS-01 sin confirmar (`docs/26`, `docs/27`) | C; red | Confirmación del administrador de red antes de desarrollar/desplegar |
| 16 | Distribución Linux/Windows: prueba real en staging/IIS | **Parcial / bloqueado** | Scripts corregidos, parser PS 5.1 `PASS`, renovación Linux aislada `PASS=33`; SIREGAR `172.16.0.41:9000/443/3389` sin respuesta; falta host Linux de staging con Nginx/Apache/systemd reales | B/C; bloqueo externo | Prueba real cuando existan accesos/recursos |
| 17 | Repositorio privado | **Bloqueado por API de Coolify 4.7.13** | La API rechazó `422` Deploy Key/`git_https_*` sobre app existente; repo sigue público. Requiere UI/GitHub App o migración; alternativa sanitizar historial | C/D | Configurar desde UI en ventana o decidir sanitización |
| 18 | Matriz de 17 pruebas | **Parcial** | `docs/13`: cumplidas con evidencia local/producción 1, 3, 5, 7 y 15 aislada; pendientes por bloqueos externos 2, 4, 8, 9, 11, 13 y partes reales de 6, 10, 12, 14; 16 parcial | A/B/C | Ejecutar pendientes cuando se desbloqueen accesos/ventanas |
| 19 | Deriva documental (v1/v2, 2FA, passphrase, monitor, solo lectura) | **Repo / pendiente host no aplica** | Corregidos `docs/11`, `12`, `13`, `19`, `20`, `24`, `25`, `auth/app-admin/README.md`, comentarios de `app.py`/`docker-compose.yml` y plantilla | A/B | Revisar en el próximo cambio de documentación |
| 20 | CI de GitHub Actions | **Hecho** | Workflow con `pytest`, `py_compile`, `bash -n`, pruebas de renovación/exportación/respaldo y parser PS 5.1; run `52670339919` sobre el commit `3fc7f60` (2026-12-30T03:22Z): `success` | A/B | Mantener el nuevo paso `test-backup.sh` en cada cambio |

---

## 3. Clasificación por tipo de bloqueo

### 3.1 Hecho y verificado

- Plataforma Ubuntu 24.04, kernel `6.8.0-163-generic`, Coolify/Traefik/Docker,
  hardening SSH, `fail2ban`, `auditd`, NTP y firewall IPv4/IPv6.
- CA `step-ca 0.31.0`, PostgreSQL 16, política en PostgreSQL, CRL operativa,
  rotación de intermedia en laboratorio aislado (`PASS=8 FAIL=0`).
- Portal HTTPS con renovación y panel `/admin` v3 detrás de Authelia con 2FA;
  solicitudes y hosts locales desplegados y validados visualmente.
- Respaldo cifrado CA/DB/Authelia, simulacros DR, monitor con historial y
  reintento de avisos pendientes, copia externa hasta `2026-12-24`.
- CI en GitHub Actions con ejecuciones `success` previas al último cambio.

### 3.2 Desarrollable ahora sin `root` ni cambios en producción

1. **Desplegar el respaldo actualizado** es el único paso inmediato para cerrar
   la brecha de continuidad; requiere ventana autorizada con `sudo` (clase B).
2. **Captura de CSR** en el formulario/API de solicitudes, con validación PEM y
   pruebas aisladas (clase B; no toca la CA).
3. **Auditoría central de emisión/renovación/distribución**: diseñar el punto de
   registro (logs de `step-ca`, scripts de cliente o webhook) y añadir pruebas;
   requiere decisión operativa antes de alterar clientes.
4. **Ampliar respaldo a configuración/estado del monitor** si se considera
   necesario para DR (clase B, opcional).
5. **Mantener pruebas y documentación alineadas** con cada incremento.

### 3.3 Requiere ventana, `root` o decisión clase C/D

- Desplegar/ejecutar el respaldo actualizado y validarlo en `srv-sslpanel`.
- Exportar el respaldo reciente a almacenamiento externo y limpiar el tránsito.
- Simulacro de restauración del volumen `pki-admin-data` y verificación de
  solicitudes/hosts/auditoría.
- Emisión/renovación/revocación directa desde `/admin` (provisioner dedicado y
  custodia de clave).
- Cuentas nominales adicionales y prueba formal de baja/revocación Authelia.
- Sanitización del historial del repositorio o migración para repo privado.

### 3.4 Bloqueado por terceros/red

- SMTP institucional (`25/465/587` timeout) y credenciales.
- SIREGAR `172.16.0.41` (`9000/443/3389` sin respuesta) y prueba real
  Windows Server/IIS; staging Linux con Nginx/Apache/systemd reales.
- DNS público/NAT y mecanismo DNS-01 para Cert Warden/`acme-dns`.
- `step-ca 0.31.1` estable y `crlDistributionPoints` en hojas.
- API de Coolify 4.7.13 para asociar Deploy Key/GitHub App a la app existente.

---

## 4. Riesgos residuales y observaciones

1. **Copia en caliente de SQLite:** `admin-requests.db` se copia junto con
   `-wal`/`-shm`; la verificación detecta corrupción, pero para consistencia
   total conviene detener el panel durante una ventana de respaldo o usar una
   copia consistente de SQLite.
2. **Secreto fuera del volumen:** `admin-db.pass` y `root_ca.crt` se incluyen
   en `host-config/` dentro del archivo cifrado; nunca deben publicarse fuera
   del respaldo. El script falla si el panel está activo y falta el secreto.
3. **Respaldo vigente en host:** el timer diario sigue usando el script anterior
   hasta que se despliegue el cambio; no asumir que el próximo `.gpg` ya
   contiene `admin-data/`.
4. **Copia externa:** la copia externa más reciente sigue siendo del
   `2026-12-24`; el respaldo diario nuevo está en directorio `root`-only. Sin
   copia externa verificada no hay DR completo.
5. **Monitoreo:** el estado y la configuración del monitor (`monitor.env`,
   `smtp.pass`, `/var/lib/gamea-pki-monitor`) no están incluidos en el respaldo
   actual; es un residual menor a decidir.
6. **Emisión directa:** no debe habilitarse sin provisioner dedicado, custodia
   de clave, pruebas de permisos y decisión expresa del operador.

---

## 5. Validación local ejecutada (2026-12-30)

- `bash -n` sobre `scripts/*.sh`: OK.
- `bash scripts/test/test-backup.sh`: `PASS=19 FAIL=0` (docker/gpg simulados;
  incluye panel, rechazo sin secreto, respaldo legado y SQLite corrupta).
- `bash scripts/test/test-exportar-respaldo.sh`: `PASS=12 FAIL=0`.
- `bash linux/test/test-renovar.sh`: `PASS=33 FAIL=0`.
- `python -m pytest auth/app-admin/tests -q`: `23 passed, 1 skipped` (con
  dependencias de `requirements.txt` en un directorio temporal; el entorno
  local no las tenía instaladas globalmente). **Tras implementar la captura de
  CSR (mismo 2026-12-30):** `25 passed, 1 skipped`; `py_compile` OK y
  `test-backup.sh` `PASS=19 FAIL=0`. Commit `a2e5a0d` en `main`; CI run
  `52671292728` `success`.
- `python -m py_compile scripts/notificar-smtp.py auth/app-admin/app.py`: OK.
- Parser Windows PowerShell 5.1 sobre `windows/*.ps1`: `PASS` en los tres
  scripts.
- CI en GitHub Actions: run `52670339919` sobre el commit `3fc7f60`
  (2026-12-30T03:22Z), jobs Linux y parser Windows PowerShell 5.1:
  `success`.

> Estas pruebas son locales/aisladas y de CI; no sustituyen la ejecución real
> en `srv-sslpanel`.

---

## 6. Próximo paso recomendado

1. ~~Revisar y publicar el cambio en `main` y confirmar CI.~~ **Hecho
   2026-12-30:** commit `3fc7f60` publicado; run `52670339919` en `success`.
2. En una ventana autorizada con `sudo` en `srv-sslpanel`:
   - actualizar `/root/gamea-pki` al commit publicado;
   - ejecutar un respaldo manual o el servicio `gamea-pki-backup.service`;
   - verificar el `.sha256` y ejecutar `scripts/verificar-respaldo.sh` sobre el
     nuevo archivo (debe reportar `admin-data` y `admin-requests.db íntegra`);
   - exportar el respaldo a `D:\respaldo` con `scripts/exportar-respaldo.sh` y
     comparar SHA-256; limpiar el directorio de tránsito.
3. Si se confirma, actualizar `docs/11`/`docs/13` con la evidencia del host.
4. **Captura de CSR:** implementada y probada en el repositorio el 2026-12-30
   (clase B, sin tocar la CA); queda pendiente desplegar el panel actualizado
   en ventana autorizada. El operador puede decidir si el siguiente desarrollo
   es la auditoría central de emisión/renovación/distribución (requiere diseño
   operativo) o el respaldo de configuración/estado del monitor (opcional).
