# 20. Estado consolidado de pendientes

> Actualizado 2026-12-22 con el cierre del bloque 2.2 (`/admin` v2 de solo
> lectura con inventario PostgreSQL, salud, auditoría exportable y raíz
> descargable; `docs/25`), la validación de la passphrase nueva de `clientes`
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
| 6 | SMTP vs. recuperación manual | Decisión | **Decidido 2026-12-17: SMTP institucional** como primer canal; **configuración postergada** hasta contar con credenciales verificadas. La recuperación manual/break-glass se conserva. Helper `scripts/notificar-smtp.py` y plantilla `linux/systemd/monitor.env.example` preparados; `NOTIFY_CMD` debe permanecer desactivado hasta probar el envío | Configurar en host sin pegar contraseñas ni tokens en chat/repo; registrar prueba de entrega |
| 7 | Aprobación expresa para funciones administrativas más allá de lectura | C | **Parcial.** Panel v2 de solo lectura desplegado en ventana autorizada (2026-12-22, commit `1cd1909`, `docs/25`): inventario real, salud, auditoría exportable y raíz descargable. Emisión/renovación/revocación siguen fuera del panel: requieren provisioner dedicado y custodia de clave en el contenedor (decisión clase C sobre la CA) | No implementar hasta decisión expresa, diseño de custodia y prueba de emisión/revocación permitida/denegada |
| 8 | Inventario y salud en `/admin` (bloque 2.2 de `docs/24`) | C | **Hecho 2026-12-22.** App v2 desplegada (`gamea-pki-admin:local`, commit `1cd1909`); rol `pki_admin_ro` solo `SELECT` sobre `x509_certs`, `x509_certs_data`, `revoked_x509_certs` (prueba: `17/17/2`; `provisioners` denegado); secreto en `/etc/gamea-pki/admin-db.pass` `0640 root:10001`; inventario real `17` certificados (`5` vencidos, `10` por vencer, `2` revocados, `0` errores de parseo); salud CA/DB/portal/Traefik OK; monitor `8` estados/`15` eventos; RBAC `403`, escritura `405`, sin sesión `302`; `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0` | Cerrado; evidencia en `docs/25`. Las acciones de escritura (2.3) siguen pendientes de aprobación expresa, CSRF/Origin, provisioner dedicado y custodia |

## 2. Pendientes operativos del servidor (sin acceso SSH desde el agente)

Estos puntos dependen de ejecución manual en `srv-sslpanel`; los scripts ya
están en el repositorio:

