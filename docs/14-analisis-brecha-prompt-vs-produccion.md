# 14. Análisis de brecha: prompt de continuidad vs. producción

> **Nota de vigencia (2026-12-16):** las secciones 14.2–14.10 son la
> instantánea del 2026-12-08 y se conservan como histórico. El estado y los
> pendientes actualizados están en `docs/15`–`docs/20`; en particular
> `docs/20-pendientes.md` consolida qué sigue abierto por clase (A/B/C/D).
> Avances posteriores: PostgreSQL respaldado y restauración probada, HTTPS del
> portal con certificado interno y timer, firewall etapa 1 + IPv6 interino,
> `/1.0/*` retirado, Authelia `/auth` desplegado con 2FA/TOTP verificado,
> panel `/admin` v1 de solo lectura desplegado y validado en host, y ventana de
> kernel ejecutada (`docs/11`–`docs/18`).

> **Fecha:** 2026-12-08
> **Alcance:** cruce entre el prompt de continuidad (rol de Arquitecto/DevOps/SecOps, fases 1–10) y el estado real del repositorio y del despliegue en Coolify.
> **Modo:** auditoría de solo lectura. **No se modificó, reinició ni desplegó ningún servicio de producción.**
> **Fuentes:** repositorio local (commit `2d790f6`, rama `main`), API de Coolify en modo lectura, pruebas HTTP/HTTPS desde estación administrativa y documentación existente en `docs/`.

---

## 14.0 Resumen ejecutivo

El proyecto **no parte de cero**: ya existe una PKI interna operativa con Smallstep `step-ca:0.30.2`, PostgreSQL 16, portal informativo y publicación vía Coolify/Traefik. Sin embargo, el prompt de continuidad describe una plataforma bastante más amplia (Cert Warden para certificados públicos, panel con autenticación/MFA/inventario/auditoría, distribución automatizada a Linux/Windows, alertas y respaldos verificados).

**Semáforo general:**

| Dimensión | Estado | Comentario |
|---|---|---|
| PKI interna (step-ca) | 🟡 Parcial | CA operativa y saludable; faltan política aplicada, ACME, revocación y evidencia de custodia de raíz. |
| Certificados públicos (Cert Warden) | 🔴 No implementado | No existe el componente. |
| Panel institucional | 🔴 No implementado | Solo hay portal estático informativo, sin login, sin HTTPS, sin inventario ni auditoría. |
| Distribución Linux/Windows | 🟡 Parcial | Scripts por host; sin orquestación, validación previa ni rollback. |
| Alertas y notificaciones | 🔴 No implementado | Coolify tiene SMTP y Telegram **deshabilitados**; no hay monitor de vencimientos. |
| Respaldos y recuperación | 🔴 Crítico | El respaldo actual **no incluye PostgreSQL**, donde hoy vive el estado de la CA. |
| Seguridad de exposición | 🟡 Parcial | Raíz retirada y secretos fuera del repo, pero panel/API sobre HTTP y sin autenticación. |
| Documentación | 🟡 Parcial | Buena base, pero desactualizada en PostgreSQL y sin runbooks de operación/DR. |

**Top 5 acciones antes de ampliar el alcance:**

1. **Corregir el respaldo para incluir PostgreSQL** y probar restauración en entorno aislado (P0).
2. **Cerrar la exposición HTTP sin autenticación** del portal y de la ruta `/1.0/` que llega a la CA (P0).
3. **Habilitar notificaciones y monitoreo de vencimientos** (P1).
4. **Aplicar la política de emisión** (`config/ca-policy-template.json`) y verificar custodia de `root_ca_key` (P1).
5. **Rediseñar el panel** como aplicación con autenticación, RBAC, inventario y auditoría, sin tocar el contenedor de CA en producción (P1).

---

## 14.1 Método y limitaciones

### Fuentes utilizadas

| Fuente | Uso |
|---|---|
| Repositorio `acpcristian/GAMEA-PKI-SSL-TLS` | Inventario de código, compose, scripts, docs y políticas. |
| Coolify API (MCP, solo lectura) | Estado de la aplicación, dominios, volúmenes, variables, despliegues, notificaciones y servidor. |
| Pruebas HTTP/HTTPS locales | Verificación de disponibilidad y exposición real de CA y portal. |
| Documentación `docs/01`–`docs/13` | Línea base declarada y procedimientos existentes. |

### Limitaciones relevantes

- **No hay MCP de terminal/SSH** en esta sesión: solo existe el MCP de Coolify. Por tanto, no se pudieron ejecutar comandos de diagnóstico dentro del host (`ufw`, `ss`, `timedatectl`, `docker exec`, `ca.json`, etc.).
- Las comprobaciones de sistema operativo, firewall, hora, puertos en escucha y custodia de la raíz quedan como **⚪ No verificables** hasta ejecutar `scripts/auditoria-readonly.sh` en el servidor o habilitar un acceso SSH controlado.
- Las pruebas de exposición desde Internet no se realizaron; solo desde la estación administrativa.

### Evidencia de disponibilidad (solo lectura)

```text
GET  https://172.16.100.120:9000/health                      -> 200
GET  https://172.16.100.120:9000/roots.pem                   -> 200
GET  http://172.16.100.120/ (Host: ssl.ca.elalto.gob.bo)     -> 200
GET  http://172.16.100.120/health (Host: ssl.ca...)          -> 200
GET  https://172.16.100.120/ (Host: ssl.ca.elalto.gob.bo)    -> 503
GET  http://172.16.100.120/ (Host: panelssl...sslip.io)      -> 200
```

Interpretación: la CA responde en `:9000`; el portal responde por HTTP en ambos dominios; **no hay publicación HTTPS operativa** para esos dominios (Traefik devuelve 503). La CA es alcanzable desde la red de la estación administrativa; falta verificar UFW/NAT y exposición desde Internet.

---

## 14.2 Línea base verificada

### Plataforma

| Elemento | Valor verificado |
|---|---|
| Coolify | `4.7.10` |
| Servidor | `localhost` (host de Coolify), Docker `29.10.1`, Compose `5.8.1`, Traefik `3.8.1` |
| Zona horaria del servidor (Coolify) | `UTC` |
| IP pública detectada por Coolify | `null` (no configurada) |
| Sentinel / métricas | Sentinel habilitado; métricas deshabilitadas |
| Escaneo de imágenes | Deshabilitado |
| Actualizaciones automáticas de seguridad | Deshabilitadas |
| Notificaciones SMTP | `smtp_enabled: false` |
| Notificaciones Telegram | `telegram_enabled: false` |
| Tareas programadas de la app | Ninguna |
| Despliegues en curso | Ninguno; último despliegue `finished` |

### Aplicación `gamea-step-ca`

| Elemento | Valor verificado |
|---|---|
| UUID | `j68uqracufs0utok9sompah0` |
| Proyecto | `GAMEA-PKI-SSL-TLS` (`production`) |
| Repositorio | `acpcristian/GAMEA-PKI-SSL-TLS`, rama `main`, commit desplegado `2d790f6` |
| Build pack | Docker Compose (`/docker-compose.yml`) |
| Estado | `running:healthy` |
| Dominios del portal | `http://panelssl.172.16.100.120.sslip.io`, `http://ssl.ca.elalto.gob.bo` |
| Puertos publicados | `9000:9000` (CA) |
| Volúmenes persistentes | `step-ca-data → /home/step`, `step-db-data → /var/lib/postgresql/data` |
| Variables (nombres) | `STEPCA_INIT_*`, `STEPCA_DB_PASSWORD`, `SERVICE_*` (claves duplicadas) |
| Montajes de archivo residuales | `/usr/local/bin/ca-entrypoint.sh`, `/etc/nginx/conf.d/default.conf`, `/usr/share/nginx/html/index.html` marcados como directorio |

### Servicios del compose

| Servicio | Imagen | Función | Estado |
|---|---|---|---|
| `gamea-step-db` | `postgres:16-alpine` | Persistencia de la CA | Saludable |
| `gamea-step-ca` | `smallstep/step-ca:0.30.2` (build local) | CA intermedia + API/ACME | Saludable |
| `gamea-pki-portal` | `nginx:1.27-alpine` (build local) | Portal estático + proxy a CA | Saludable |

