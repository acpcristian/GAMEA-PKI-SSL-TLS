# 20. Estado consolidado de pendientes

> **Ventana de kernel ejecutada y validada 2026-12-28 (`docs/18`):** kernel
> `6.8.0-163-generic` en ejecución; post-check final
> `2026-12-28T18:14:24Z` **`FAIL=0 WARN=0`**; sin reinicio pendiente; CA,
> PostgreSQL, portal, Authelia, panel, `coolify-db`, `coolify` (`healthy`,
> local `302`) y `coolify-proxy-error-pages` operativos; endpoints y NTP OK.
> Respaldo previo `gamea-stepca-20261228-161547.tar.gz.gpg`; evidencia
> `/var/backups/gamea-pki/ventana-kernel-20261228T161545Z/`. Versiones
> confirmadas: kernel/headers `6.8.0-163.163` y `linux-firmware
> 20240318.git3b128b60.0ubuntu3.1`. **Incidencia recuperada:** en el primer
> post-check `coolify-db` quedó `exited (128)` por colisión de su IP estática
> `10.0.1.3` con `gamea-pki-admin`; se liberó la IP, `coolify-db` arrancó
> `healthy` y `gamea-pki-admin` se reconectó en `10.0.1.5` con alias
> preservados. `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`.
> **Corrección permanente ejecutada 2026-12-28T18:42:05Z (`docs/29` §9):**
> repo desplegado en `4a6a0ae`; compose del panel fijado a `10.0.1.5` y de
> Authelia a `10.0.1.7`; inspección previa 7/8 estáticas y solo
> `gamea-pki-admin` con `ipam=invalid IP`; reconectado con `--ip 10.0.1.5` y
> alias preservados; inspección final 8/8 con `ipam` correcto; 11 contenedores
> activos; `coolify-db`/`coolify`/`gamea-pki-admin` `healthy`;
> `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`; post-check `18:42:44Z`
> **`FAIL=0 WARN=0`**; evidencia
> `/var/backups/gamea-pki/red-coolify-20261228T184205Z/`. La colisión de IP en
> `coolify` queda cerrada.

> **Cierre de acceso temporal y endurecimiento SSH 2026-12-29T12:49:29Z (`docs/29` §10):**
> clave pública del operador (`gamea-pki-admin@ssl.ca`, `SHA256:0+V1…`)
> instalada y validada en `cponce` (`0600 cponce:cponce`); `PasswordAuthentication no`
> mediante `/etc/ssh/sshd_config.d/10-gamea-password-auth.conf` (efectivo
> `passwordauthentication no`, `pubkeyauthentication yes`,
> `permitrootlogin without-password`; `systemctl reload ssh.service` OK; login
> por contraseña rechazado desde la estación). `root` conserva solo la clave de
> Coolify tras restaurar byte a byte el respaldo de la clave temporal de ventana.
> Cuenta temporal `certificado` retirada con `userdel -f -r` (`rc=0`), sin
> referencias en `passwd`/`group`/`shadow`/`gshadow`, home eliminado, sin
> procesos, crontab ni lingering. `/tmp/gamea-export-20261224T041435Z` ya estaba
> ausente antes de la ventana (no requirió borrado). `validar-app-admin.sh`
> `OK=30 WARN=0 FAIL=0`; 11 contenedores sanos; CA `0.31.0` `/health ok`;
> Coolify MCP `gamea-step-ca` `running:healthy`. Evidencia
> `/var/backups/gamea-pki/cierre-acceso-20261229T124929Z/` (`acciones.log`,
> `sha256sums.txt`).

> **Revalidación de solo lectura 2026-12-29T12:58–13:06Z:** desde
> `srv-sslpanel` (SSH `cponce`), kernel `6.8.0-163-generic`; unidades
> `gamea-pki-monitor.service` (`12:24:28Z`), `gamea-pki-backup.service`
> (`03:38:40Z`) y `gamea-pki-portal-tls.service` (`04:26:37Z`) con
> `Result=success`/`ExecMainStatus=0`; portal HTTP/HTTPS `200`, CA `0.31.0`
> `/1.0/version` y `/health` `ok`; cuenta `certificado` ausente;
> `/etc/gamea-pki/monitor.env` y `/var/backups/gamea-pki` son `root:root` no
> legibles por `cponce`. Siguen sin conexión desde el servidor SIREGAR
> `172.16.0.41:9000/443/3389` y SMTP `correo.gamea.gob.bo:25/465/587`; desde
> la estación SIREGAR solo responde TCP `80` (`9000/443/3389` cerrados),
> `correo.gamea.gob.bo` responde `25/443` (`465/587` cerrados),
> `ssl.ca.elalto.gob.bo` sigue NXDOMAIN en `1.1.1.1` y NS
> `ns1.elalto.gob.bo`/`ns.gamea.gob.bo`. Upstream: última release estable
> `step-ca v0.31.0`; `v0.31.1-rc1` continúa como prerelease (Docker Hub sin
> `0.31.1` estable). Copia externa `D:\respaldo`: último
> `gamea-stepca-20261224-044618.tar.gz.gpg` con `.sha256` coincidente
> (`e7ff35f4eb5d…`), sin actualizar desde el 2026-12-24 porque el respaldo
> diario reciente está en directorio `root`-only; la copia requiere al
> operador. Estación local: PowerShell 5.1, sin IIS (`W3SVC`/`appcmd.exe`
> ausentes), sin `step`, Docker detenido, WSL solo `docker-desktop` detenido y
> `gh` sin sesión; no permite prueba real Windows Server/IIS ni staging Linux.
> Se rotaron los cuatro secretos manuales de webhook de la app Coolify (sin
> cambios de contenedores; app `running:healthy`).

> **Repositorio privado — intento revertido 2026-12-29:** se confirmó acceso
> administrador de GitHub (`acpcristian`), se creó una deploy key read-only y
> una clave privada en Coolify, pero la API de Coolify `4.7.13` rechazó (`422`)
> asignar `private_key_uuid` a la app existente y usar `git_https_*` para
> `github.com` (la app pública se clasifica como `source`; Coolify exige
> GitHub App o cambio a Deploy Key desde la UI). Se eliminaron la deploy key
> de GitHub (`174872569`), la clave privada de Coolify y los temporales; el
> repositorio permanece público (`private=false`, 0 forks) y sin claves de
> deploy. Para privatizar: configurar Deploy Key/GitHub App en la UI de
> Coolify (o ventana de migración de app) y luego cambiar la visibilidad;
> alternativa: sanitizar el historial (clase D).