| Pendiente | Clase | Referencia / comando |
|---|---|---|
| Primera ejecución real del monitor y revisión de historial | A | **Hecho 2026-12-17T02:51:36Z** (ejecución manual de `gamea-pki-monitor.service`): `status=0/SUCCESS`; `history.log` (152 B) con `WARN` único de `:443` (26 días) y `state.tsv` (360 B) creados. **Primer disparo automático confirmado 2026-12-17T06:24:32Z:** `ExecMainStatus=0`, `Result=success`, `FAIL=0 WARN=1`; próximo disparo `12:21:18Z`. **Prueba manual 2026-12-18T03:53:23Z:** `FAIL=0 WARN=1`, `NOTIFY_CMD` desactivado y sin intento SMTP |
| Simulacro periódico de restauración y copia externa semanal | B/C | **Verificación, simulacro y copia externa hechos 2026-12-18** con `gamea-stepca-20261218-033651.tar.gz.gpg`: `sha256sum -c` OK; `scripts/verificar-respaldo.sh --restore-test` restauró en PostgreSQL temporal (`provisioners=2`); `auth/scripts/prueba-restauracion.sh` dio B2a/B2b/B2c/B3 PASS y producción intacta. Advertencia esperada: el respaldo no incluía `db.sqlite3-wal`; el TOTP de `cponce` sobrevivió. **Copia externa:** `.tar.gz.gpg` y `.sha256` copiados a `D:\respaldo`; `Get-FileHash` coincidió (`4320aba6…41961e`) → `COPIA EXTERNA OK`. **Respaldo fresco 2026-12-18T13:35:25Z:** `gamea-stepca-20261218-133525.tar.gz.gpg` verificado (`sha256sum -c` OK; restore-test `provisioners=2`; advertencia por ausencia de `db.sqlite3-wal`) y copiado a `D:\respaldo`; SHA-256 `d95ffab7…1109125` coincide. Si se exige fuera de sitio/instalación, replicar al medio institucional (`docs/11`) |
| Verificar/cerrar evidencia de firewall IPv4, logging de `9000` y `CA_CIDRS` | C/A | **Etapa 2 aplicada 2026-12-18T04:33:41Z.** `CA_CIDRS=172.16.100.64/26 172.16.230.5/32 172.16.0.41/32`; se retiraron `10.0.3.5/32`, `10.0.3.1/32` y `10.0.3.3/32` porque corresponden a la red Docker interna `10.0.3.0/24` (portal, bridge, CA y proxy), no a clientes externos. Unidad persistida en `a278ea6`; `systemctl restart gamea-pki-firewall.service` → `Result=success`, `ExecMainStatus=0`; snapshot previo `iptables-filter-20261218T043341Z.rules`; respaldo de unidad `gamea-pki-firewall.service.20261218T043341Z.bak`. Validado: portal HTTP/HTTPS `200`, CA `/health` OK, `GAMEA-PKI6`/`GAMEA-PKI6-IN` activos. Rollback: restaurar unidad previa y reiniciar, o `iptables-restore < snapshot` |
| Quitar `EnableIPv6` de la red Docker `coolify` y recrearla | C | `docs/10-seguridad.md` (ventana aparte; reinicia Traefik/Coolify). El filtro `gamea-pki-firewall6.service` es el control durable actual |
| Revisar/completar política/claims y agregar provisioner ACME con política | C | Claims básicos y provisioners separados aplicados el 2026-12-10 (`docs/14` §14.12); falta completar la plantilla, decidir SANs IP y agregar ACME. `scripts/aplicar-politica.sh`; decisión D sobre `ca.json` |
| Habilitar CRL y `crlDistributionPoints` | C/D | `ca.json` tiene `"crl": null`; el panel ya informa `enabled:false` sin error (`docs/16` §14.7). Requiere respaldo, ventana y reemisión |
| Repositorio privado / sanitización | C | `docs/14` P1-2; requiere decisión y Deploy Key/GitHub App |
| Imágenes fijadas por digest, escaneo y auto-updates | B/C | **Evaluación manual 2026-12-18** (`docs/22` §1–6) y **ventana de actualización 2026-12-18** (`docs/22` §7). Portal actualizado a `nginx:1.30.9-alpine` fijado por digest (`01568ff`); Grype portal posterior: 1 crítica (`CVE-2026-4738`, corregible), 3 altas corregibles y 1 media. PostgreSQL recreado con `postgres:16-alpine` digest `e764…`; Grype posterior: 0 críticas, 2 altas (1 corregible). Respaldo fresco `gamea-stepca-20261218-133525…` verificado y copiado a `D:\respaldo`. Validación final: contenedores `gamea-*` sanos, portal HTTP/HTTPS 200, CA `/health` 200, `root_ca_key` ausente. **Verificación 2026-12-21 (clase A):** el escáner nativo completó las 3 imágenes — portal `ok`, PostgreSQL `ok`, CA `update_available` (11 críticas / 47 altas, 1 KEV `CVE-2026-111497` en brotli corregible con `apk upgrade`); digests fijados en repo para PostgreSQL (`e764…`) y base de la CA (`0.30.2@a2b178…`); `step-ca 0.31.0` sigue siendo la última estable. Deriva observada: Coolify `4.7.13`, Traefik `3.8.3` (tags flotantes). **Ventana `step-ca` 0.30.2 → 0.31.0 ejecutada 2026-12-22** (`ea2107a`, deploy `pddsn5rcm…`): `/version` `0.31.0`, Grype 61→5 críticas y 297→34 altas (misma base), KEV brotli eliminada, portal 200/200 y monitor `FAIL=0`. Residuo aceptado con excepción del operador: 5 críticas en módulos Go embebidos (`stdlib`, `x/crypto`, `x/net`) hasta que upstream publique `0.31.1` estable. Escaneo nativo de las nuevas imágenes completado 2026-12-22 02:38–02:43Z: CA `update_available` (9 C / 37 H únicas, 46 problemas; antes 11 C / 47 H), portal y PostgreSQL `ok` |
| Verificar que el `docker_compose` guardado en Coolify coincida con el repositorio | A/B | **Hecho 2026-12-22.** Verificado vía API de Coolify (`GET /api/v1/applications/j68uqracufs0utok9sompah0`, campo `docker_compose_raw`) frente a `docker-compose.yml` de `main`: **paridad idéntica** (solo diferencia CRLF/LF); no requiere redeploy correctivo |
| Rotar la passphrase del provisioner de clientes y confirmar el retiro de la clave SSH temporal | C/A | **Hecho 2026-12-22T02:29–02:30Z.** Provisioner real `clientes` (no existe `certificado`): misma clave (`kid X94e…`) re-cifrada con passphrase nueva y archivo reemplazado atómicamente; emisión/revocación OK, passphrase anterior rechazada, `gamea-pki-portal-tls.service` sin error. Clave SSH temporal `gamea-pki-admin@ssl.ca` (`SHA256:0+V1…`) retirada; solo queda `coolify` (`SHA256:tfZ3…`); `sshd -t` OK y acceso con la clave retirada denegado. Procedimiento corregido en `docs/23` §7.2 y `docs/05`. **2026-12-22:** passphrase nueva validada contra `encryptedKey` de `clientes` (`NEW_PASSPHRASE_OK`); copia temporal anterior rechazada (`OLD_REJECTED`) y destruida con `shred -u`; `secrets-backup/` vacío. Pendiente: distribuir la passphrase nueva a operadores por canal seguro/presencial |
| Confirmar el escaneo nativo de Coolify sobre las imágenes nuevas `ea2107a` | A | **Hecho 2026-12-22 02:38–02:43Z:** portal `ok` (02:43:16Z), PostgreSQL `ok` (02:38:37Z), CA `update_available` (02:41:03Z). Resumen app: 46 problemas (9 C / 37 H), 0 explotados (antes 58: 11 C / 47 H). El residuo es Go embebido; el estado persistirá hasta `0.31.1` estable. Grype manual: 5 C / 34 H / 12 M / 1 B |
| Actualizar el pie del portal desplegado (`step-ca:0.31.0`) | B | **Hecho 2026-12-22.** Tras el deploy `dfbh58pe2r7i3a78ojaszjns`, `http://panelssl.172.16.100.120.sslip.io/`, `http://ssl.ca.elalto.gob.bo/` y `https://ssl.ca.elalto.gob.bo/` responden `200` mostrando `step-ca:0.31.0` |
| Reinicio/parcheo de host y kernel | C | **Hecho** 2026-12-15 (`docs/18`); mantener ventanas periódicas de parcheo |
| Prueba del script PowerShell en Windows Server real | B | `windows/solicitar-certificado.ps1`; falta probar en un Windows Server real (PS 5.1) |
| Cierre de matriz `docs/17` §4 y criterios de aceptación | A | Actualizado con evidencia del 2026-12-16; mantener al día con cada prueba |