### Hallazgos de configuración

- El portal publica `/health`, `/roots.pem` y **`/1.0/`** hacia la CA con `proxy_ssl_verify off` y `Host: ssl.ca.elalto.gob.bo`.
- El portal se sirve **solo por HTTP** en los dominios configurados; HTTPS devuelve 503.
- La CA se publica en `9000:9000` sin bind a una IP concreta.
- `ca/ca-entrypoint.sh` es la única copia del entrypoint; `scripts/ca-entrypoint.sh` se eliminó el 2026-12-10 (estaba desactualizado y no agregaba `"database": "stepca"`).
- El repositorio de GitHub es **público** (API pública responde 200 sin autenticación), exponiendo topología interna, IPs y nombres institucionales.

### 14.2.1 Resultados verificados en la auditoría del 2026-12-09

Ejecutada con `scripts/auditoria-readonly.sh` en `srv-sslpanel`.

**Servidor**

- Ubuntu 24.04.1 LTS, kernel `6.8.0-41-generic` (build de agosto 2024), VMware, 4 vCPU, 5,8 GiB RAM, 60 GB de disco (20 % usado), swap 3,8 GiB.
- Hostname `srv-sslpanel`; IP `172.16.100.120/26`; gateway `172.16.100.65`; DNS `172.16.100.2`.
- NTP sincronizado; zona horaria `Etc/UTC`.
- `unattended-upgrades` habilitado, pero el kernel es antiguo: verificar paquetes pendientes y reinicio.

**Red y firewall**

- `ufw status` → **inactive**.
- Puertos en `0.0.0.0`: `22`, `80`, `443`, `8000`, `8080`, `9000`, `6001`, `6002`.
- La cadena `DOCKER-USER` está vacía: **UFW no filtra los puertos publicados por Docker**.
- `9000` (CA) está publicado en todas las interfaces.
- `sshd`: `permitrootlogin without-password`, `passwordauthentication yes`, sin `AllowUsers`.
- `fail2ban` y `auditd` → **inactivos**.

**DNS**

- Interno: `ssl.ca.elalto.gob.bo` → `172.16.100.120`; NS `srv-dc-01`; SOA serial 351.
- Público: `ssl.ca.elalto.gob.bo` **sin registro A** (no resoluble desde Internet).
- Público: `elalto.gob.bo` NS = **`ns1.elalto.gob.bo`**, que resuelve a **`200.105.141.130`** (no Cloudflare, contrario a `docs/02`). SOA serial `2022012655`, hostmaster `hostmaster.elato.gob.bo` (typo).
- El host no resuelve `ns1.elalto.gob.bo` con el DNS interno; además, `dig @200.105.141.130` devuelve **connection refused** desde el servidor. El resolver público 1.1.1.1 sí obtiene el SOA, por lo que la zona existe pero el servidor no puede consultar/actualizar directamente el NS. Verificar desde otra red antes de diseñar DNS-01.
- Público: `gamea.gob.bo` NS = `ns.gamea.gob.bo`.

**Docker**

- Docker 29.10.1, Compose 5.8.1.
- Contenedores: portal, CA, PostgreSQL, `coolify`, `coolify-db`, `coolify-redis`, `coolify-proxy`, `coolify-sentinel` y `coolify-proxy-error-pages`.
- Los contenedores de la app llevan sufijo de despliegue (`...-j68uqracufs0utok9sompah0-20261209T030724`): **los scripts con nombre fijo `gamea-step-ca` fallan** tras un redeploy.
- Volúmenes: `step-ca-data`, `step-db-data`; sin respaldo.

**CA**

- `https://127.0.0.1:9000/health` → `{"status":"ok"}`.
- Certificado TLS del servidor CA: `CN=Step Online CA`, emitido por la CA intermedia, vigencia **24 h** y renovación automática a 2/3 de la vida. Al momento de la auditoría el SAN incluía `DNS:ssl.ca.elalto.gob.bo` e `IP:172.16.100.120`; **corregido a DNS-only** el 2026-12-09 (ver 14.12.D).
- **`root_ca_key`: PRESENTE al momento de la auditoría**, clave EC de 314 bytes, modo `600`, **cifrada con passphrase** (PEM `-----BEGIN EC PRIVATE KEY-----`; `openssl pkey` solicita passphrase). La passphrase no se verificó en ese momento. La custodia offline **no se cumplía**; fue retirada del contenedor y cifrada el 2026-12-09 (ver 14.12.D).
- `intermediate_ca_key`: PRESENTE (correcto).
- **`claims`, `policy` y `crl`: vacíos en `ca.json`** (`{}`) al momento de la auditoría. No hay `provisioners` embebidos (`0`). La vigencia de 24 h del certificado TLS propio de la CA **no** depende de `authority.claims`: es fija en el código de `step-ca` (ver P0-6).
- `crl` vacío → CRL deshabilitado; el retiro de la clave raíz no debería afectar la generación de CRL. Confirmar el valor por defecto antes de ejecutar.
- PostgreSQL responde `accepting connections`; 27 tablas, incluyendo `provisioners`, `authority_policies`, `x509_certs`, `revoked_x509_certs` y tablas ACME. La tabla `certificates` no existe; el conteo correcto es `x509_certs`.
- **`x509_certs`: 0 certificados emitidos.** No hay certificados de clientes que puedan romperse al aplicar política/claims.
- `authority_policies` es una tabla clave-valor (`nkey`, `nvalue`) con 0 filas; no contiene una política JSON.
- `provisioners` también es una tabla clave-valor (`nkey`/`nvalue` bytea) con **1 fila**; no tiene columnas `name`, `type`, `claims` ni `data`. El contenido está cifrado/binario y no se puede listar por SQL sin la clave de la CA. Usar `step ca provisioner list` (puede pedir la contraseña del provisioner admin) y filtrar solo `name`, `type`, `claims`.
- Los logs de la CA no muestran eventos de renovación todavía; el certificado vence el **2026-12-10 03:08:05 UTC**.

**Portal**

- HTTP `200`; HTTPS `503`; `/1.0/` `404`; `/roots.pem` `200`.

**Respaldos y tareas**

- `/var/backups/gamea-pki` **no existe**.
- `crontab -l` vacío; sin tareas programadas en Coolify.
- No hay respaldo de PostgreSQL ni de `/home/step`.

**Actualizaciones**

- **Reinicio requerido** (`/var/run/reboot-required`).
- Hay paquetes actualizables de `noble-updates` y `noble-security` (apparmor, dbus, cloud-init, cryptsetup, grub, etc.). El kernel en ejecución sigue siendo `6.8.0-41-generic`.

**Despliegue**

- Último despliegue `916ccf3` (“nuevo prompts”) a las 03:07 UTC; recreó CA, DB y portal. No figura como webhook/API/MCP, pero **cualquier despliegue reinicia la CA**; coordinar ventana.

---

## 14.3 Contradicciones entre el prompt y la realidad