> **Ventana clase C ejecutada 2026-12-24T04:46–05:04Z (`docs/29`):**
> actualización de paquetes (154 actualizables al inicio; 4 de kernel/firmware
> retenidos para ventana separada) y Docker `29.10.2` / containerd `2.4.3`
> (`systemd 255.4-1ubuntu8.19`, `fwupd 2.0.20`); `fail2ban 1.0.2` y
> `auditd 3.1.2` instalados y activos; jail `sshd` con `nftables` probada con
> ban/unban y 11 reglas de auditoría cargadas; SSH endurecido (X11 off,
> `MaxAuthTries 4`, `LoginGraceTime 30`, keepalive, root `without-password`).
> **`PasswordAuthentication yes` se mantiene** porque no hay clave persistente
> de operador validada (luego deshabilitado el 2026-12-29, ver bloque superior
> y `docs/29` §10). Tras el reinicio de Docker se corrigió la colisión de IP de
> `coolify-proxy-error-pages` (`10.0.1.2`); los 11 contenedores quedaron
> activos/sanos y `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`. Respaldo previo
> `gamea-stepca-20261224-044618.tar.gz.gpg` verificado (`--restore-test`: 2/1) y
> copiado a `D:\respaldo` con hash coincidente. **Pendientes al cierre de esa
> ventana (atendidos después):** reboot por `libc6`/`apparmor` y
> kernel/firmware `6.8.0-163` (ventana de kernel del 2026-12-28);
> `PasswordAuthentication no` tras validar clave y retiro de la cuenta temporal
> `certificado` (2026-12-29, `docs/29` §10); `/tmp/gamea-export-20261224T041435Z`
> ya ausente antes de la ventana del 2026-12-29 (no requirió borrado). Evidencia
> de la ventana: `/var/backups/gamea-pki/ventana-clase-c-20261224T0451Z/`.

> **Actualizado 2026-12-23:** simulacro DR cronometrado aislado
> (`scripts/simulacro-dr.sh`) con `RTO=16s`, `RPO=80001s` (~22h13m21s) y
> restauración Authelia PASS; prueba de integración de renovación contra la CA
> real con `nginx`/`systemctl` simulados y certificados de prueba revocados;
> `linux/test/test-renovar.sh` `PASS=33 FAIL=0`; laboratorio aislado de rotación
> de intermedia `PASS=8 FAIL=0`; corregido `windows/renovar-certificado.ps1`
> (orden de flags de `step ca renew`, precondiciones, RNG y limpieza) con parser
> Windows PowerShell 5.1 `PASS` en los tres scripts `windows/*.ps1`. Queda
> pendiente el host Linux de staging con Nginx/Apache/systemd reales, la prueba
> real en Windows Server/IIS, la réplica externa institucional y las decisiones
> humanas/red indicadas abajo. Checklist para el administrador de red:
> `docs/27-checklist-red-pendientes.md`.
>
> **Auditoría de solo lectura 2026-12-24T04:13Z:** `scripts/auditoria-readonly.sh`
> confirmó contenedores `gamea-*` sanos, CA `/health` `ok` y versión `0.31.0`,
> `root_ca_key` ausente, `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`, y monitor
> y respaldo con `Result=success`/`ExecMainStatus=0`. El respaldo diario
> `gamea-stepca-20261224-034132.tar.gz.gpg` pasó `sha256sum -c`,
> `--restore-test` (`provisioners=2`, `authority_policies=1`, advertencia ya
> conocida por ausencia de `db.sqlite3-wal`) y `prueba-restauracion.sh`
> (B2a/B2b/B2c/B3 PASS); se copió a `D:\respaldo` con SHA-256 coincidente.
> Observaciones de seguridad del estado previo a la ventana clase C del
> 2026-12-24 (resueltas parcialmente después): `passwordauthentication yes`,
> `fail2ban` y `auditd` inactivos; actualizaciones de paquetes y Docker
> `29.10.2` pendientes de ventana. Los bloqueos de red siguen vigentes.
> `auditoria-9000.sh` (2026-12-24T04:24Z): 17 intentos nuevos a `9000` en 7 días,
> todos desde `172.16.230.5`; sin conexiones establecidas ni orígenes no
> autorizados. `monitor-salud.sh --dry-run`: `FAIL=0 WARN=1` (solo aviso de 30
> días de `:443`, que vence `2027-01-11`); `gamea-pki-portal-tls.service`
> diario `success` y aún sin renovación (>15 días). Sin unidades fallidas ni
> contenedores `exited`. Simulacro DR aislado con el respaldo
> `20261224-034132` (2026-12-24T04:40:40Z–04:40:59Z): `RTO=18s`, `RPO=3546s`
> (~59m6s), `provisioners=2`, `authority_policies=1`, emisión de prueba
> verificada, sin contenedores/redes residuales y producción sana (`health ok`,
> `0.31.0`).
>
> **Revisión de solo lectura 2026-12-23 (tarde):** `step-ca 0.31.1` sigue solo
> como `rc1` en Docker Hub (última estable `0.31.0`); Auto Deploy de
> `gamea-step-ca` confirmado desactivado (evento de auditoría
> `2026-12-23T05:45:03Z`, campo `is_auto_deploy_enabled`); app `running:healthy`.
> **Escaneo vigente confirmado (2026-12-23T21:38Z):** el despliegue
> `oprzudmdeytnmpjjyaqlwrfo` (18:15Z) reutilizó las imágenes construidas para
> `5f0b5d6` (`force_rebuild=false`; log `Images found with the same Git Commit SHA
> and build inputs. Build step skipped`), por lo que los escaneos nativos de
> 13:54–13:59Z corresponden a las imágenes vigentes: CA `update_available`
> (46 problemas: 9 C / 37 H, 0 explotados), portal y PostgreSQL `ok`, sin
> despliegues abiertos. La rama `fix/panel-huella-revocados-auditoria` (4
> commits sobre `main`) pasa la validación local: `auth/app-admin/tests`
> `14 passed, 1 skipped`, `linux/test/test-renovar.sh` `PASS=33 FAIL=0`,
> `bash -n` OK en scripts y parser Windows PowerShell 5.1 `PASS` en
> `windows/*.ps1`. La matriz de estado de las 17 pruebas quedó en `docs/13`.
> El pendiente 9 se ejecutó en la ventana del 2026-12-23 (ver fila 9 y
> `docs/28` §8): panel desplegado y validado técnicamente
> (`OK=30 WARN=0 FAIL=0`); el portal ya estaba en `5f0b5d6` por el despliegue
> previo `oprzudmdeytnmpjjyaqlwrfo` y la página viva trae
> `step certificate fingerprint`. El operador confirmó las seis comprobaciones
> visuales con sesión 2FA el 2026-12-23T20:15Z; el pendiente 9 queda cerrado.

