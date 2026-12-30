# 24. Plan Maestro de Implementación — Fases y Olas Pendientes

> **Fecha:** 2026-12-29 (revalidación de bloqueos externos y estado de repo privado)
> **Clase:** A (documento de planificación; cada cambio en producción se clasifica individualmente según `AGENTS.md` §3).  
> **Fuentes:** `AGENTS.md` §6–§7, `docs/14-analisis-brecha-prompt-vs-produccion.md`, `docs/20-pendientes.md`, `docs/22-evaluacion-imagenes.md`, `docs/23-ventana-step-ca-0.31.0.md`, `docs/25-panel-v2-readonly.md`, `docs/26-politica-crl-red.md`, `docs/27-checklist-red-pendientes.md`, `docs/28-ventana-despliegue-correcciones-panel.md`, `docs/29-ventana-actualizacion-hardening.md` y `docs/30-ventana-solicitudes-hosts-panel.md`.

---

## 1. Línea base y checklist consolidado (2026-12-27)

### 1.1 Componentes cerrados y validados en producción
- **Plataforma, kernel y hardening:** Ubuntu Server 24.04 LTS (`srv-sslpanel`, `172.16.100.120`), kernel `6.8.0-163-generic` (`FAIL=0 WARN=0` en `docs/18`), NTP sincronizado, Coolify `4.7.13` con 2FA, Traefik `3.8.3`, Docker `29.10.2` (`containerd.io 2.4.3`), endurecimiento SSH, `fail2ban` y `auditd` (`docs/29`), red `coolify` sin IPv6 (`docs/26`), paridad `docker_compose` verificada (`bcf5378`).
- **PKI interna (`step-ca` + PostgreSQL):** `smallstep/step-ca:0.31.0` + `postgres:16-alpine`, `root_ca_key` retirada offline, provisioners separados (`clientes` con passphrase rotada), clave SSH temporal retirada, política activa en PostgreSQL (`authority_policies=1`), CRL habilitada (`crl.enabled=true`, `docs/26`) y simulacro aislado de rotación de intermedia aprobado (`PASS=8 FAIL=0`, `docs/19` §2.1).
- **Portal y autenticación:** portal HTTPS (`https://ssl.ca.elalto.gob.bo/`) con certificado interno y timer de renovación, pie actualizado a `step-ca:0.31.0` (`dfbh58pe2r7i3a78ojaszjns`); Authelia (`/auth` + TOTP + `forward-auth` `A1`–`A17` y `B1`–`B3`); panel `/admin` actualizado a v3 (solicitudes y hosts locales detrás de `authelia@file`, `docs/30`), sin emisión/revocación directa desde el panel.
- **Firewall, monitoreo y respaldos:** firewall IPv4/IPv6 (`CA_CIDRS` depurado en Etapa 2); `gamea-pki-monitor.service` cada 6 h (`history.log`, `state.tsv`, deduplicación y reintento de avisos pendientes); `backup.sh` cifrado AES-256 (CA + `pg_dump` + Authelia; en repositorio ya incluye el estado del panel y `admin-db.pass`, **pendiente desplegar/verificar en host**), simulacros DR (`9d6c3c3`) y copia externa en `D:\respaldo` hasta `20261224-044618`.

### 1.2 Checklist de ejecución por bloque (`[x]` Cerrado · `[~]` Parcial/Preparado · `[ ]` Pendiente / Bloqueado externo)

- **Bloque 1 — Higiene y operación inmediata**
  - `[~]` **1.1** Passphrase de `clientes`: rotación y validación hechas (`docs/26`, `docs/23` §7.2); copia temporal anterior destruida el 2026-12-22; falta distribución presencial segura a operadores.
  - `[ ]` **1.2** Notificaciones SMTP (`NOTIFY_CMD`): helper `scripts/notificar-smtp.py` listo, **bloqueado externo** por timeout a `correo.gamea.gob.bo:25/465/587` y credenciales (`docs/27`).
  - `[ ]` **1.3** Actualizar a `step-ca 0.31.1` estable: **en espera upstream** (revalidado el `2026-12-29`: GitHub última release `v0.31.0`; `v0.31.1-rc1` continúa como prerelease; Docker Hub sin `0.31.1` estable).
  - `[x]` **1.4** Retirar `EnableIPv6` de red `coolify` (`docs/26` §4) + hardening SSH/`fail2ban`/`auditd` (`docs/29`). *(Repo privado bloqueado por API Coolify 4.7.13: requiere Deploy Key/GitHub App desde la UI o ventana de migración; ver `docs/20`).*