## 3. Pendientes de alcance mayor (roadmap `docs/14` §14.8)

| Ola | Pendiente | Estado |
|---|---|---|
| 1 | Monitor de vencimientos con deduplicación e historial; alertas de salud de CA/portal/disco | **Hecho 2026-12-17:** corregido el certificado de 24 h de step-ca (`:9000`, WARN ≤8 h / FAIL ≤2 h); `--dry-run` en host a las 02:46:02Z dio `FAIL=0 WARN=1` (solo `:443`, 26 días, umbral 30); timer instalado y habilitado cada 6 h; ejecución real del servicio a las 02:51:36Z (`status=0/SUCCESS`, `history.log` y `state.tsv` creados, único `WARN` de `:443`). **Primer disparo automático confirmado 2026-12-17T06:24:32Z:** `ExecMainStatus=0`, `Result=success`, `FAIL=0 WARN=1`; la deduplicación mantuvo `state.tsv`/`history.log` sin cambios; próximo disparo `12:21:18Z`. **Pendiente:** configurar `NOTIFY_CMD` cuando existan credenciales SMTP/Telegram verificadas |
| 1 | Rotación de logs del portal | **Hecho/verificado 2026-12-18.** Contenedor `gamea-pki-portal` con `json-file` `max-size=10m`, `max-file=3`; CA/DB con `max-size=10m`, `max-file=5`; admin/Authelia con `max-file=3` |
| 2 | HTTPS del panel y separación portal/panel | **Hecho** (portal HTTPS con certificado interno; panel `/admin` detrás de Authelia; `docs/15`, `docs/16`) |
| 2 | Habilitar 2FA en Coolify y revisar accesos | **2FA activado por el operador 2026-12-18.** MCP confirma (2026-12-21) Coolify `4.7.13` (subió solo desde 4.7.12), Traefik detectado `3.8.3`, Docker `29.10.1`, servidor accesible, app `gamea-step-ca` sin deployments abiertos, equipo `Root Team` con **1 miembro owner** y sin otros usuarios. El segundo despliegue `uuub4…` del 2026-12-18 quedó explicado: edición del campo `docker_compose` desde la UI a las 13:41:13Z seguida del redeploy que dispara la propia UI (no fue webhook ni auto-deploy) y no se repitió en 3 días. Revisión de sesiones queda como seguimiento menor |
| 3 | Inventario de certificados en el panel | **Hecho (solo lectura) 2026-12-22:** `/admin` v2 consulta PostgreSQL con rol `pki_admin_ro` y lista serial, CN, SAN, emisión, vencimiento, estado y provisioner; `docs/25`. Metadatos institucionales opcionales vía `/data/cert-meta.json`; acciones de escritura siguen pendientes (2.3) |
| 3 | Revocación/CRL y rotación de intermedia documentadas | **Parcial:** runbooks en `docs/19`; CRL deshabilitada en la CA |
| 4 | Cert Warden + DNS-01 acme-dns | **No implementado**; depende de decisiones DNS (`docs/14` §14.11) y del NS real |
| 5 | Agentes de distribución Linux/Windows con validación y rollback | **Parcial:** scripts manuales en `linux/` y `windows/`; sin agentes ni orquestación |
| 6 | Simulacro DR RPO/RTO, 17 pruebas con evidencia, capacitación | **Pendiente**; runbooks y plantilla de evidencia en `docs/19` |

## 4. Regla de cierre

Cada pendiente se marca hecho solo con evidencia (comando, salida redactada,
fecha UTC y responsable). Ningún pendiente de este documento justifica tocar la
CA o los certificados ya emitidos sin respaldo, ventana y autorización expresa.