> Actualizado 2026-12-22 con el cierre del bloque **1.4** (red `coolify`
> recreada sin IPv6, `upgrade.sh` parcheado), **3.1** (política activa en
> PostgreSQL, dominios institucionales permitidos, externos/IP SAN/wildcards
> denegados; ACME interno sigue deshabilitado), **3.2 parcial** (CRL activa y
> regenerada al revocar; `crlDistributionPoints` en hojas pendiente por
> limitación de step-ca `0.31.0`) y **4.1** (auditoría de red/DNS/NAT; NAT
> entrante y DNS-01 aún sin confirmar), con evidencia en `docs/26`. Se
> revalidó el bloque **2.2** tras la recreación de red (`validar-app-admin.sh`
> `OK=30 WARN=0 FAIL=0`). También se preparó el bloque **5.2** en repositorio
> (script de renovación con validación/rollback, instalador, unidades systemd
> y prueba aislada `PASS=31 FAIL=0`; falta prueba en host Linux de staging) y se
> verificó el 2026-12-22 que `step-ca 0.31.1` sigue solo como `rc1` (sin
> estable). Se generó y verificó el respaldo fresco posterior a
> política/CRL (`gamea-stepca-20261222-043622.tar.gz.gpg`; `--restore-test` con
> `provisioners=2`, `authority_policies=1`, `crl.enabled=true`) y se copió a
> `D:\respaldo` con hash coincidente (`docs/11`). También se registra el cierre del bloque 2.2
> (`/admin` v2 de solo lectura con inventario PostgreSQL, salud, auditoría
> exportable y raíz descargable; `docs/25`), la validación de la passphrase
> nueva de `clientes`
> y la destrucción de la copia temporal anterior, además del cierre de la
> ventana `step-ca 0.30.2 → 0.31.0`, la rotación de la passphrase del
> provisioner `clientes`, el retiro verificado de la clave SSH temporal y el
> escaneo nativo posterior completado (`docs/23` §11). Actualizado 2026-12-21 con la
> verificación por Coolify MCP: escaneo nativo
> completado, deriva de versiones de plataforma (Coolify `4.7.13`, Traefik
> `3.8.3`), digests fijados en repositorio y preparación de la ventana
> `step-ca 0.31.0` (`docs/23`, rama `ventana/step-ca-0.31.0`). Actualizado
> 2026-12-18 con la evidencia de verificación del respaldo, el
> simulacro de restauración de Authelia, la copia externa en `D:\respaldo`
> (`docs/11`), la aplicación de la etapa 2 de firewall, el 2FA de Coolify
> confirmado por el operador, la confirmación de `NOTIFY_CMD` desactivado en el
> host y la decisión de diferir la lista nominal de cuentas. Actualizado
> 2026-12-17 tras el cierre
> completo de A17 (`Remote-Name`/`Remote-Email` evidenciados), el redeploy del
> panel, la limpieza clase D de restos y la instalación del monitor en host
> (`docs/16` §14.8, `docs/17` §4/§7, `docs/21`). Clasificación según `AGENTS.md` §3.
> Solo se marca «hecho» lo que tiene evidencia verificable; lo demás indica
> exactamente qué falta, quién puede ejecutarlo y con qué autorización.

## 1. Pendientes inmediatos de autenticación y panel