- **Bloque 2 — Identidad y Dashboard `/admin`**
  - `[ ]` **2.1** Cuentas nominales en `auth/users.yml` + enrolamiento TOTP presencial + prueba de baja/revocación.
  - `[x]` **2.2** Dashboard `/admin` v2 lectura enriquecida + inventario PostgreSQL (`pki_admin_ro`) + rediseño y correcciones (`docs/25`, `docs/28`).
  - `[~]` **2.3** Flujo interactivo de solicitudes y aprobación en `/admin` (CSRF/Origin, RBAC, separación solicitante ≠ aprobador): **desplegado y validado en `srv-sslpanel` el 2026-12-27 (`docs/30`)**; persiste solicitudes y hosts en el volumen local de la app y genera comandos `step` para ejecución humana. *(La emisión/revocación directa desde el panel permanece deshabilitada hasta montar provisioner dedicado y custodia; confirmación visual 2FA del operador confirmada 2026-12-28).*

- **Bloque 3 — Políticas `step-ca`, ACME interno y CRL**
  - `[x]` **3.1** Política de emisión activa en PostgreSQL (`docs/26` §1). *(Opcional: provisioner ACME interno).*
  - `[~]` **3.2** CRL habilitada y probada en `step-ca` (`docs/26` §2); `crlDistributionPoints` en hojas limitado por `step-ca 0.31.0`.
  - `[x]` **3.3** Simulacro aislado de rotación de CA intermedia (`PASS=8 FAIL=0`, `docs/19` §2.1).

- **Bloque 4 — Certificados públicos (Cert Warden + `acme-dns`)**
  - `[~]` **4.1** Auditoría DNS pública hecha (`ns1.elalto.gob.bo`, `ns.gamea.gob.bo`); falta confirmación de IP pública/NAT y mecanismo DNS-01 (`docs/27`).
  - `[ ]` **4.2** Despliegue aislado de `acme-dns` + Cert Warden (bloqueado por 4.1).

- **Bloque 5 — Distribución Linux y Windows**
  - `[~]` **5.1** Scripts PowerShell corregidos y validados en parser PS 5.1; prueba real en Windows Server/SIREGAR (`172.16.0.41`) **bloqueada externa** por timeout TCP `9000/443/3389` desde el servidor y estación (solo TCP `80` responde desde la estación), revalidado 2026-12-29 (`docs/27`).
  - `[~]` **5.2** Renovación automática Linux (`test-renovar.sh` `PASS=33 FAIL=0` e integración CA real); falta despliegue en host Linux de staging con Nginx/Apache real.
  - `[~]` **5.3** Inventario institucional de hosts (`config/hosts-inventario.example.json`, `scripts/verificar-inventario-hosts.sh` y pestaña `/admin#hosts`): **pestaña desplegada y panel validado el 2026-12-27 (`docs/30`)**; `verificar-inventario-hosts.sh` reporta `WARN` por vencimiento del certificado del portal y `FAIL` TCP en `siregar-app` por bloqueo externo (`docs/27`). Pendiente registrar los hosts reales adicionales y cerrar esas dependencias.

- **Bloque 6 — Continuidad DR, 17 pruebas y cierre**
  - `[~]` **6.1** Simulacros DR cronometrados (`RTO=16s`, `docs/11` / `9d6c3c3`) y copia externa `D:\respaldo` verificados; falta réplica fuera de sitio institucional si se exige.
  - `[~]` **6.2** Matriz de 17 pruebas (`docs/13`); pendientes las sujetas a bloqueos externos (SIREGAR, SMTP, DNS-01/NAT, staging Linux).
  - `[ ]` **6.3** Capacitación operativa y entrega final de runbooks.

---

## 2. Bloques de ejecución pendientes

### Bloque 1 — Cierre operativo inmediato e higiene de plataforma (Olas 1–2 / Fases 5, 8 y 9)