| # | El prompt asume | Realidad verificada | Decisión recomendada |
|---|---|---|---|
| 1 | CA en `ca.elalto.gob.bo` | CA en `ssl.ca.elalto.gob.bo:9000` | **Mantener** `ssl.ca...` como canónico. Si se desea alias, agregar `ca.elalto.gob.bo` como SAN/A record **sin retirar** el actual. |
| 2 | Panel en `ssl-manager.elalto.gob.bo` | Portal en `ssl.ca.elalto.gob.bo` y `panelssl...sslip.io` | Agregar `ssl-manager.elalto.gob.bo` como dominio adicional del nuevo panel; no renombrar el actual hasta migrar clientes. |
| 3 | DNS autoritativo `ns1.elalto.gob.bo` | Auditoría: `elalto.gob.bo` NS = **`ns1.elalto.gob.bo`** (no Cloudflare); `gamea.gob.bo` NS = `ns.gamea.gob.bo` | Verificar IP/SOA/autoridad de `ns1`; el DNS-01 debe diseñarse según el servidor real (RFC2136/TSIG o acme-dns), no asumir Cloudflare. |
| 4 | Estructura `/opt/ssl-manager/` con compose propio | Despliegue gestionado por **Coolify** | Usar `/opt/ssl-manager/` solo para scripts, documentación y respaldos del host; **no** mover los contenedores gestionados por Coolify. |
| 5 | Nginx como proxy inverso principal | **Traefik** de Coolify ya ocupa 80/443 | No agregar un Nginx en 80/443. Usar Traefik/Coolify o un Nginx en puertos alternos para componentes nuevos. |
| 6 | Cert Warden + step-ca | Solo step-ca | Cert Warden **solo** para certificados públicos; step-ca **solo** para internos. No fusionar jerarquías. |
| 7 | Panel con login/MFA/inventario/auditoría | Portal estático sin autenticación | Construir aplicación nueva; no sobrecargar el portal actual. |
| 8 | Acceso público al panel | Sin IP pública configurada, sin NAT verificado, HTTP sin auth | **No publicar** hasta tener TLS + autenticación + restricciones + pruebas. |
| 9 | Distribución Linux/Windows | Scripts manuales por host | Orquestación pull-based con agentes y validación/rollback; evitar push con llaves SSH centrales. |
| 10 | Alertas 30/15/7/3/1 + errores | SMTP y Telegram deshabilitados; sin scheduler | Implementar monitor con deduplicación e historial; habilitar canales tras probar credenciales. |
| 11 | Respaldos y recuperación | El respaldo no incluye PostgreSQL | **Corregir** antes de cualquier otra fase; el estado de la CA ya no está solo en `/home/step`. |
| 12 | Herramientas MCP para terminal/SSH/Docker | Solo MCP de Coolify (sin shell) | Ejecutar auditoría con script de solo lectura o habilitar un MCP SSH restringido. |
| 13 | Documentación en `/opt/ssl-manager/documentation/` | Documentación en `docs/` del repo | Mantener el repo como fuente de verdad y publicar copia en el host si se requiere. |
| 14 | Active Directory “si existe” | No verificado | Descubrir dominio/DC antes de diseñar GPO o LDAP/OIDC. |
| 15 | Certificados de 30 días y renovación | `authority.claims` aplicado (min 5m / default y max 720h); el certificado TLS propio de la CA sigue a 24 h por diseño, con renovación automática | Verificar emisión sin `--not-after` y monitorear la renovación del TLS propio. |

---

## 14.4 Matriz de cumplimiento por fase

Leyenda: ✅ cumple · 🟡 parcial · 🔴 no cumple · ⚪ no verificable.

### Fase 1 — Auditoría y diagnóstico

| Requisito | Estado | Evidencia / brecha |
|---|---|---|
| SO, CPU, RAM, disco, IP, rutas | ⚪ | No hay acceso shell; el repo declara Ubuntu 24.04.1. |
| DNS interno/público | 🟡 | Documentado (`docs/02`), sin evidencia de ejecución reciente. |
| Hora/NTP | ⚪ | Coolify reporta `UTC`; hora del host sin verificar. |
| Firewall y puertos | ⚪ | `docs/10` recomienda UFW; no hay evidencia de reglas aplicadas. |
| Docker y contenedores | ✅ | Docker 29.10.1, Compose 5.8.1, app saludable. |
| Informe formal de diagnóstico | 🔴 | No existe informe con salidas y evidencias. |

### Fase 2 — Red y DNS

| Requisito | Estado | Evidencia / brecha |
|---|---|---|
| Resolución interna `ssl.ca...` | 🟢 | Verificado: `ssl.ca.elalto.gob.bo → 172.16.100.120` en DNS interno `172.16.100.2`. |
| Delegación pública | 🟡 | Verificado: `elalto.gob.bo` NS = `ns1.elalto.gob.bo` → `200.105.141.130`; no Cloudflare. `gamea.gob.bo` NS = `ns.gamea.gob.bo`. |
| IP pública / NAT | 🔴 | Coolify reporta `public_ipv4: null`; sin verificación externa. |
| DNS-01 automatizable | 🔴 | No hay token Cloudflare ni API confirmada; el NS real es `ns1`. Requiere RFC2136/TSIG o acme-dns CNAME. |
| HTTP-01 | 🔴 | 80/443 los controla Traefik; NAT no verificado. |

### Fase 3 — Preparación y hardening

| Requisito | Estado | Evidencia / brecha |
|---|---|---|
| Ubuntu actualizado | ⚪ | Sin acceso shell. |
| NTP / zona horaria | 🟡 | Servidor Coolify en UTC; operación institucional requiere `America/La_Paz`. |
| Docker instalado | ✅ | Verificado. |
| UFW | ⚪ | Recomendado, no verificado. |
| SSH restringido | ⚪ | Sin verificación. |
| Fail2ban / auditoría / hardening | 🔴 | No documentado ni implementado. |
| Actualizaciones de seguridad | 🔴 | Coolify: `is_auto_security_updates_enabled: false`. |

### Fase 4 — Cert Warden

| Requisito | Estado | Evidencia / brecha |
|---|---|---|
| Contenedor Cert Warden | 🔴 | No existe. |
| Persistencia y volúmenes | 🔴 | No existe. |
| ACME DNS-01 público | 🔴 | No existe. |
| Integración con panel | 🔴 | No existe. |

### Fase 5 — Smallstep step-ca

| Requisito | Estado | Evidencia / brecha |
|---|---|---|
| CA intermedia operativa | ✅ | `gamea-step-ca` saludable, `:9000`. |
| PostgreSQL | ✅ | `gamea-step-db` saludable. |
| Healthcheck | ✅ | Definido en compose y operativo. |
| Custodia de raíz | 🟡 | Script `retirar-root-key.sh` y doc; **sin evidencia** de ejecución y verificación. |
| Política de emisión | 🔴 | Plantilla en `config/`; no hay mecanismo que la aplique. |
| Provisioner ACME | 🔴 | Solo JWK administrativo. |
| Revocación / CRL | 🔴 | No documentado. |
| Rotación de intermedia | 🔴 | No documentado. |
| Respaldo con PostgreSQL | 🔴 | `backup.sh` solo copia `/home/step`. |

### Fase 6 — Panel web

| Requisito | Estado | Evidencia / brecha |
|---|---|---|
| HTTPS | 🔴 | `https://172.16.100.120/` con Host devuelve 503. |
| Login / MFA | 🔴 | Portal estático sin autenticación. |
| Roles y permisos | 🔴 | No existe. |
| Inventario de certificados | 🔴 | No existe; solo la DB de la CA. |
| Historial / auditoría | 🔴 | No existe. |
| Alertas en panel | 🔴 | No existe. |
| Aislamiento de endpoints públicos | 🔴 | `/1.0/` y `/roots.pem` se sirven por el mismo portal sin auth. |

### Fase 7 — Distribución

| Requisito | Estado | Evidencia / brecha |
|---|---|---|
| Instalación de raíz Linux | ✅ | `linux/instalar-ca.sh` con fingerprint. |
| Emisión Linux | ✅ | `linux/solicitar-certificado.sh`. |
| Renovación Linux | 🟡 | `renovar-certificado.sh`; sin validación previa ni rollback. |
| Instalación/renovación Windows | 🟡 | `solicitar-certificado.ps1` corregido: sin process substitution, contraseña del PFX en archivo temporal, limpieza garantizada y `-KeepPrivateKey`/`-SkipIis`. Falta probarlo en un Windows Server real. |
| IIS binding | 🟡 | `AddSslCertificate`; sin validación ni rollback. |
| Orquestación central | 🔴 | No existe. |
| Validación certificado/clave/SAN/cadena | 🔴 | No implementada. |
| Rollback | 🔴 | No implementado. |
| GPO / AD | 🔴 | AD no verificado. |

### Fase 8 — Alertas