| # | Pendiente | Clase | Estado | Quién / cómo |
|---|---|---|---|---|
| 1 | Evidencia de `Remote-Name` y `Remote-Email` (A17 completo) | C (redeploy) + A (verificación) | **Hecho 2026-12-17T02:39:53Z.** Panel redeplegado el 2026-12-17T02:29Z; tras acceso del operador con 2FA, `PANEL_VIEW` (02:39:37Z) y `ME_READ` (02:39:53Z) en `/data/audit.log` registraron `user`, `name`, `email`, `groups` e IP. `validar-app-admin.sh`: `OK=27 WARN=0 FAIL=0`, `Remote-* en auditoría: ME_READ user=cponce name=ok email=ok groups=ok` | Cerrado; evidencia en `docs/16` §14.8 y `docs/17` §4 |
| 2 | Limpieza de restos `authelia-*` y `apply-*.log` | D | **Hecho 2026-12-17 (antes de 02:46Z).** Respaldo `gamea-stepca-20261216-033654.tar.gz.gpg` reverificado (checksum OK; contiene `authelia/users.yml`, `db.sqlite3` y `secrets/`) y borrado con `limpiar-restos.sh --apply` de los 4 directorios `authelia-20261213T*` y los 2 logs `apply-authelia-20261213T*.log` autorizados. Los respaldos generales permanecen intactos | Cerrado; no hay reversión (el respaldo general se conserva). Evidencia en `docs/17` §7 |
| 3 | Cuentas nominales con MFA y recuperación offline | C | **Parcial; lista diferida 2026-12-18.** `cponce` (`pki-admins`) con TOTP y login 2FA verificado. Authelia 4.39 no emite códigos de recuperación: la recuperación es `authelia storage user totp delete <usuario>` desde el servidor (break-glass registrado). Por decisión del operador se omite por ahora la lista nominal y no se crean más cuentas | Cuando se retome: definir lista nominal, crear/actualizar entradas en `users.yml` y enrolar TOTP presencialmente con `auth/scripts/enrolar-totp.sh <usuario>` (el URI solo sale por `/dev/tty`) |
| 4 | Probar baja/revocación de usuario | B/C | **Pendiente.** Ya probados logout, expiraciones (A10/A11), fuerza bruta (A7–A9) y break-glass (A15) | En ventana con un usuario de prueba nominal: retirar de `users.yml`, recrear Authelia (`docs/17` §8.1), revocar sesiones/TOTP con el CLI y documentar en la matriz `docs/17` |
| 5 | Identidad LDAP/AD vs. local | Decisión | **Decidido 2026-12-17: identidad local** (Authelia `users.yml`) para Fase 1; LDAP/AD se evalúa en una fase posterior | Operador/responsable; no se configura LDAP/AD por ahora |
| 6 | SMTP vs. recuperación manual | Decisión | **Decidido 2026-12-17: SMTP institucional** como primer canal; **configuración postergada** hasta contar con credenciales verificadas. La recuperación manual/break-glass se conserva. Helper `scripts/notificar-smtp.py` y plantilla `linux/systemd/monitor.env.example` preparados; `NOTIFY_CMD` debe permanecer desactivado hasta probar el envío. **2026-12-22:** el operador indicó la cuenta institucional; se cargó configuración provisional en `/etc/gamea-pki/monitor.env` (respaldo `/var/backups/gamea-pki/monitor.env.pre-smtp-20261222T125320Z`) con relay candidato `correo.gamea.gob.bo:587` STARTTLS y la cuenta como usuario/remitente/destinatario. La contraseña se cargó en `/etc/gamea-pki/smtp.pass` (`600 root:root`, 8 bytes); el helper falla antes de conectar si falta la contraseña (commit `51692a3`). Prueba `--test` ejecutada: `ERROR SMTP: timed out` (`SMTP_TEST_RC=1`); `correo.gamea.gob.bo:443` responde HTTP 200, pero `25/465/587` siguen sin respuesta desde `srv-sslpanel`. `NOTIFY_CMD` permanece desactivado; no se envió ningún correo | Confirmar con el administrador de red el relay/egreso SMTP (o un relay interno alternativo); repetir `--test` y solo con entrega verificada activar `NOTIFY_CMD` |
| 7 | Aprobación expresa para funciones administrativas más allá de lectura | C | **Parcial.** Panel v2 de solo lectura desplegado en ventana autorizada (2026-12-22, commit `1cd1909`, `docs/25`): inventario real, salud, auditoría exportable y raíz descargable. **2026-12-27:** desplegado panel v3 con solicitudes y hosts locales (aprobación separada, CSRF/Origin, RBAC; `docs/30`), sin provisioner ni emisión/revocación directa. Emisión/renovación/revocación siguen fuera del panel: requieren provisioner dedicado y custodia de clave en el contenedor | **Confirmación visual 2FA confirmada por el operador el 2026-12-28 (`docs/30` §3.4).** No implementar emisión/revocación directa hasta decisión expresa, diseño de custodia y prueba permitida/denegada |
| 8 | Inventario y salud en `/admin` (bloque 2.2 de `docs/24`) | C | **Hecho 2026-12-22.** App v2 desplegada (`gamea-pki-admin:local`, commit `1cd1909`); rol `pki_admin_ro` solo `SELECT` sobre `x509_certs`, `x509_certs_data`, `revoked_x509_certs` (prueba: `17/17/2`; `provisioners` denegado); secreto en `/etc/gamea-pki/admin-db.pass` `0640 root:10001`; inventario real `17` certificados (`5` vencidos, `10` por vencer, `2` revocados, `0` errores de parseo); salud CA/DB/portal/Traefik OK; monitor `8` estados/`15` eventos; RBAC `403`, escritura `405`, sin sesión `302`; `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`. **Regresión 2026-12-22 tras bloque 1.4:** `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`; `readyz` interno `200`; `/admin/api/system/health` e `/admin/api/inventory` `200`; checks de infraestructura OK (salud global `degraded` por certificados históricos/de prueba vencidos) | Cerrado; evidencia en `docs/25` y `docs/26`. Las acciones de escritura (2.3) siguen pendientes de aprobación expresa, CSRF/Origin, provisioner dedicado y custodia |
| 9 | Desplegar las correcciones del 2026-12-23 (huella de la raíz, revocados, estado `degraded`, auditoría rotada) | C | **Desplegado y validado técnicamente 2026-12-23T20:01–20:09Z.** Panel reconstruido/desplegado (`gamea-pki-admin`, `healthy`; rollback `gamea-pki-admin:rollback-20261223T200520Z`); `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`; monitor `Result=success`, `FAIL=0 WARN=1`; huella raíz `7b7e00d9…6038a8` coincide CA/portal/panel; inventario `36` (`15` vencidos, `10` por vencer, `11` revocados = DB); auditoría `42` entradas y export CSV OK; portal ya en `5f0b5d6` por deploy previo `oprzudmdeytnmpjjyaqlwrfo` con `step certificate fingerprint` vivo. Confirmación visual de las 6 comprobaciones con 2FA confirmada por el operador 2026-12-23T20:15Z. **Cerrado** | Evidencia en `docs/28` §8 y `/var/backups/gamea-pki/ventana-panel-20261223T200155Z/`; respaldo `gamea-stepca-20261223-200346.tar.gz.gpg` verificado (`provisioners=2`, `authority_policies=1`) y copiado a `D:\respaldo`; commit `5f0b5d6`; acceso SSH temporal retirado |
| 10 | Desplegar panel v3: flujo Solicitudes (2.3) e inventario Hosts (5.3) | C | **Desplegado y validado 2026-12-27T03:19–03:22Z.** Repo `/root/gamea-pki` en `8edae44`; preflight 12 OK; `desplegar-app-admin.sh --apply` `APPLY_RC=0`; imagen nueva `c126d9dba010`, rollback `gamea-pki-admin:rollback-20261227T032029Z`; `gamea-pki-admin` `healthy`; `/admin/` sin sesión `302`; `/adminX` `200`; `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`; pestañas `Solicitudes` y `Hosts` y rutas `/api/requests` y `/api/hosts` presentes en el contenedor; `verificar-inventario-hosts.sh`: `OK=0 WARN=1 FAIL=1` (certificado del portal vence 2027-01-11 → WARN 14 días; `siregar-app` TCP `172.16.0.41:443` FAIL por bloqueo externo `docs/27`). 11 contenedores activos; CA `0.31.0` `/health ok` | Evidencia en `docs/30` y `/var/backups/gamea-pki/ventana-solicitudes-hosts-20261227T0320Z/`. **Confirmación visual 2FA del operador (2026-12-28):** `/admin/` confirmado con 2FA. La renovación del certificado del portal quedó ejecutada y validada el 2026-12-27T04:26–04:28Z (fila 12) |
| 11 | Clasificar certificados de prueba/diagnóstico y excluirlos de alertas, resumen e inventario visible (opción A) | C | **Desplegado y validado 2026-12-27T03:42–03:43Z.** Repo `/root/gamea-pki` en `198f085`; preflight 12 OK; `APPLY_RC=0`; contenedor `healthy`; rollback `gamea-pki-admin:rollback-20261227T034209Z`; `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`. Catálogo auditado de 33 seriales en la imagen (`/app/cert-meta.default.json`); salud/resumen/alertas e inventario visible solo muestran 3 registros `ssl.ca.elalto.gob.bo` (`expiring=3`, `parse_errors=0`) con `excluded_test=33`; `classification=test` devuelve 33 (solo auditoría), `all` 36, valor inválido `400`; sin cambios en PostgreSQL, CRL, CA ni `/data` | Evidencia en `docs/31` y `/var/backups/gamea-pki/app-admin-20261227T034203Z/`. La limpieza o revocación de los 33 históricos queda fuera de esta opción y requiere clase D con respaldo y autorización separados |
| 12 | Agrupar certificados por dominio en el panel y verificar la renovación automática del portal | C | **Desplegado y validado 2026-12-27T04:00–04:28Z.** Commit `886dd7c` (solo plantilla/pruebas; API conserva una entrada por emisión); preflight 12 OK; `APPLY_RC=0`; contenedor `healthy`; rollback `gamea-pki-admin:rollback-20261227T040031Z`; `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`. El panel muestra una fila por dominio y `Ver N emisiones` desplegable; 19 pruebas unitarias OK. El timer renovó el certificado del portal a las 04:26:43–04:26:49Z (`Result=success`): nuevo serial `333184618387471913170103077260119473888` (`FAA905FAAB73C8FAE936D9F961DF7EE0`), vence 2027-01-26T04:26:46Z, servido por Traefik y respaldado el par anterior; portal/CA/panel sanos; inventario visible con 4 emisiones del mismo CN (`expiring=4`, `excluded_test=33`). Certificados antiguos **no revocados** por decisión documentada (vencen naturalmente 2027-01-08 a 2027-01-11) | Evidencia en `docs/32`, `docs/15` §7 y `/var/backups/gamea-pki/app-admin-20261227T040025Z/`. **Confirmación visual 2FA del agrupado: hecha 2026-12-28** (operador confirmó una fila por dominio). **Umbral revisado en repositorio 2026-12-28:** commit `fc468ae` (aviso 15 días / crítico 7 días configurable, scripts alineados; ver `docs/33`). **Desplegado y validado técnicamente el 2026-12-28 (fila 13).** |
| 13 | Desplegar y validar el umbral de vencimiento 15/7 en panel y scripts | B/C | **Desplegado y validado técnicamente 2026-12-28T13:30–13:42Z.** Repo `/root/gamea-pki` en `210cc93` y luego `85af65e` (fast-forward desde `c3d5cf7`; no rastreados `scripts/__pycache__/` y `ssh-backup/` preservados). Preflight 12 OK; respaldo `/var/backups/gamea-pki/app-admin-20261228T133040Z/`; rollback `gamea-pki-admin:rollback-20261228T133046Z`; contenedor `healthy`; `readyz` 200; `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`; portal/CA `200` y CA `0.31.0`; contenedor `EXPIRY_WARN_DAYS=15`, `EXPIRY_CRIT_DAYS=7` y marcador `expiry_warn_days` ×2 en plantilla; `monitor-salud.sh --dry-run` `FAIL=0 WARN=0` (`RESUELTO (antes warn:30)`) y corrida real `Result=success`, `ExecMainStatus=0`, `state.tsv` con `cert:ssl.ca.elalto.gob.bo:443 ok 2026-12-28T13:42:27Z` | Evidencia en `docs/33` §6. **Confirmación visual 2FA del operador (2026-12-28):** `/admin/` confirmado con 2FA; se cierra la comprobación de umbrales e inventario (`thresholds={"expiring_days":15,"critical_days":7}`; nuevo `active`, antiguos `expiring`) |