| ID | Actividad | Clase | Prerrequisitos / Puerta | Procedimiento resumido | Criterio de aceptación / Validación | Reversión |
|---|---|---|---|---|---|---|
| 1.1 | Distribuir nueva passphrase de `clientes` y cerrar custodia/destrucción de la anterior | A | Rotación `2026-12-22T02:29Z` ya aplicada (`docs/23` §7.2) | Entregar passphrase nueva por canal cifrado/presencial a operadores autorizados; probar emisión en un cliente; destruir copia temporal anterior (`shred -u` / borrado seguro), conservando respaldos cifrados históricos | Emisión exitosa en cliente con passphrase nueva; passphrase anterior sin copias activas | No aplica (respaldos históricos cifrados conservados) |
| 1.2 | Activar notificaciones de monitoreo (`NOTIFY_CMD`) | B/C | Credenciales SMTP institucionales verificadas | Configurar `monitor.env` (`chmod 600`, fuera de Git) usando `scripts/notificar-smtp.py` y `linux/systemd/monitor.env.example`; probar envío controlado sin exponer secretos en logs/chat | Correo recibido en buzón institucional; `journalctl -u gamea-pki-monitor` sin errores | Comentar `NOTIFY_CMD` en `monitor.env` y reiniciar timer |
| 1.3 | Actualizar a `step-ca 0.31.1` estable cuando upstream la publique | C | Publicación oficial de tag estable `0.31.1` en Docker Hub (**verificado 2026-12-22: solo `0.31.1-rc1`, sin estable**) | Fijar digest en `ca/Dockerfile`, respaldar con `backup.sh`, desplegar en ventana siguiendo `docs/23`, verificar `:9000/health` y re-escanear con Grype/Coolify | `/version` `0.31.1`, 0 CVE críticos en módulos Go corregidos por upstream, portal/CA `200` | Revertir `ca/Dockerfile` al digest `0.31.0@sha256:6ff915…` y redesplegar |
| 1.4 | Retirar `EnableIPv6` de la red Docker `coolify` y evaluar repo privado | C | Ventana dedicada (reinicia Traefik/Coolify) | Respaldar config de red/proxy; recrear red `coolify` sin IPv6; si se decide repo privado, configurar Deploy Key / GitHub App en Coolify antes de cambiar visibilidad (**probado 2026-12-29: la API de Coolify 4.7.13 no permite asociar Deploy Key a la app existente; requiere UI/GitHub App o ventana de migración**) | `docker network inspect coolify` con `EnableIPv6: false`; Coolify haciendo pull normal | Recrear red con configuración previa / restaurar visibilidad |

---

### Bloque 2 — Dashboard Interactivo de Administración (`/admin` v3) e Identidad Nominal (Olas 2–3 / Fase 6)

> **Base existente:** opera `auth/app-admin/` **v3** con consulta de inventario/salud, solicitudes y hosts locales detrás de `authelia@file` (MFA obligatorio), sin clave de provisioner en el contenedor. La emisión/renovación/revocación directa desde el panel sigue fuera de alcance hasta disponer de provisioner dedicado y custodia de clave aprobada; los módulos siguientes describen el objetivo completo.

#### 2.1 Requisitos previos de seguridad (para habilitar escritura desde `/admin`)
1. **Protección CSRF y control de origen:** validar `Origin` / `Referer` (`https://ssl.ca.elalto.gob.bo`) + token CSRF por sesión en todo `POST`/`PUT`/`DELETE`. v3 ya lo aplica a solicitudes y hosts locales; el resto de métodos sigue en `405`.
2. **RBAC estricto por grupos de Authelia:**
   - `pki-admins`: aprobar/rechazar solicitudes, gestionar hosts locales y configuración permitida; la emisión/revocación directa no está habilitada.
   - `pki-operators`: registrar solicitudes, consultar inventario/salud, descargar artefactos; **sin** aprobación final ni revocación.
   - `pki-auditors`: solo lectura de inventario, bitácora de auditoría y estado del sistema.
3. **Custodia de credenciales en backend:** el navegador **nunca** recibe tokens JWK ni contraseñas de provisioner; el backend leería un **provisioner dedicado** (p. ej. `admin-panel`, distinto de `clientes`) montado solo como secreto de Coolify (decisión pendiente).