| Requisito | Estado | Evidencia / brecha |
|---|---|---|
| SMTP | 🔴 | `smtp_enabled: false`. |
| Telegram | 🔴 | `telegram_enabled: false`. |
| Umbrales 30/15/7/3/1/0 | 🔴 | No existe monitor. |
| Errores de renovación/distribución | 🔴 | No existe. |
| Deduplicación e historial | 🔴 | No existe. |

### Fase 9 — Seguridad

| Requisito | Estado | Evidencia / brecha |
|---|---|---|
| Mínimo privilegio | 🟡 | Contenedor CA corre como `step`; falta revisión de host. |
| MFA | 🔴 | No existe. |
| Gestión de secretos | 🟡 | Secretos en Coolify; sin gestor dedicado; variables duplicadas. |
| Protección de claves | 🟡 | Raíz supuestamente offline; sin evidencia. |
| HTTPS | 🔴 | Panel/CA API por HTTP en el portal. |
| Firewall | ⚪ | Recomendado, no verificado. |
| Auditoría | 🔴 | No existe auditoría de aplicación. |
| Fuerza bruta | 🔴 | No documentado. |
| Respaldos cifrados | 🟡 | GPG AES-256, pero incompletos (Postgres) y passphrase en argumentos. |
| Repositorio | 🔴 | Repo público con topología interna. |
| Escaneo de imágenes | 🔴 | Deshabilitado. |

### Fase 10 — Pruebas

| Requisito | Estado | Evidencia / brecha |
|---|---|---|
| 17 pruebas del prompt | 🔴 | `docs/13` documenta 7; no hay evidencia de ejecución. |
| Emisión pública | 🔴 | No existe Cert Warden. |
| Notificación correo/Telegram | 🔴 | Canales deshabilitados. |
| Distribución Windows/IIS | 🔴 | Sin prueba evidenciada. |
| Restauración desde respaldo | 🔴 | Procedimiento incompleto por PostgreSQL. |
| Auditoría | 🔴 | No existe. |

---

## 14.5 Brechas críticas de producción

### P0 — Bloqueantes

#### P0-1. El respaldo no respalda el estado real de la CA

- **Problema confirmado:** el compose migró la base de datos de la CA a **PostgreSQL** (`gamea-step-db`), pero `scripts/backup.sh` solo ejecuta `docker cp gamea-step-ca:/home/step`. El volumen `step-db-data` **no se copia**. Además, `/var/backups/gamea-pki` **no existe**: nunca se ejecutó un respaldo.
- **Impacto:** una restauración desde el respaldo actual puede dejar la CA sin base de datos (provisioners, revocaciones, historial, posiblemente estado ACME), es decir, **DR no confiable**.
- **Acción:** ejecutar un respaldo inicial inmediato, agregar `pg_dump` (o snapshot consistente del volumen) al respaldo, incluir `ca.json`, certificados y `intermediate_ca_key`, y **probar la restauración en un entorno aislado**.
- **Estado 2026-12-10:** `backup.sh` incluye `pg_dump` y `/home/step`, aborta si detecta `root_ca_key` y se verificó el contenido y `pg_restore -l` del respaldo `043420`. Unidades systemd instaladas y timer activo (próxima ejecución `2026-12-11 03:37 UTC`); respaldo `20261210-130419` verificado y **prueba de restauración OK** (`provisioners=2`). Queda pendiente el simulacro periódico y la copia externa semanal.
- **Riesgo de la corrección:** bajo si se hace como script nuevo y se valida antes de reemplazar el cron.

#### P0-2. Panel y rutas de la CA sobre HTTP sin autenticación

- **Problema confirmado:** el portal responde HTTP 200 en `ssl.ca.elalto.gob.bo` y en `panelssl...sslip.io`; `nginx.conf` proxyfica `/1.0/` hacia la CA con `proxy_ssl_verify off`. No hay login ni restricción por red. La auditoría devolvió `404` en `/1.0/`, pero la ruta sigue configurada y puede exponer subrutas.
- **Impacto:** cualquier equipo que alcance el puerto 80 puede consultar el portal y potencialmente rutas de la CA; no hay trazabilidad de acceso.
- **Acción:** separar endpoints públicos (`/health`, `/roots.pem`) del panel administrativo; eliminar o restringir `/1.0/`; exigir HTTPS y autenticación antes de publicar.
- **Estado 2026-12-11:** mitigado y desplegado (`68765fa`); `/1.0/*` responde `404`. HTTPS responde `200` con certificado interno. **Pendiente:** auth/MFA para rutas administrativas y reducción de `CA_CIDRS` tras inventario. No hay funciones administrativas nuevas publicadas.
- **Riesgo de la corrección:** medio; requiere ventana de mantenimiento y validar que ningún cliente use el portal para ACME.

#### P0-3. No hay HTTPS operativo para el panel

- **Problema:** Traefik devuelve 503 en 443 para los dominios del portal; los dominios están configurados como `http://`.
- **Impacto:** credenciales y sesiones viajarían en claro; incumple el requisito del prompt.
- **Acción:** definir estrategia TLS: Let's Encrypt (si hay DNS público + NAT 80/443) o certificado de la CA interna (si el panel es solo interno) + distribución de la raíz. No habilitar acceso público sin esto.
- **Estado 2026-12-11:** resuelto. `https://ssl.ca.elalto.gob.bo/`, `/roots.pem` y `/health` responden `200`; `/1.0/health` responde `404`. Certificado interno SAN `DNS:ssl.ca.elalto.gob.bo`, emisor intermedio GAMEA, vigencia `2026-12-10` → `2027-01-09`. El router manual por nombre devolvía `503` porque el file provider no resolvía el servicio; se reemplazó por labels Docker (`portal-https-docker`, prioridad 200) y el YAML dinámico solo carga el certificado. Renovación automática creada; **pendiente** instalar y probar el timer.
- **Riesgo residual:** bajo; el certificado es interno y la renovación depende del timer. Mantener el HTTP solo para bootstrap con verificación de huella.

#### P0-4. Exposición de puertos sin firewall

- **Problema confirmado:** `ufw status` → **inactive**. `ss` muestra `22`, `80`, `443`, `8000`, `8080`, `9000`, `6001` y `6002` en `0.0.0.0`. La cadena `DOCKER-USER` está vacía, por lo que UFW no filtraría los puertos publicados por Docker.
- **Impacto:** cualquier equipo con ruta al servidor puede acceder a Coolify (`8000`), Traefik (`8080`), la CA (`9000`) y los servicios de terminal/realtime (`6001/6002`). Si existe NAT público, quedarían expuestos a Internet.
- **Acción:** verificar NAT y alcance desde fuera de la LAN; implementar reglas en `DOCKER-USER` (no solo UFW) para restringir `9000`, `8000`, `8080`, `6001/6002` a subredes administrativas; restringir SSH.
- **Estado 2026-12-11:** etapa 1 aplicada y persistida (`GAMEA-PKI` en `DOCKER-USER`, `-i ens160`, allow interno a `80/443/9000`). En el repo está preparado `ADMIN_PORTS=8000,8080,6001,6002` solo desde `ADMIN_CIDRS`, el `DROP` por defecto de TCP nuevo y el `LOG` rate-limited de `9000` (`GAMEA-PKI-9000`). **Pendiente:** aplicar en ventana, validar desde la estación de administración y ejecutar la auditoría de `9000` antes de reducir `CA_CIDRS`.
- **Riesgo:** medio; un error puede cortar el acceso administrativo. Requiere ventana y acceso de consola.

#### P0-5. Sin monitoreo de vencimientos ni alertas

- **Problema:** no hay scheduler, ni SMTP, ni Telegram, ni consulta periódica de expiración.
- **Impacto:** un certificado puede vencer sin aviso; el prompt exige 30/15/7/3/1/0.
- **Acción:** implementar monitor + deduplicación + historial; habilitar canales tras probar credenciales.
- **Riesgo:** bajo (aditivo).

#### P0-6. Certificado TLS propio de la CA: 24 h fijas con renovación automática