## 2. Pendientes operativos del servidor (verificación en `srv-sslpanel`)

Estos puntos dependen de ejecución en `srv-sslpanel`; los scripts ya están en el
repositorio. El 2026-12-23 se usó acceso administrativo temporal para ejecutar
pruebas aisladas y lecturas. **Retiro anterior ejecutado 2026-12-23T03:07:31Z:**
se eliminó entonces el usuario temporal `certificado` con `userdel -f -r`
(`rc=0`), junto con su home y grupo primario; no tenía crontab, archivo en
`/etc/sudoers.d` ni datos propios (solo esqueleto de shell). Evidencia:
`/var/backups/gamea-pki/retiro-usuario-certificado-20261223T030731Z.log`;
CA `/health` OK y 5 contenedores `gamea-*` activos tras el retiro.
**Reautorización 2026-12-24:** el operador autorizó acceso con una cuenta
temporal `certificado` (uid 1001, grupo `sudo`) para auditoría y la ventana
clase C. **Cierre 2026-12-29T12:49:54Z (`docs/29` §10):** cuenta temporal
retirada con `userdel -f -r certificado` (`rc=0`), sin referencias, home ni
procesos; `PasswordAuthentication no` efectivo; la cuenta nominal de
administración es `cponce` con la clave pública del operador autorizada y
validada, y `root` conserva solo la clave de Coolify.