#### 2.2 Módulos funcionales del Dashboard Interactivo (`auth/app-admin/` v3; objetivo completo)
1. **Vista Resumen y Salud Operativa:** estado en vivo de `step-ca` (`:9000/health`, versión), PostgreSQL `stepca`, portal HTTPS, Traefik, resultados del monitor (`state.tsv` / `history.log`), estado de timers `systemd` (`backup`, `portal-tls`, `monitor`) y alertas de certificados próximos a vencer (`≤15` / `≤7` días, configurables con `EXPIRY_WARN_DAYS`/`EXPIRY_CRIT_DAYS`).
2. **Inventario Centralizado de Certificados:** consulta en tiempo real mediante rol PostgreSQL de **solo lectura** (`SELECT` en tablas x509 de `stepca`) enriquecida con metadatos institucionales (servidor, IP, responsable, unidad, servicio Nginx/Apache/IIS), búsqueda y filtros por estado (`activo`, `por vencer`, `revocado`, `expirado`).
3. **Flujo de Solicitudes y Aprobación Administrativa:** formulario para solicitar certificados (FQDN, SANs, IP, servidor, vigencia, justificación, CSR opcional), cola de revisión y aprobación/rechazo con separación de funciones (quien solicita ≠ quien aprueba). La captura de CSR PEM opcional fue implementada en el repositorio el 2026-12-30 (validación, columna SQLite/API/UI y pruebas); queda pendiente desplegar el panel actualizado en ventana autorizada.
4. **Emisión, Renovación y Revocación Controlada:** emisión asistida desde solicitud aprobada (validando política de dominios `elalto.gob.bo` / `gamea.gob.bo`), descarga segura del certificado público + cadena, y revocación con motivo (`step ca revoke` + actualización de CRL al habilitar Bloque 3.2) con doble confirmación.
5. **Centro de Distribución y Plantillas:** descarga directa de `GAMEA-Root-CA.crt` con huella SHA-256 oficial y generador de comandos listos para copiar (`linux/instalar-ca.sh`, `windows/instalar-ca.ps1`, `solicitar-certificado.ps1` para IIS/Nginx/Apache).
6. **Bitácora de Auditoría y Trazabilidad:** visor filtrable de `/data/audit.log` (y eventos DB) con `timestamp UTC`, `Remote-User`, `Remote-Groups`, IP origen, acción, objetivo y resultado (`200`/`403`/error), exportable en CSV/JSON para auditoría.

#### 2.3 Tareas de implementación del Bloque 2

| ID | Actividad | Clase | Prerrequisitos / Puerta | Procedimiento resumido | Criterio de aceptación / Validación | Reversión |
|---|---|---|---|---|---|---|
| 2.1 | Alta de cuentas nominales con MFA y prueba de baja/revocación | B/C | Lista nominal aprobada de administradores, operadores y auditores | Añadir usuarios en `auth/users.yml` (hash Argon2id); enrolar TOTP presencialmente (`auth/scripts/enrolar-totp.sh`). Crear usuario de prueba, validar login 2FA, luego retirarlo de `users.yml`, recrear `gamea-authelia` y revocar sesiones/TOTP por CLI | Login 2FA OK para nominales; usuario retirado rechazado (`401`); evidencia en `docs/17` | Restaurar respaldo previo de `users.yml` y recrear `gamea-authelia` |
| 2.2 | Inventario real + Dashboard de salud y auditoría (`/admin` v2 lectura enriquecida) | C | **Cerrado 2026-12-22** (`docs/25-panel-v2-readonly.md`, commits `1cd1909`, `8e2b62c`) | Rol PostgreSQL `pki_admin_ro` solo lectura, dashboard `auth/app-admin/` v2 desplegado, `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0` | `17` certs parseados, `POST` → `405`, RBAC verificado | Tag `rollback-20261222T040646Z` (`docs/25` §5) |
| 2.3 | Flujo de solicitudes/aprobación y gestión de hosts (`/admin` v3, ejecución local) | C | 2.2 validado + autorización de ventana; implementación desplegada 2026-12-27 (`docs/30`) sin provisioner en la app | Endpoints `POST` con CSRF/Origin y RBAC, solicitudes en `/data/admin-requests.db`, hosts en `/data/hosts-inventario.json`, auditoría en `/data/audit.log` y generación de comando `step` para solicitudes aprobadas | **Desplegado y validado:** `OK=30 WARN=0 FAIL=0`; pestañas y rutas presentes; confirmación visual 2FA del operador confirmada 2026-12-28. La emisión/revocación directa desde el panel sigue pendiente de provisioner dedicado y custodia | Tag `gamea-pki-admin:rollback-20261227T032029Z`; retirar o revertir según `docs/30` §5 |

---

### Bloque 3 — Políticas de `step-ca`, ACME interno y CRL (Ola 3 / Fase 5)