- **Problema confirmado:** el certificado del servidor `:9000` tiene 24 h (`Dec 9 04:26:48 → Dec 10 04:27:48 UTC`) y se regenera en cada arranque. En `step-ca` 0.30.2 la vigencia es **fija por código**: `authority.GetTLSCertificate()` usa `NotAfter = now + 24h` y `ca.getTLSConfig()` arranca un renovador que la renueva a 2/3 de la vida (≈16 h). No es configurable desde `ca.json`.
- **Corrección de diagnóstico:** `tls.duration`, `tls.type`, `tls.certFile` y `tls.keyFile` **no aplican** al servidor de `step-ca`. El bloque `tls` solo configura cifrados y versiones; la ruta de certificado por archivo existe únicamente para aplicaciones que embeben la librería (`WithTLSConfig`, p. ej. `acme-proxy`). Verificado: con `tls.type=file` y la cadena en disco, el arranque siguió registrando `Building new tls configuration using step-ca x509 Signer Interface`.
- **Impacto:** bajo. La renovación es interna y usa el mismo intermedio; no hay dependencia externa. El riesgo afectaría solo a clientes con *pinning* del certificado del servidor, no a quienes confían en la raíz.
- **Acción:** aceptar el comportamiento nativo y monitorearlo. Para DNS-only, editar `dnsNames` en `ca.json` (solo `ssl.ca.elalto.gob.bo`) y reiniciar: el certificado se regenera con ese SAN. Si se exigiera un certificado de 720 h en el endpoint, la única vía es terminar TLS en un proxy delante de `:9000` (cambio de arquitectura, clase C).
- **SAN IP de la CA:** el `ca.json` en producción quedó con `dnsNames: ["ssl.ca.elalto.gob.bo"]` y el certificado se regeneró sin SAN IP. El default del compose se corrigió en la rama `auditoria` (`DOCKER_STEPCA_INIT_DNS_NAMES=ssl.ca.elalto.gob.bo`), de modo que una recreación del volumen no reintroduzca la IP.
- **Helpers:** `scripts/aplicar-politica.sh` prepara (y con `--apply` aplica) claims/política preservando `db`/`tls`; `scripts/retirar-root-key.sh` verifica la clave pública, cifra la copia, exige confirmación offline y recién entonces retira la raíz.
- **Riesgo:** bajo; solo requiere un reinicio breve si se cambia `dnsNames`.

#### P0-7. `root_ca_key` presente, cifrada y con política/claims aplicados

- **Problema confirmado:** `root_ca_key` está **PRESENTE**, es una clave EC de 314 bytes **cifrada con passphrase** y con modo `600`, en el contenedor de producción. `openssl pkey` solicita passphrase; sin ella no se puede verificar la clave pública. `claims`/`policy` ya se aplicaron; `crl` está vacío (deshabilitado) y `x509_certs=0`.
- **Impacto:** la custodia offline de la raíz **no se cumple**; un compromiso del host más la passphrase permitiría firmar una nueva CA intermedia o certificados de confianza. La passphrase debe custodiarse separada de la copia offline.
- **Acción:** respaldar `/home/step` + PostgreSQL, verificar la copia, verificar `root_ca_key` con su passphrase, retirarla a custodia offline cifrada, reiniciar y validar. El helper `scripts/retirar-root-key.sh` acepta `ROOT_KEY_PASS_FILE` o solicita la passphrase.
- **Riesgo:** alto; el retiro de la clave raíz es clase **D** y requiere ventana, copia verificada, passphrase y acceso de consola. `crl` vacío reduce el riesgo funcional.

### P1 — Alto

1. **Política de emisión no aplicada:** `config/ca-policy-template.json` es solo plantilla; sin política, la CA podría emitir para dominios no autorizados y con vigencias no institucionales. Verificar `ca.json` y aplicar con respaldo.
2. **Repositorio público:** expone IPs, gateway, DNS, FQDN y arquitectura. Hacer privado (con deploy key/GitHub App) o sanitizar.
3. **Custodia de raíz incumplida:** `root_ca_key` está **PRESENTE** y cifrada con passphrase en el contenedor. Retirarla a custodia offline cifrada, verificar la copia, custodiar la passphrase por separado y documentar ubicación, responsables y recuperación.
4. **Bug PowerShell 5.1 (corregido el 2026-12-13):** `windows/solicitar-certificado.ps1` usaba `<(...)`, error de parseo en Windows PowerShell 5.1. Ahora escribe la contraseña del PFX en un archivo temporal, valida con `#Requires -Version 5.1`, comprueba `step`/raíz/administrador y limpia PFX, contraseña y clave privada en `finally`.
5. **Entrypoint consolidado:** se eliminó `scripts/ca-entrypoint.sh`; el compose usa `ca/ca-entrypoint.sh`.
6. **Provisioners sin inventariar:** la base tiene tablas ACME, pero no se confirmó qué provisioners están activos (`provisioners` está en PostgreSQL, no en `ca.json`). La tabla es clave-valor (`nkey`/`nvalue` bytea) con 1 fila y no se puede listar por SQL; usar `step ca provisioner list` filtrando solo `name`, `type` y `claims`. Documentar y agregar ACME con política restringida si falta.
7. **Sin inventario ni auditoría de aplicación:** la DB de la CA no es un inventario institucional. Crear app complementaria.
8. **Sin MFA ni RBAC:** el panel nuevo debe nacer con autenticación fuerte y roles.
9. **Imágenes sin pin por digest:** `postgres:16-alpine` y `nginx:1.27-alpine` flotan; fijar digest tras probar.
10. **Sin escaneo de imágenes ni auto-updates:** habilitar con ventana y política de parches.
11. **Zona horaria UTC:** alinear a `America/La_Paz` para alertas y auditoría (verificar impacto en contenedores antes de cambiar).
12. **Variables duplicadas y montajes residuales:** limpiar en una ventana controlada; los montajes de archivo marcados como directorio pueden ser residuos de iteraciones anteriores.
13. **Logs del portal sin rotación:** agregar `logging` como en CA/DB.
14. **Passphrase de respaldo en argumentos:** `gpg --passphrase` es visible en la lista de procesos; usar `--passphrase-file` con permisos 600 o `age`.
15. **SSH con autenticación por contraseña:** `passwordauthentication yes` y `permitrootlogin without-password`; `fail2ban` y `auditd` inactivos. Deshabilitar contraseñas tras validar claves, restringir `AllowUsers` y habilitar protección de fuerza bruta/auditoría.
16. **Kernel antiguo y reinicio pendiente:** `6.8.0-41-generic` (agosto 2024); `/var/run/reboot-required` existe y hay paquetes de `noble-updates`/`noble-security` pendientes. Planificar parches y reinicio en ventana. *(Reconfirmado 2026-12-13: en ejecución `6.8.0-41`, kernel instalado `6.8.0-155`; `needrestart` difirió `docker.service`, cuyo reinicio afecta a la CA y al portal. Procedimiento preparado en `docs/18-ventana-kernel.md`.)*
17. **Scripts con nombre de contenedor fijo:** `healthcheck.sh`, `backup.sh` y `retirar-root-key.sh` usan `gamea-step-ca`; Coolify crea `gamea-step-ca-<app>-<timestamp>`. Resolver el nombre con `docker ps --filter name=gamea-step-ca --format '{{.Names}}'`.
18. **Documentación DNS corregida parcialmente:** `docs/02` y `docs/09` se actualizaron con el NS real `ns1.elalto.gob.bo` → `200.105.141.130`; SOA serial `2022012655`, hostmaster con typo (`hostmaster.elato.gob.bo`). Falta confirmar autoridad real y mecanismo de actualización (RFC2136/TSIG o acme-dns).
19. **Certificado TLS propio de la CA a 24 h:** no es configurable (fijo en `step-ca` 0.30.2) y se renueva automáticamente a 2/3 de la vida; monitorear que la renovación ocurra y no intentar ampliarlo con `claims`.
20. **Plantilla de política incompleta:** `*.elalto.gob.bo` solo cubre un nivel y **no** autoriza `ssl.ca.elalto.gob.bo`; agregar `*.ca.elalto.gob.bo`. Además, con `allow.dns` los SANs IP quedan denegados: decidir si se permiten `172.16.100.0/24`, `10.0.0.0/8` o ninguno. No aplicar la plantilla sin revisar los nombres reales.