| Pendiente | Clase | Referencia / comando |
|---|---|---|
| Ventana clase C de paquetes/Docker y endurecimiento SSH/`fail2ban`/`auditd` | C | **Ejecutada 2026-12-24T04:46–05:04Z; evidencia en `docs/29`.** Docker `29.10.2`, containerd `2.4.3`, `systemd 255.4-1ubuntu8.19`, `fwupd 2.0.20` (corregida la incompatibilidad `libfwupd`/daemon); `fail2ban 1.0.2-3ubuntu0.1` activo con jail `sshd`/`systemd`/`nftables` y ban/unban probado; `auditd 3.1.2` activo con 11 reglas de vigilancia; SSH endurecido (`X11Forwarding no`, `MaxAuthTries 4`, `LoginGraceTime 30`, `ClientAliveInterval 300`, `PermitRootLogin without-password`). `PasswordAuthentication yes` se conserva al no existir clave persistente de operador validada. 11/11 contenedores activos/sanos (corregida colisión de IP de `coolify-proxy-error-pages` tras reinicio de Docker); `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`; CA `0.31.0`, `/health ok`; monitor `--dry-run` `FAIL=0 WARN=1`. Respaldo `gamea-stepca-20261224-044618.tar.gz.gpg` verificado y copiado a `D:\respaldo`. **Cierre posterior:** reboot/kernel atendidos en la ventana de kernel del 2026-12-28 (`docs/18`); `PasswordAuthentication no`, clave del operador en `cponce`, retiro de la cuenta temporal `certificado` y verificación de `/tmp/gamea-export-20261224T041435Z` ausente ejecutados el 2026-12-29 (`docs/29` §10) |
| Cierre de acceso temporal, `PasswordAuthentication no` y limpieza de `/tmp` | C/D | **Ejecutado 2026-12-29T12:49:29–12:50:00Z (`docs/29` §10).** Respaldo `/var/backups/gamea-pki/cierre-acceso-20261229T124929Z/`; clave pública del operador autorizada y validada en `cponce`; drop-in `10-gamea-password-auth.conf` con `PasswordAuthentication no` (`sshd -t` OK, reload `ssh.service`, `sshd -T` `passwordauthentication no`); `root` restaurado solo con clave de Coolify (`cmp` OK; login con clave del operador como `root` denegado); cuenta temporal `certificado` retirada con `userdel -f -r` (`rc=0`, sin referencias/home/procesos/linger); `/tmp/gamea-export-20261224T041435Z` ya ausente antes de la ventana; login por contraseña rechazado (`Permission denied (publickey)`); login con clave `cponce` OK; `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`; CA `0.31.0` `/health ok`; 11 contenedores sanos |
| Primera ejecución real del monitor y revisión de historial | A | **Hecho 2026-12-17T02:51:36Z** (ejecución manual de `gamea-pki-monitor.service`): `status=0/SUCCESS`; `history.log` (152 B) con `WARN` único de `:443` (26 días) y `state.tsv` (360 B) creados. **Primer disparo automático confirmado 2026-12-17T06:24:32Z:** `ExecMainStatus=0`, `Result=success`, `FAIL=0 WARN=1`; próximo disparo `12:21:18Z`. **Prueba manual 2026-12-18T03:53:23Z:** `FAIL=0 WARN=1`, `NOTIFY_CMD` desactivado y sin intento SMTP |
| Simulacro periódico de restauración y copia externa semanal | B/C | **Verificación, simulacro y copia externa hechos 2026-12-18** con `gamea-stepca-20261218-033651.tar.gz.gpg`: `sha256sum -c` OK; `scripts/verificar-respaldo.sh --restore-test` restauró en PostgreSQL temporal (`provisioners=2`); `auth/scripts/prueba-restauracion.sh` dio B2a/B2b/B2c/B3 PASS y producción intacta. Advertencia esperada: el respaldo no incluía `db.sqlite3-wal`; el TOTP de `cponce` sobrevivió. **Copia externa:** `.tar.gz.gpg` y `.sha256` copiados a `D:\respaldo`; `Get-FileHash` coincidió (`4320aba6…41961e`) → `COPIA EXTERNA OK`. **Respaldo fresco 2026-12-18T13:35:25Z:** `gamea-stepca-20261218-133525.tar.gz.gpg` verificado (`sha256sum -c` OK; restore-test `provisioners=2`; advertencia por ausencia de `db.sqlite3-wal`) y copiado a `D:\respaldo`; SHA-256 `d95ffab7…1109125` coincide. **Respaldo fresco 2026-12-22T04:36:22Z (post política/CRL):** `gamea-stepca-20261222-043622.tar.gz.gpg`; `sha256sum -c` OK; `verificar-respaldo.sh --restore-test` (script `678ecd9`) OK: `ca.json crl.enabled=true crl.generateOnRevoke=true crl.idpURL=https://ssl.ca.elalto.gob.bo:9000/1.0/crl authority.enableAdmin=true`, `provisioners=2`, `authority_policies=1`; advertencia por ausencia de `db.sqlite3-wal`; copiado a `D:\respaldo` con `Get-FileHash` SHA-256 `959a913d…884c0a05` coincidente → `COPIA EXTERNA OK`. El respaldo `20261222-040126` es anterior a política/CRL. **Simulacro cronometrado 2026-12-23T02:49:46Z:** `scripts/simulacro-dr.sh` con el respaldo `20261222-043622`: `provisioners=2`, `authority_policies=1`, CA temporal healthy, emisión de prueba verificada, `RTO=16s`, `RPO=80001s` (~22h13m21s), sin restos; Authelia con el mismo respaldo: B2a/B2b/B2c/B3 PASS, producción intacta (`docs/11`). **Respaldo pre-ventana clase C 2026-12-24T04:46:18Z:** `gamea-stepca-20261224-044618.tar.gz.gpg`; `sha256sum -c` OK; `--restore-test` `provisioners=2`/`authority_policies=1`; `crl.enabled=true`/`authority.enableAdmin=true`; copiado a `D:\respaldo` con SHA-256 `e7ff35f4…babe1bd` coincidente (`docs/29`). **Pendiente:** replicar al medio/repositorio externo institucional (fuera de `D:\respaldo`) |
| Verificar/cerrar evidencia de firewall IPv4, logging de `9000` y `CA_CIDRS` | C/A | **Etapa 2 aplicada 2026-12-18T04:33:41Z.** `CA_CIDRS=172.16.100.64/26 172.16.230.5/32 172.16.0.41/32`; se retiraron `10.0.3.5/32`, `10.0.3.1/32` y `10.0.3.3/32` porque corresponden a la red Docker interna `10.0.3.0/24` (portal, bridge, CA y proxy), no a clientes externos. Unidad persistida en `a278ea6`; `systemctl restart gamea-pki-firewall.service` → `Result=success`, `ExecMainStatus=0`; snapshot previo `iptables-filter-20261218T043341Z.rules`; respaldo de unidad `gamea-pki-firewall.service.20261218T043341Z.bak`. Validado: portal HTTP/HTTPS `200`, CA `/health` OK, `GAMEA-PKI6`/`GAMEA-PKI6-IN` activos. Rollback: restaurar unidad previa y reiniciar, o `iptables-restore < snapshot` |
| Quitar `EnableIPv6` de la red Docker `coolify` y recrearla | C | **Hecho 2026-12-22 (bloque 1.4).** Respaldo `/var/backups/gamea-pki/network-coolify-20261222T041952Z`; red recreada id `64e1f1effa7cb8a11287b968e32b44ca306b524ff850815c6de9b5906e886bdb`, `EnableIPv6=false`, IPAM solo `10.0.1.0/24`/gw `10.0.1.1`; 8 contenedores reconectados con IPv4 y alias preservados; `upgrade.sh` línea 62 parcheada para no usar `--ipv6`; `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`; portal/auth/admin/CA OK. El primer intento falló por sintaxis del reenganche y el rollback restauró la red con IPv6 antes del segundo intento exitoso | Cerrado; evidencia y rollback en `docs/26` §4. `gamea-pki-firewall6.service` se mantiene como defensa en profundidad; decisión de repo privado sigue pendiente |
| Revisar/completar política/claims y agregar provisioner ACME con política | C | **Hecho 3.1 el 2026-12-22 (ACME interno sigue deshabilitado).** `enableAdmin=true` hace que step-ca cargue la política desde PostgreSQL (`authority_policies`), no desde `ca.json`; política cargada con `step ca policy authority` y 1 fila activa: `allow.dns` = `step`, `*.elalto.gob.bo`, `elalto.gob.bo`, `*.ca.elalto.gob.bo`, `*.gamea.gob.bo`, `gamea.gob.bo`; `wildcards deny`; sin `allow.ip` (SAN IP denegados). Pruebas: `prueba-politica-20261222b.elalto.gob.bo` emitido/revocado; `example.com` rechazado (`dns name "example.com" not allowed`); `10.0.0.1` rechazado (`ip name "10.0.0.1" not allowed`). `scripts/aplicar-politica.sh` bloquea si `enableAdmin=true`; plantilla actualizada con `step` | Cerrado 3.1; evidencia en `docs/26` §1 y `docs/05`. ACME interno bloqueado por 4.1 (sin DNS público/NAT ni DNS-01) |
| Habilitar CRL y `crlDistributionPoints` | C/D | **Parcial 2026-12-22 (bloque 3.2).** Respaldo `ca.json` `/var/backups/gamea-pki/ca.json.pre-crl-20261222T041613Z`; `crl.enabled=true`, `generateOnRevoke=true`, `cacheDuration=24h`, `renewPeriod=8h`, `idpURL=https://ssl.ca.elalto.gob.bo:9000/1.0/crl`; `/1.0/crl` `200 application/pkix-crl` (DER); CRL inicial `04:16:16Z`, tras revocar `prueba-crl-20261222b...` (serial `5549B163C8067E35005C79DBCB82EB57`) se regeneró `04:16:56Z` y contiene el serial. **Limitación:** step-ca 0.31.0 no emite `crlDistributionPoints` en hojas y la CRL lleva IDP crítico; `openssl verify -crl_check` da `error 44 different CRL scope`. Requiere soporte/plantilla X.509 o CA personalizada y reemisión gradual | CRL operativa; `crlDistributionPoints` en hojas pendiente (limitación upstream/ventana de reemisión). Evidencia en `docs/26` §2 |
| Auditoría de red pública, NAT y DNS autoritativo (bloque 4.1) | A | **Hecho lectura 2026-12-22; pendiente confirmación externa.** Servidor `172.16.100.120/26`, gw `172.16.100.65` ping OK; DNS interno `172.16.100.2` → `ssl.ca.elalto.gob.bo` = `172.16.100.120`; resolver público `1.1.1.1` da NXDOMAIN para `ssl.ca...`; NS públicos: `elalto.gob.bo` → `ns1.elalto.gob.bo`, `gamea.gob.bo` → `ns.gamea.gob.bo`; salida NAT observada (IP pública no registrada en repo); NAT entrante/IP pública institucional sin confirmar; estación interna `172.16.230.5/26` alcanza 80/443/9000 (no prueba NAT público). ACME interno sigue deshabilitado | Evidencia en `docs/26` §3; falta confirmación del administrador de red y mecanismo DNS-01 para 4.2 |
| Repositorio privado / sanitización | C | `docs/14` P1-2. **Bloqueado por limitación de API Coolify 4.7.13 (2026-12-29).** Repo aún público (`private=false`, 0 forks); se probó deploy key y se revirtió todo (repo sin deploy keys, Coolify solo conserva key localhost, temporales eliminados). La API rechaza (`422`) `private_key_uuid` y `git_https_*` para la app GitHub pública existente (`deploymentType=source`); se requiere configurar Deploy Key/GitHub App desde la UI de Coolify (o ventana de migración) antes de cambiar visibilidad, o sanitizar historial (clase D) |
| Imágenes fijadas por digest, escaneo y auto-updates | B/C | **Evaluación manual 2026-12-18** (`docs/22` §1–6) y **ventana de actualización 2026-12-18** (`docs/22` §7). Portal actualizado a `nginx:1.30.9-alpine` fijado por digest (`01568ff`); Grype portal posterior: 1 crítica (`CVE-2026-4738`, corregible), 3 altas corregibles y 1 media. PostgreSQL recreado con `postgres:16-alpine` digest `e764…`; Grype posterior: 0 críticas, 2 altas (1 corregible). Respaldo fresco `gamea-stepca-20261218-133525…` verificado y copiado a `D:\respaldo`. Validación final: contenedores `gamea-*` sanos, portal HTTP/HTTPS 200, CA `/health` 200, `root_ca_key` ausente. **Verificación 2026-12-21 (clase A):** el escáner nativo completó las 3 imágenes — portal `ok`, PostgreSQL `ok`, CA `update_available` (11 críticas / 47 altas, 1 KEV `CVE-2026-111497` en brotli corregible con `apk upgrade`); digests fijados en repo para PostgreSQL (`e764…`) y base de la CA (`0.30.2@a2b178…`); `step-ca 0.31.0` sigue siendo la última estable. Deriva observada: Coolify `4.7.13`, Traefik `3.8.3` (tags flotantes). **Ventana `step-ca` 0.30.2 → 0.31.0 ejecutada 2026-12-22** (`ea2107a`, deploy `pddsn5rcm…`): `/version` `0.31.0`, Grype 61→5 críticas y 297→34 altas (misma base), KEV brotli eliminada, portal 200/200 y monitor `FAIL=0`. Residuo aceptado con excepción del operador: 5 críticas en módulos Go embebidos (`stdlib`, `x/crypto`, `x/net`) hasta que upstream publique `0.31.1` estable. Escaneo nativo de las nuevas imágenes completado 2026-12-22 02:38–02:43Z: CA `update_available` (9 C / 37 H únicas, 46 problemas; antes 11 C / 47 H), portal y PostgreSQL `ok`. **Verificación upstream 2026-12-28:** GitHub `smallstep/certificates` última release `v0.31.0`; Docker Hub solo `0.31.1-rc1`/`0.31.1-rc1-hsm`, sin `0.31.1` estable; el residuo Go persiste |
| Verificar que el `docker_compose` guardado en Coolify coincida con el repositorio | A/B | **Hecho 2026-12-22.** Verificado vía API de Coolify (`GET /api/v1/applications/j68uqracufs0utok9sompah0`, campo `docker_compose_raw`) frente a `docker-compose.yml` de `main`: **paridad idéntica** (solo diferencia CRLF/LF); no requiere redeploy correctivo |
| Rotar la passphrase del provisioner de clientes y confirmar el retiro de la clave SSH temporal | C/A | **Hecho 2026-12-22T02:29–02:30Z.** Provisioner real `clientes` (no existe `certificado`): misma clave (`kid X94e…`) re-cifrada con passphrase nueva y archivo reemplazado atómicamente; emisión/revocación OK, passphrase anterior rechazada, `gamea-pki-portal-tls.service` sin error. Clave SSH temporal `gamea-pki-admin@ssl.ca` (`SHA256:0+V1…`) retirada; solo queda `coolify` (`SHA256:tfZ3…`); `sshd -t` OK y acceso con la clave retirada denegado. Procedimiento corregido en `docs/23` §7.2 y `docs/05`. **2026-12-22:** passphrase nueva validada contra `encryptedKey` de `clientes` (`NEW_PASSPHRASE_OK`); copia temporal anterior rechazada (`OLD_REJECTED`) y destruida con `shred -u`; `secrets-backup/` vacío. Pendiente: distribuir la passphrase nueva a operadores por canal seguro/presencial |
| Confirmar el escaneo nativo de Coolify sobre las imágenes nuevas `ea2107a` | A | **Hecho 2026-12-22 02:38–02:43Z:** portal `ok` (02:43:16Z), PostgreSQL `ok` (02:38:37Z), CA `update_available` (02:41:03Z). Resumen app: 46 problemas (9 C / 37 H), 0 explotados (antes 58: 11 C / 47 H). El residuo es Go embebido; el estado persistirá hasta `0.31.1` estable. Grype manual: 5 C / 34 H / 12 M / 1 B |
| Actualizar el pie del portal desplegado (`step-ca:0.31.0`) | B | **Hecho 2026-12-22.** Tras el deploy `dfbh58pe2r7i3a78ojaszjns`, `http://panelssl.172.16.100.120.sslip.io/`, `http://ssl.ca.elalto.gob.bo/` y `https://ssl.ca.elalto.gob.bo/` responden `200` mostrando `step-ca:0.31.0` |
| Reinicio/parcheo de host y kernel | C | **Hecho** 2026-12-15 (`docs/18`); **2026-12-24:** ventana clase C de paquetes/Docker/SSH/`fail2ban`/`auditd` ejecutada (`docs/29`); reboot por `libc6`/`apparmor` y kernel/firmware `6.8.0-163` atendido en la ventana de kernel del 2026-12-28 (ver bloque superior). **Preparación 2026-12-28:** `preflight-ventana-kernel.sh` y `ventana-kernel.sh` usan `TARGET_KERNEL=6.8.0-163-generic` por defecto; `post-ventana-kernel.sh` valida `gamea-pki-admin` (`healthy`), `coolify-proxy-error-pages` y `/admin/` 302; `.gitignore` cubre `scripts/__pycache__/` y `ssh-backup/` para que el repo quede limpio en la ventana. **Preflight de preparación 2026-12-28T14:35:38Z:** `/root/gamea-pki` en `2eb128e`, `git status` limpio, `FAIL=0 WARN=3` (objetivo `6.8.0-163` aún no instalado; sin `SSH_CLIENT`; `apt` caché con 0 actualizables), contenedores/endpoints/certificado/respaldo/`/boot`/NTP OK. **Verificación apt 2026-12-28:** repo en `4282616`; `apt-get update` OK; candidatos confirmados `linux-image-generic 6.8.0-163.163`, `linux-generic`/`linux-headers-generic 6.8.0-163.163` y `linux-firmware 20240318.git3b128b60.0ubuntu3.1`. **Ventana ejecutada 2026-12-28T16:15:45Z:** respaldo `gamea-stepca-20261228-161547.tar.gz.gpg`; post-check 16:26:42Z `FAIL=0 WARN=2`; `uname -r=6.8.0-163-generic`; versiones `linux-image-generic`/`linux-generic`/`linux-headers-generic 6.8.0-163.163` y `linux-firmware 20240318.git3b128b60.0ubuntu3.1`; sin reboot pendiente; CA/DB/portal/Authelia/panel/error-pages y endpoints OK; NTP OK; certificado vigente hasta 2027-01-26. **Incidencia recuperada 2026-12-28:** `coolify-db` `exited (128)` por colisión de su IP estática `10.0.1.3` con `gamea-pki-admin`; se liberó la IP, `coolify-db` arrancó `healthy` en `10.0.1.3` y `gamea-pki-admin` se reconectó en `10.0.1.5` con alias; post-check final `18:14:24Z` `FAIL=0 WARN=0`; 11 contenedores; `coolify` `healthy`/local 302; `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`. **Corrección permanente 2026-12-28T18:42:05Z (`docs/29` §9):** 8/8 reservas `IPAMConfig` estáticas en la red `coolify`, `gamea-pki-admin` en `10.0.1.5` con `ipam` válido y alias, `gamea-authelia` en `10.0.1.7`; post-check `FAIL=0 WARN=0`; colisión de IP cerrada. Mantener ventanas periódicas de parcheo |
| Prueba de scripts PowerShell en Windows Server real | B | `windows/solicitar-certificado.ps1` y `windows/renovar-certificado.ps1`; falta probar en un Windows Server real (PS 5.1). **2026-12-23:** corregido en `renovar-certificado.ps1` el orden de flags de `step ca renew` (`--force --ca-url --root` antes de `<crt> <key>`), añadidas precondiciones, RNG criptográfico y limpieza garantizada; opciones de `step` reordenadas en los tres scripts; parser Windows PowerShell 5.1 `PASS` en `windows/*.ps1`. Reintento de conectividad 2026-12-22 desde `srv-sslpanel` a `172.16.0.41:9000` (timeout 5 s): sin respuesta TCP, ruta vía `172.16.100.65`; confirmar firewall/segmento con el administrador de red |
| Cierre de matriz `docs/17` §4 y criterios de aceptación | A | Actualizado con evidencia del 2026-12-16; mantener al día con cada prueba |