| ID | Actividad | Clase | Prerrequisitos / Puerta | Procedimiento resumido | Criterio de aceptación / Validación | Reversión |
|---|---|---|---|---|---|---|
| 3.1 | Completar política/claims y evaluar provisioner ACME interno | C/D | Backup verificado de `ca.json` y DB; decisión sobre SANs IP | Completar `config/ca-policy-template.json` y aplicar con `scripts/aplicar-politica.sh` (vigencias, dominios `*.elalto.gob.bo` / `*.gamea.gob.bo`); si se habilita ACME interno, restringirlo por `CA_CIDRS` y política | Emisión permitida para dominios institucionales y rechazada para dominios externos | Restaurar `ca.json` desde respaldo y reiniciar `gamea-step-ca` |
| 3.2 | Habilitar CRL y `crlDistributionPoints` | C/D | Respaldo previo de `ca.json` y DB; ventana aprobada | Configurar bloque `crl` en `ca.json`, exponer endpoint CRL interno, añadir `crlDistributionPoints` en plantillas y planificar renovación gradual de certificados existentes | Cert revocado con `step ca revoke` aparece en CRL y falla verificación `openssl verify -crl_check` | Restaurar `ca.json` sin `crl` desde respaldo |
| 3.3 | Validación aislada de rotación de CA Intermedia | B | CA raíz offline accesible en entorno controlado | **Cerrado 2026-12-23 (simulacro aislado):** `scripts/lab-rotacion-intermedia.sh` con raíz sintética, intermedia vieja/nueva y hojas; `PASS=8 FAIL=0`, cadena nueva válida y frontera de rotación comprobada, sin tocar producción (`docs/19` §2.1). La rotación real con la raíz offline sigue siendo clase D | Cadena nueva validada contra `root_ca.crt` sintética sin tocar producción; ejecución real pendiente de custodia offline y autorización | No aplica (ambiente aislado) |

---

### Bloque 4 — Certificados Públicos: Cert Warden + ACME DNS-01 / `acme-dns` (Ola 4 / Fases 4 y 11)

| ID | Actividad | Clase | Prerrequisitos / Puerta | Procedimiento resumido | Criterio de aceptación / Validación | Reversión |
|---|---|---|---|---|---|---|
| 4.1 | Auditoría de red pública, NAT y DNS autoritativo | A | Ninguno (solo lectura) | Confirmar IP pública y NAT entrante; verificar NS público real de `elalto.gob.bo` (`ns1.elalto.gob.bo` / Cloudflare según zona) y `gamea.gob.bo` (`ns.gamea.gob.bo`), y método disponible (API, RFC2136/TSIG o `CNAME`) | Informe con IP pública/NAT confirmada y mecanismo DNS-01 viable sin exponer `172.16.100.2` | No aplica |
| 4.2 | Despliegue aislado de `acme-dns` + Cert Warden | C | Puerta 4.1 cerrada + token/delegación `CNAME` `_acme-challenge` | Desplegar como app separada en Coolify (sin compartir red/volúmenes con `gamea-step-ca`); probar emisión contra **Let's Encrypt Staging** antes de producción | Certificado público de prueba emitido en staging vía DNS-01 y renovación automática verificada | Detener app en Coolify y retirar registros `CNAME` de prueba |

---

### Bloque 5 — Distribución y Automatización en Linux y Windows (Ola 5 / Fase 7)

| ID | Actividad | Clase | Prerrequisitos / Puerta | Procedimiento resumido | Criterio de aceptación / Validación | Reversión |
|---|---|---|---|---|---|---|
| 5.1 | Prueba real de `windows/solicitar-certificado.ps1` en Windows Server + IIS | B | Acceso a Windows Server de pruebas / SIREGAR (`172.16.0.41`) con PS 5.1 y puerto `9000` habilitado | **Preparado y validado estáticamente 2026-12-23:** `windows/renovar-certificado.ps1` corregido (flags de `step ca renew` antes de `<crt> <key>`, precondiciones, RNG criptográfico, limpieza, `-SkipIis`); opciones de `step` reordenadas en `instalar-ca.ps1` y `solicitar-certificado.ps1`; parser Windows PowerShell 5.1 `PASS` en los tres scripts. Ejecutar `windows/instalar-ca.ps1`, `solicitar-certificado.ps1` (`-KeepPrivateKey`, `-SkipIis` y con IIS) y `renovar-certificado.ps1`; programar tarea en Task Scheduler | Binding HTTPS en IIS operando con cadena confiable; archivos `.pfx`/`.pass.tmp` eliminados tras importar | Restaurar binding IIS previo y eliminar cert de prueba de `Cert:\LocalMachine\My` |
| 5.2 | Estandarización de renovación automática en clientes Linux | B/C | Prueba en host Linux de staging (Nginx/Apache) | **Preparado y probado 2026-12-23:** `linux/renovar-certificado.sh` con validación/rollback, `linux/instalar-renovacion.sh` y unidades `gamea-pki-renew@.service/.timer`; `linux/test/test-renovar.sh` `PASS=33 FAIL=0` en Git Bash y `srv-sslpanel`; integración contra la CA real con certificado temporal, `nginx`/`systemctl` simulados, serial renovado y certificados de prueba revocados (`docs/08`). Corregidos SAN con OpenSSL 3.0 y orden de flags de `step ca renew`. **Pendiente:** desplegar `linux/instalar-ca.sh`, `solicitar-certificado.sh` y el timer en un host Linux de staging con Nginx/Apache y systemd reales, validando `nginx -t`/`apachectl configtest` | Renovación ejecutada sin error y recarga limpia del servicio web en staging real | Restaurar par `.crt`/`.key` previo y recargar servicio |
| 5.3 | Orquestación ligera por inventario de hosts | B | Bloque 5.1 y 5.2 validados | Mantener inventario (`fqdn`, `ip`, `so`, `servicio`, `responsable`) y automatización idempotente (Ansible o scripts controlados) para distribución de raíz y auditoría de vencimientos | 100% de servidores objetivo inventariados y reportando vigencia | Mantener operación por host sin impacto en certificados activos |