### P2 — Medio

- Documentación desactualizada (BadgerDB, restauración, puertos, dominios).
- Falta de changelog y de plantilla de evidencia de pruebas.
- Falta de runbooks de incidentes (CA caída, clave comprometida, vencimiento masivo).
- Falta de inventario formal de servidores/certificados y tabla de puertos.
- Falta de entorno de staging; el prompt prohíbe asumir que existe.
- Falta de política de retención de logs/auditoría.

---

## 14.6 Arquitectura objetivo recomendada (no disruptiva)

```text
                         Internet / Red institucional
                                     │
                          ┌──────────▼──────────┐
                          │  Firewall / NAT      │
                          │  80/443 solo público │
                          │  9000/8000 solo adm. │
                          └──────────┬──────────┘
                                     │
                    ┌────────────────▼─────────────────┐
                    │  Coolify / Traefik (172.16.100.120) │
                    │  TLS, rutas, auth de borde          │
                    └───┬───────────────┬───────────────┬─┘
                        │               │               │
          ┌─────────────▼──────┐  ┌─────▼──────────┐  ┌─▼────────────────┐
          │ Panel institucional │  │ Cert Warden    │  │ Portal público    │
          │ (nuevo, auth+MFA)   │  │ (públicos)     │  │ /health /roots    │
          │ RBAC + inventario   │  │ ACME DNS-01    │  │ sin admin         │
          └───────┬─────────────┘  └─────┬──────────┘  └───────────────────┘
                  │                      │
                  │ API metadata         │ API metadata
          ┌───────▼─────────────┐  ┌─────▼──────────┐
          │ PostgreSQL panel     │  │ DNS/acme-dns    │
          │ (inventario/auditoría)│ │ ns1 / RFC2136   │
          └──────────────────────┘  └────────────────┘
                  │
          ┌───────▼──────────────────────────────┐
          │ step-ca interno (ssl.ca...:9000)      │
          │ CA intermedia + JWK/ACME + política   │
          └───────┬──────────────────────────────┘
                  │ emisión/renovación
      ┌───────────┴────────────┐
      │ Linux (Nginx/Apache)    │  Windows (IIS) 
      │ agentes pull + validación│  agentes pull + validación
      └─────────────────────────┘
```

### Decisiones de arquitectura