## 3. Pendientes de alcance mayor (roadmap `docs/14` §14.8)

| Ola | Pendiente | Estado |
|---|---|---|
| 1 | Monitor de vencimientos con deduplicación e historial; alertas de salud de CA/portal/disco | **Hecho 2026-12-17:** corregido el certificado de 24 h de step-ca (`:9000`, WARN ≤8 h / FAIL ≤2 h); `--dry-run` en host a las 02:46:02Z dio `FAIL=0 WARN=1` (solo `:443`, 26 días, umbral 30); timer instalado y habilitado cada 6 h; ejecución real del servicio a las 02:51:36Z (`status=0/SUCCESS`, `history.log` y `state.tsv` creados, único `WARN` de `:443`). **Primer disparo automático confirmado 2026-12-17T06:24:32Z:** `ExecMainStatus=0`, `Result=success`, `FAIL=0 WARN=1`; la deduplicación mantuvo `state.tsv`/`history.log` sin cambios; próximo disparo `12:21:18Z`. **Pendiente:** configurar `NOTIFY_CMD` cuando existan credenciales SMTP/Telegram verificadas |
| 1 | Rotación de logs del portal | **Hecho/verificado 2026-12-18.** Contenedor `gamea-pki-portal` con `json-file` `max-size=10m`, `max-file=3`; CA/DB con `max-size=10m`, `max-file=5`; admin/Authelia con `max-file=3` |
| 2 | HTTPS del panel y separación portal/panel | **Hecho** (portal HTTPS con certificado interno; panel `/admin` detrás de Authelia; `docs/15`, `docs/16`) |
| 2 | Habilitar 2FA en Coolify y revisar accesos | **2FA activado por el operador 2026-12-18.** MCP confirma (2026-12-21) Coolify `4.7.13` (subió solo desde 4.7.12), Traefik detectado `3.8.3`, Docker `29.10.1`, servidor accesible, app `gamea-step-ca` sin deployments abiertos, equipo `Root Team` con **1 miembro owner** y sin otros usuarios. El segundo despliegue `uuub4…` del 2026-12-18 quedó explicado: edición del campo `docker_compose` desde la UI a las 13:41:13Z seguida del redeploy que dispara la propia UI (no fue webhook ni auto-deploy) y no se repitió en 3 días. Revisión de sesiones queda como seguimiento menor |
| 3 | Inventario de certificados en el panel | **Hecho (solo lectura) 2026-12-22:** `/admin` v2 consulta PostgreSQL con rol `pki_admin_ro` y lista serial, CN, SAN, emisión, vencimiento, estado y provisioner; `docs/25`. Metadatos institucionales opcionales vía `/data/cert-meta.json`. **2026-12-27:** v3 añade solicitudes y hosts locales (`docs/30`); la emisión/revocación directa siguen pendientes de decisión (2.3) |
| 3 | Revocación/CRL y rotación de intermedia documentadas | **Parcial (2026-12-23):** runbooks en `docs/19`; CRL habilitada, endpoint `/1.0/crl` y regeneración al revocar verificados (`docs/26` §2). Simulacro aislado de rotación de intermedia con raíz sintética: `scripts/lab-rotacion-intermedia.sh` `PASS=8 FAIL=0` (cadena nueva válida y frontera de rotación comprobada, sin tocar producción). `crlDistributionPoints` en hojas y validación automática `openssl verify -crl_check` siguen pendientes por limitación de step-ca `0.31.0`/reemisión; la rotación real con la raíz offline sigue siendo clase D |
| 4 | Cert Warden + DNS-01 acme-dns | **No implementado**; bloque 4.1 auditado en lectura (`docs/26` §3): sin DNS público para `ssl.ca...` ni NAT entrante confirmado, y sin mecanismo DNS-01 (token/API/CNAME); depende de decisiones DNS y del NS real |
| 5 | Agentes de distribución Linux/Windows con validación y rollback | **Parcial (2026-12-23):** `linux/renovar-certificado.sh` reforzado (umbral automático 1/3 de vigencia, `flock`, respaldo/rollback, validación PEM/SAN/clave/cadena y `nginx -t`/`apache2ctl configtest`, recarga solo si el certificado cambió); `linux/solicitar-certificado.sh` corregido (root, validación, no sobrescribe); `linux/instalar-renovacion.sh` + unidades `gamea-pki-renew@.service/.timer`; prueba aislada `linux/test/test-renovar.sh` `PASS=33 FAIL=0` en Git Bash y `srv-sslpanel`; integración contra la CA real con certificado temporal, `nginx`/`systemctl` simulados, serial renovado y certificados revocados (`docs/08`); corregidos SAN con OpenSSL 3.0 y orden de flags de `step ca renew`. **Windows (2026-12-23):** `renovar-certificado.ps1` corregido (orden de flags de `step ca renew`, precondiciones, RNG criptográfico, limpieza, `-SkipIis`), opciones de `step` reordenadas en los tres scripts y parser Windows PowerShell 5.1 `PASS`. **Pendiente:** validación real en host Linux de staging con Nginx/Apache y systemd reales (5.2), Windows Server/IIS (5.1) y agentes/orquestación (5.3) |
| 6 | Simulacro DR RPO/RTO, 17 pruebas con evidencia, capacitación | **Parcial (2026-12-23):** simulacro DR cronometrado CA+DB (`scripts/simulacro-dr.sh`) con `RTO=16s` y `RPO=80001s` (~22h13m21s); restauración Authelia B2a/B2b/B2c/B3 PASS; runbooks actualizados (`docs/11`, `docs/19`). **Pendiente:** réplica externa institucional, batería completa 17/17 con evidencia y capacitación operativa |

## 4. Regla de cierre

Cada pendiente se marca hecho solo con evidencia (comando, salida redactada,
fecha UTC y responsable). Ningún pendiente de este documento justifica tocar la
CA o los certificados ya emitidos sin respaldo, ventana y autorización expresa.