---

### Bloque 6 — Continuidad DR, Batería de 17 Pruebas y Cierre Institucional (Ola 6 / Fase 10)

| ID | Actividad | Clase | Prerrequisitos / Puerta | Procedimiento resumido | Criterio de aceptación / Validación | Reversión |
|---|---|---|---|---|---|---|
| 6.1 | Copia externa fuera de sitio y simulacro cronometrado RPO/RTO | B | Copia actual en `D:\respaldo` verificada (`docs/11`) | **Simulacro cronometrado 2026-12-23:** `scripts/simulacro-dr.sh` con el respaldo `20261222-043622`: CA+DB temporal healthy, `provisioners=2`, `authority_policies=1`, emisión de prueba verificada, `RTO=16s`, `RPO=80001s` (~22h13m21s), sin restos; restauración Authelia B2a/B2b/B2c/B3 PASS. **Pendiente:** replicar `.tar.gz.gpg` y `.sha256` a medio/repositorio externo institucional (fuera de `D:\respaldo`) | Restauración completa con CA healthy (`step ca health`) y emisión verificada, RTO/RPO documentados y `sha256sum -c` OK; copia externa institucional verificada | No aplica (ambiente aislado) |
| 6.2 | Ejecución integral de las 17 pruebas (`docs/13` + `docs/17`) | A/B | Bloques 1–5 cerrados según alcance | **Matriz de estado y evidencia por prueba en `docs/13` (2026-12-23).** Ejecutar las pendientes: DNS/NAT, conectividad desde SIREGAR (`172.16.0.41`), staging Linux, Windows Server/IIS y entrega SMTP | 17/17 pruebas con evidencia redactada, fecha UTC y responsable | Según prueba individual |
| 6.3 | Capacitación operativa y entrega de runbooks finales | A | Runbooks `docs/19` actualizados | Sesión práctica con equipo GAMEA: emisión/revocación, break-glass Authelia, rotación de passphrases y respuesta a incidentes | Acta/registro de transferencia operativa | No aplica |

---

## 3. Hoja de ruta recomendada

1. **Corto plazo (inmediato):** `1.1` (cierre passphrase) → `5.1` (prueba real PowerShell en Windows Server / SIREGAR) → `1.2` (`NOTIFY_CMD` SMTP cuando existan credenciales).
2. **Mediano plazo:** `1.3` (`step-ca 0.31.1` estable al publicarse) → `2.1` (cuentas nominales + prueba de baja) → `2.2`–`2.3` (`/admin` v3 desplegado; completar mejoras locales y decidir emisión directa con provisioner dedicado) → `3.1`–`3.2` (política ACME interna y CRL).
3. **Largo plazo:** `4.1`–`4.2` (auditoría DNS público + Cert Warden / `acme-dns`) → `5.2`–`5.3` (estandarización Linux + inventario) → `6.1`–`6.3` (simulacro DR RPO/RTO, 17 pruebas y capacitación).

---

## 4. Reglas de control durante la ejecución

- Ninguna acción **Clase C/D** se ejecuta sin respaldo previo verificado (`sha256sum` + `verificar-respaldo.sh`), ventana y autorización expresa (`AGENTS.md` §2–§3).
- Cada hito completado debe registrarse con evidencia en `docs/20-pendientes.md` antes de marcarse como cerrado.