1. **Coolify sigue siendo el orquestador.** No migrar a compose manual.
2. **Componentes nuevos = aplicaciones nuevas** en Coolify (o proyecto separado), no editar el compose de `gamea-step-ca` en caliente.
3. **Dos CAs con propósitos distintos:** Cert Warden para públicos (Let's Encrypt/ACME), step-ca para internos. El panel solo agrega metadatos.
4. **Panel separado del portal público.** El portal puede quedar como página de confianza/descarga de raíz; el panel administrativo va detrás de auth.
5. **Distribución pull-based:** cada servidor renueva y valida localmente; el panel recibe estado. Evita llaves SSH centrales y puertos entrantes.
6. **PostgreSQL del panel separado** del PostgreSQL de la CA (aislamiento de fallos y respaldos).
7. **Backups con PostgreSQL incluido** y restauración probada.
8. **Secretos en Coolify o gestor dedicado**, nunca en Git ni en documentación.

### Puertos objetivo (a confirmar en documentación oficial)

| Puerto | Servicio | Exposición |
|---|---|---|
| 22 | SSH | Solo administración |
| 80 | Traefik (redirect/ACME) | Público solo si se requiere HTTP-01 |
| 443 | Traefik (panel/portal) | Público solo tras auth/TLS |
| 8000 | Coolify | Solo administración |
| 9000 | step-ca | Solo subredes internas autorizadas |
| 5432 | PostgreSQL | Solo red Docker interna |
| Nuevos | Cert Warden / panel / acme-dns | Definir según documentación oficial; no inventar |

---

## 14.7 Escenarios y acciones del prompt que conviene ajustar

Estos ajustes **mejoran la seguridad y reducen el riesgo de romper producción**, sin cambiar el objetivo general.

1. **No renombrar la CA.** Mantener `ssl.ca.elalto.gob.bo:9000`; un alias `ca.elalto.gob.bo` es opcional y debe convivir.
2. **No crear un Nginx en 80/443.** Traefik ya los ocupa. Usar Traefik o Nginx en puertos alternos.
3. **No usar `/opt/ssl-manager` para orquestar.** Coolify gestiona los contenedores; `/opt/ssl-manager` queda para scripts, docs y backups.
4. **Cert Warden solo para públicos.** No emitir certificados internos con Cert Warden ni públicos con step-ca.
5. **DNS-01 según el DNS real de `elalto.gob.bo`.** Verificado: NS público `ns1.elalto.gob.bo` → `200.105.141.130`; no Cloudflare. Diseñar RFC2136/TSIG o acme-dns CNAME según el servidor real.
6. **acme-dns para `gamea.gob.bo`.** Delegar `_acme-challenge.gamea.gob.bo` por CNAME; no exponer el DNS interno.
7. **No habilitar acceso público al panel** hasta tener TLS + auth + MFA + restricciones + pruebas.
8. **Separar portal público y panel administrativo** en rutas/dominios distintos.
9. **Eliminar o restringir `/1.0/`** del portal; los clientes deben usar `:9000` con TLS y firewall.
10. **Distribución pull-based** con agentes y validación local; evitar push masivo con llaves SSH centrales.
11. **Validar antes de reemplazar:** `openssl`/`step certificate inspect`, correspondencia clave-certificado, SAN, cadena, `nginx -t`, binding IIS, health check, rollback.
12. **Respaldar PostgreSQL** además de `/home/step`; probar restauración.
13. **No rotar la contraseña de la CA sin procedimiento.** `STEPCA_INIT_PASSWORD` se usa en el init; el archivo `secrets/password` es el que manda después. Cambiarlo mal puede dejar la CA inoperable.
14. **No aplicar la política de CA en caliente** sin backup de `ca.json` y prueba de emisión permitida/denegada.
15. **No cambiar zona horaria ni red sin ventana** y sin verificar impacto en contenedores y alertas.
16. **PowerShell 5.1:** prohibir process substitution y características de PS7 en scripts de Windows Server.
17. **Repositorio privado** o sanitización de IPs/topología.
18. **Auditoría read-only primero:** sin MCP SSH, usar `scripts/auditoria-readonly.sh` y adjuntar salidas como evidencia.
19. **Definir un entorno de staging** (aunque sea un proyecto Coolify aparte) antes de cambios de política, panel o distribución.
20. **Criterio de “terminado”:** cada prueba debe tener evidencia (comando, salida, fecha, responsable), no solo documentación.

---

## 14.8 Plan de implementación por olas

Cada ola exige: respaldo previo, ventana, aprobación, validación y rollback. Ninguna ola modifica la CA en caliente sin backup.

### Ola 0 — Base documental y auditoría (sin cambios en producción)

| Tarea | Riesgo | Aprobación |
|---|---|---|
| Crear `AGENTS.md` con reglas y formato de respuesta | Ninguno | A |
| Crear `scripts/auditoria-readonly.sh` | Ninguno | A |
| Ejecutar auditoría read-only y adjuntar salida | Ninguno | A |
| Completar inventario de servidores/certificados/puertos | Ninguno | A |
| Corregir docs desactualizadas (PostgreSQL, dominios, DR) | Ninguno | A |

**Entregable:** informe de auditoría con evidencia y decisiones pendientes.

### Ola 1 — Continuidad y observabilidad (bajo riesgo)

| Tarea | Riesgo | Aprobación |
|---|---|---|
| Nuevo `scripts/backup-ca-full.sh` con `pg_dump` + `/home/step` + cifrado | Bajo | B |
| Prueba de restauración en entorno aislado | Bajo | B |
| Habilitar SMTP y Telegram en Coolify y probar | Bajo | B |
| Monitor de vencimientos + deduplicación + historial | Bajo | B |
| Alertas de salud de CA/portal y disco | Bajo | B |
| Rotación de logs del portal | Bajo | B |

**Entregable:** respaldo completo probado y alertas funcionando.

### Ola 2 — Cierre de exposición (medio)

| Tarea | Riesgo | Aprobación |
|---|---|---|
| Verificar UFW/NAT y restringir 9000/8000/22 | Medio | C |
| Restringir o eliminar `/1.0/` del portal | Medio | C |
| Separar portal público de panel administrativo | Medio | C |
| HTTPS del panel (LE o CA interna) | Medio | C |
| Habilitar 2FA en Coolify y revisar accesos | Bajo | B |
| Hacer privado el repositorio (deploy key/GitHub App) | Medio | C |

**Entregable:** panel/CA sin exposición insegura y con TLS.

### Ola 3 — PKI interna robusta (medio)

| Tarea | Riesgo | Aprobación |
|---|---|---|
| Verificar y aplicar política de emisión | Medio | C |
| Agregar provisioner ACME con política | Medio | C |
| Documentar revocación/CRL y rotación de intermedia | Bajo | B |
| Verificar custodia de raíz y respaldo offline | Bajo | B |
| Inventario de certificados (app MVP) + RBAC + auditoría | Medio | C |

**Entregable:** CA con política, ACME, revocación y panel con inventario.

### Ola 4 — Certificados públicos (medio)

| Tarea | Riesgo | Aprobación |
|---|---|---|
| Desplegar Cert Warden como app nueva | Medio | C |
| Configurar DNS-01 en `ns1.elalto.gob.bo` (RFC2136/TSIG o acme-dns) | Medio | C |
| Desplegar acme-dns y delegar `gamea.gob.bo` | Medio | C |
| Integrar inventario/alertas con Cert Warden | Bajo | B |

**Entregable:** certificados públicos automatizados y visibles en el panel.

### Ola 5 — Distribución automatizada (alto)

| Tarea | Riesgo | Aprobación |
|---|---|---|
| Agente Linux (systemd timer + validación + rollback) | Alto | C/D |
| Agente Windows (Task Scheduler + IIS + rollback) | Alto | C/D |
| Reporte de estado al panel | Medio | C |
| Pruebas en staging y despliegue gradual | Alto | C/D |

**Entregable:** distribución verificable con rollback y trazabilidad.

### Ola 6 — Validación final y entrega (medio)

| Tarea | Riesgo | Aprobación |
|---|---|---|
| Ejecutar las 17 pruebas del prompt con evidencia | Medio | B |
| Simulacro de recuperación (RPO/RTO) | Medio | C |
| Actualizar manuales, changelog y runbooks | Bajo | A |
| Capacitación y entrega | Bajo | A |

---

## 14.9 Cambios concretos propuestos al repositorio

### Ya incorporados en esta iteración (sin impacto en producción)

| Archivo | Propósito |
|---|---|
| `docs/14-analisis-brecha-prompt-vs-produccion.md` | Este análisis. |
| `AGENTS.md` | Protocolo operativo, reglas de seguridad y formato de respuesta. |
| `scripts/auditoria-readonly.sh` | Auditoría de solo lectura para Fase 1. |

### Propuestos (requieren aprobación)

| Archivo | Cambio | Riesgo |
|---|---|---|
| `scripts/backup.sh` | Agregar `pg_dump` y respaldo de `ca.json`/certificados; usar `--passphrase-file`. | Bajo |
| `scripts/restore.sh` | Restauración guiada con verificación de hash y `pg_restore`. | Bajo |
| `scripts/verificar-politica-ca.sh` | Verificar política aplicada sin exponer secretos. | Bajo |
| `docs/04`, `docs/11`, `docs/12` | Corregir PostgreSQL y DR. | Ninguno |
| `docs/15-runbooks.md` | Incidentes: CA caída, clave comprometida, vencimiento masivo, restauración. | Ninguno |
| `docs/16-inventario.md` | Inventario de servidores, certificados y puertos. | Ninguno |
| `docs/17-pruebas-evidencias.md` | Plantilla de evidencia para las 17 pruebas. | Ninguno |
| `windows/solicitar-certificado.ps1` | ~~Eliminar process substitution (PS 5.1).~~ Hecho el 2026-12-13. | Bajo |
| `scripts/ca-entrypoint.sh` | Eliminado el 2026-12-10; única copia en `ca/`. | — |
| `docker-compose.yml` | Rotación de logs del portal, pin de digests, hardening. | Medio |
| `portal/nginx.conf` | Restringir `/1.0/`, separar endpoints públicos. | Medio |
| Nuevo `panel/` | Aplicación con auth, RBAC, inventario, auditoría, alertas. | Medio |
| Nuevo `certwarden/` | Compose/plantilla de Cert Warden. | Medio |
| Nuevo `acme-dns/` | Compose/plantilla de acme-dns. | Medio |
| Nuevo `agents/` | Agentes Linux/Windows con validación y rollback. | Alto |

---

## 14.10 Pruebas y criterios de aceptación

| # | Prueba | Criterio de aceptación | Estado actual |
|---|---|---|---|
| 1 | DNS interno | `ssl.ca...` → `172.16.100.120` | 🟡 documentado |
| 2 | DNS público | Delegación y registros esperados | 🟡 documentado |
| 3 | HTTPS del panel | 200 con certificado válido y sin advertencias | 🔴 503 |
| 4 | Emisión pública | Cert Warden emite y renueva | 🔴 no existe |
| 5 | Emisión interna | `step ca certificate` válido | 🟡 script |
| 6 | Renovación | Renueva y recarga servicio | 🟡 script |
| 7 | Detección de vencimiento | Alerta en umbral configurado | 🔴 no existe |
| 8 | Correo | Entrega verificada | 🔴 deshabilitado |
| 9 | Telegram | Entrega verificada | 🔴 deshabilitado |
| 10 | Distribución Linux | Certificado instalado y servicio sano | 🟡 manual |
| 11 | Distribución Windows | Certificado en store y binding IIS | 🟡 manual |
| 12 | Recarga Nginx/Apache | `nginx -t` + reload + health | 🟡 parcial |
| 13 | IIS | Binding actualizado y sitio sano | 🟡 parcial |
| 14 | Validación | Clave-certificado, SAN, cadena, fechas | 🔴 no implementado |
| 15 | Restauración | CA operativa desde backup | 🔴 incompleto |
| 16 | Auditoría | Registro de emisión/renovación/distribución | 🔴 no existe |
| 17 | Puertos mínimos | Solo puertos necesarios expuestos | ⚪ no verificado |

**Regla:** una prueba no se marca exitosa sin evidencia verificable (comando, salida, fecha, responsable).

---

## 14.11 Decisiones pendientes e información requerida

1. ¿Existe IP pública y NAT hacia `172.16.100.120`? ¿Qué puertos?
2. ¿El panel será solo interno o público? ¿Con qué FQDN definitivo?
3. ¿Hay Active Directory? Versión, dominio, DC y posibilidad de LDAP/OIDC/GPO.
4. ¿Quién administra `ns1.elalto.gob.bo` (`200.105.141.130`) y puede habilitar RFC2136/TSIG o delegar `_acme-challenge` a acme-dns?
5. ¿Se autoriza delegar `_acme-challenge.gamea.gob.bo` a acme-dns?
6. ¿Credenciales SMTP de `mail.gamea.gob.bo` (puerto, usuario, TLS, remitente)?
7. ¿Bot de Telegram y chat ID institucional?
8. ¿Inventario de servidores Windows/Linux y versiones de PowerShell?
9. ¿Ventana de mantenimiento y responsables de aprobación?
10. ¿Se autoriza hacer privado el repositorio? ¿GitHub plan/Deploy Key?
11. ¿Dónde está la `root_ca_key` offline y cómo se verifica su integridad?
12. ¿Existe entorno de staging o se crea uno en Coolify?
13. ¿Política de retención de logs/auditoría y de respaldos?
14. ¿Se requiere HSM o basta custodia offline cifrada?

---

## 14.12 Anexos

### A. Comandos de auditoría de solo lectura

Ver `scripts/auditoria-readonly.sh`. No imprime secretos ni contenido de `ca.json`.

### B. Plantilla de evidencia

```text
Fecha:
Responsable:
Entorno: producción | staging
Objetivo:
Comando ejecutado:
Salida (redactada):
Resultado esperado:
Resultado obtenido:
¿Cumple? Sí/No
Riesgos/observaciones:
Rollback (si aplica):
```

### C. Glosario

- **CA:** Autoridad Certificadora.
- **ACME:** protocolo de emisión automática (Let's Encrypt/step-ca).
- **DNS-01 / HTTP-01:** tipos de desafío ACME.
- **JWK:** provisioner de step-ca basado en clave.
- **OTT:** token de un solo uso.
- **RBAC:** control de acceso basado en roles.
- **MFA:** autenticación multifactor.
- **RPO/RTO:** pérdida máxima de datos / tiempo máximo de recuperación.

### D. Evidencia de la ventana de remediación (2026-12-09/10)

Cambios aplicados sobre la CA en producción, con respaldo cifrado previo (`/var/backups/gamea-pki/gamea-stepca-20261209-040227.tar.gz.gpg` + `.sha256`):

1. **`authority.claims`**: `minTLSCertDuration: 5m`, `maxTLSCertDuration: 720h`, `defaultTLSCertDuration: 720h`; política `x509.allow.dns` institucional. Aplicado en `ca.json` y verificado en el contenedor.
2. **Provisioner `Admin JWK`**: tenía `defaultTLSCertDuration: 5m0s`, que **pisa** el global (ver P0-6). Actualizado por CLI a `min 5m / default 720h / max 720h`. Verificado con emisión de prueba `test-default.elalto.gob.bo`: `2026-12-10 02:37:20 → 2027-01-09 02:38:20 UTC` (720 h).
3. **`root_ca_key`**: verificada con passphrase, copiada cifrada a `/root/gamea-root-ca-offline/root-ca-offline.tar.gz.gpg` (+ `SHA256SUMS`), retirada del contenedor y CA reiniciada. Confirmada ausente tras el reinicio. La passphrase debe custodiarse por separado.
4. **TLS propio de la CA**: se confirmó que la vigencia de 24 h es fija en `step-ca` 0.30.2 y se renueva automáticamente a 2/3 de la vida. Se retiraron de `ca.json` las claves inertes `tls.duration/type/certFile/keyFile` y se dejó `dnsNames: ["ssl.ca.elalto.gob.bo"]`. Verificado tras reinicio: `2026-12-10 02:36:06 → 2026-12-11 02:37:06 UTC`, SAN solo `DNS:ssl.ca.elalto.gob.bo` (sin IP).
5. **Respaldo**: incluye PostgreSQL y `/home/step`. Copia fuera del servidor en `D:\respaldo`; hashes SHA-256 verificados contra `SHA256SUMS` y `.sha256` (`root-ca-offline.tar.gz.gpg` y, en su momento, `gamea-stepca-20261209-040227.tar.gz.gpg`, ya destruido). La passphrase de la raíz se custodia por separado. Respaldos post-retiro: `gamea-stepca-20261210-042113.tar.gz.gpg` y, tras la separación de provisioners, `gamea-stepca-20261210-043420.tar.gz.gpg` (sin `root_ca_key`). Este último se copió a `D:\respaldo` y se verificó con SHA-256 `ABAD3EB743E9D050E349C7E8669CE9A6111FA61193E0FDF6785478B2DEA489F0`. Custodia cerrada el 2026-12-10: la copia de la raíz se verificó (`certificado raiz coincide`) y se trasladó a medio offline sellado; se retiró `/root/gamea-root-ca-offline` del servidor y se destruyó el respaldo viejo `20261209-040227` (contenía `root_ca_key`) tanto en el servidor como en `D:\respaldo`.
6. **Provisioners separados**: `clientes` (JWK, `default 720h`, SSH CA deshabilitado, passphrase propia en `/home/step/secrets/clientes-password`) y `Admin JWK` (`default 5m`). Pruebas: `clientes` `2026-12-10T04:27:42Z → 2027-01-09T04:28:42Z`; `Admin JWK` `2026-12-10T04:30:01Z → 04:36:01Z` (5 min + 1 min de backdate). Las claves privadas de prueba se eliminaron.
7. **Merge y despliegue**: merge a `main` el 2026-12-10: `a04766e` (fast-forward desde `916ccf3`), tag de rollback `pre-merge-20261210`; evidencia en `1042d60`. Despliegue `dg19dykwh0mkhvqbvycdpg8y` finalizado con ese commit. Validación post-redeploy: contenedor `gamea-step-ca-…-20261210T045931` `Up (healthy)`, `step ca health` = `ok`, `clientes` 720h y `Admin JWK` 5m con `enableSSHCA: false`, `ca.json` `dnsNames` y SAN del TLS solo `ssl.ca.elalto.gob.bo`, sin `root_ca_key`.

### 14.13. Endurecimiento del portal (2026-12-10)

- Se eliminó el proxy `location /1.0/` del portal; ahora responde `404`. El API de la CA se usa solo por `https://ssl.ca.elalto.gob.bo:9000`.
- Se agregaron cabeceras `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY` y `Referrer-Policy: no-referrer`.
- Se retiraron de la página la IP del servidor y el DNS interno; el portal queda como informativo.
- La descarga de la raíz exige verificar la huella SHA-256 antes de instalar; se eliminó la instrucción de instalar directamente por HTTP.
- **Pendiente P0:** HTTPS del portal, autenticación/MFA y restricción por red. El portal no debe recibir funciones administrativas.
- **Evidencia del riesgo (2026-12-10):** antes del cambio, `http://ssl.ca.elalto.gob.bo/1.0/provisioners` devolvía la lista de provisioners con `encryptedKey` y `/1.0/roots` la raíz, sin autenticación y por HTTP. Tras desplegar `68765fa`, `/1.0/` y sus subrutas responden `404`; `/health` y `/roots.pem` siguen en `200`.
- **Rotación recomendada:** evaluar la rotación de la passphrase de `clientes` y de la clave de `Admin JWK` por la exposición temporal. No es urgente si las passphrases son fuertes, pero la decisión debe registrarse.

Notas operativas:

- El nombre del contenedor cambia en cada redeploy de Coolify (`gamea-step-ca-<app>-<timestamp>`); los comandos deben autodetectarlo con `docker ps --filter 'name=gamea-step-ca'`.
- Coolify despliega la app desde `main` (`916ccf3`); los cambios de auditoría viven en la rama `auditoria` y no se despliegan solos.
- `DOCKER_STEPCA_INIT_DNS_NAMES`: corregido a solo `ssl.ca.elalto.gob.bo` (`docker-compose.yml` y `.env.example`, ya en `main`). En Coolify la variable existe con valor vacío, por lo que aplica el default del compose; rige si se recrea el **volumen**.
- Provisioners separados el 2026-12-10: `clientes` (720 h) y `Admin JWK` (5 min); detalle y pruebas en 14.12.D. El procedimiento queda documentado en `docs/05-provisioners.md`.
- El respaldo `gamea-stepca-20261209-040227` es **anterior** al retiro de `root_ca_key` y puede contenerla. Hasta verificar una restauración, tratarlo como material de custodia; generar un respaldo post-retiro y reemplazarlo. `scripts/backup.sh` ahora aborta si detecta la raíz en `/home/step`.

---

## 14.13 Conclusión

El sistema actual es una **base sólida de PKI interna** bien desplegada en Coolify, pero **no cumple todavía** con la plataforma integral que describe el prompt. La prioridad no es agregar componentes nuevos, sino **cerrar los riesgos P0** (respaldo con PostgreSQL, exposición HTTP sin auth, HTTPS, firewall y alertas) y luego construir por olas: panel con identidad, Cert Warden para públicos, inventario/auditoría y distribución automatizada.

Ninguna de las acciones propuestas requiere detener la CA ni renombrar servicios existentes. Las que tocan producción deben ejecutarse en ventana, con respaldo verificado, aprobación expresa y rollback documentado.
