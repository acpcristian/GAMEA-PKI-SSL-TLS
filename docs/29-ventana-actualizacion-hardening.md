# 29. Ventana clase C: actualización de paquetes/Docker y endurecimiento SSH, fail2ban y auditd

> **Estado: ejecutada y validada el 2026-12-24 (04:46–05:04 UTC).** Clase **C**,
> autorizada expresamente por el operador («autorizo ventana lase c») tras el
> preflight de solo lectura del 2026-12-24T04:42:38Z. Evidencia de la ventana:
> `/var/backups/gamea-pki/ventana-clase-c-20261224T0451Z/` (modo `0700`).

## 1. Alcance

| Componente | Cambio ejecutado |
|---|---|
| Paquetes Ubuntu | `apt-get update` + `apt-get upgrade` (154 paquetes actualizables al inicio) |
| Docker | `docker-ce`/`docker-ce-cli` `29.10.1 → 29.10.2`; `containerd.io` `2.4.2 → 2.4.3` |
| SSH | Drop-in no disruptivo: `X11Forwarding no`, `MaxAuthTries 4`, `LoginGraceTime 30`, `ClientAliveInterval 300`, `ClientAliveCountMax 2`, `PermitRootLogin without-password`, `KbdInteractiveAuthentication no`, `PermitEmptyPasswords no` |
| `fail2ban` | Instalado `1.0.2-3ubuntu0.1`, habilitado/activo, jail `sshd` con backend `systemd` y acción `nftables` |
| `auditd` | Instalado `1:3.1.2-2.1ubuntu0.1`, habilitado/activo, 11 reglas de vigilancia |
| Servicios de host | Reiniciados los recomendados por `needrestart`: `cron`, `rsyslog`, `polkit`, `udisks2`, `upower`; `fwupd` actualizado y reactivado; `ssh` reiniciado |
| No modificado | `ca.json`, política, CRL, certificados, volúmenes de CA/PostgreSQL/Authelia, DNS, firewall `GAMEA-PKI` |

### Impacto y orden

1. Evidencia previa y respaldo cifrado fresco (`verificar-respaldo.sh --restore-test` OK).
2. `apt-get upgrade` no interactivo con `--force-confdef --force-confold`.
3. Corrección de incidencias posteriores al reinicio de Docker y de `fwupd`.
4. Endurecimiento SSH sin deshabilitar autenticación por contraseña.
5. Instalación y configuración de `fail2ban` y `auditd`.
6. Validación funcional y de seguridad.

No se reinició el servidor ni se activó un kernel nuevo.

## 2. Preflight (2026-12-24T04:42:38Z)

- Servidor `srv-sslpanel` (`172.16.100.120`), kernel en ejecución `6.8.0-155-generic`.
- `154` paquetes actualizables; entre ellos Docker `29.10.2`, containerd `2.4.3`, systemd `255.4-1ubuntu8.19`, `apparmor`, `libc6` y metapaquetes de kernel `6.8.0-163`.
- `openssh-server 1:9.6p1-3ubuntu13.20` instalado; sin actualización pendiente.
- SSH efectivo: `passwordauthentication yes`, `permitrootlogin without-password`, `pubkeyauthentication yes`, `kbdinteractiveauthentication no`, `x11forwarding yes`, `maxauthtries 6`, `logingracetime 120`.
- `fail2ban` y `auditd` no instalados.
- `/etc/ssh/sshd_config.d/50-cloud-init.conf` fija `PasswordAuthentication yes` (desde el 2026-12-29 lo precede `10-gamea-password-auth.conf` con `PasswordAuthentication no`; ver §10).
- `/root/.ssh/authorized_keys`: solo la clave `coolify`; `/home/cponce/.ssh/authorized_keys` vacío; sin clave persistente de operador verificada para deshabilitar contraseña.
- 11 contenedores activos, todos con política `always` o `unless-stopped`; `gamea-*` sanos.
- Disco `/`: 28 % usado (41 GB libres).

## 3. Respaldo y evidencia previa

Directorio `/var/backups/gamea-pki/ventana-clase-c-20261224T0451Z/`:

- `configs-pre.tar.gz`: `/etc/ssh/sshd_config`, `/etc/ssh/sshd_config.d`, `/etc/docker`, `/etc/apt/sources.list*`, `/etc/sudoers*`, `/etc/hosts`, `/etc/netplan`, `/etc/fstab`.
- Snapshots de solo lectura: `sshd-T.pre.txt`, `dpkg-l.pre.txt`, `package-versions.pre.txt`, `apt-manual.pre.txt`, `upgradable.pre.txt`, `docker-ps.pre.txt`, `docker-version.pre.txt`, `iptables.pre.rules`, `nft.pre.rules`, `running-services.pre.txt`, `enabled-units.pre.txt`.
- Respaldo cifrado fresco: `/var/backups/gamea-pki/gamea-stepca-20261224-044618.tar.gz.gpg` (2026-12-24T04:46:18Z); `sha256sum -c` **OK**; `verificar-respaldo.sh --restore-test`: contenido esperado y sin `root_ca_key`, `provisioners=2`, `authority_policies=1`, `crl.enabled=true`, `authority.enableAdmin=true`; advertencia esperada de Authelia sin `db.sqlite3-wal`.
- Copia externa en `D:\respaldo` con SHA-256 `e7ff35f4eb5d741cdb83418b69844e44b7b5f503650d364b0ff8fc591babe1bd` coincidente con el remoto → **COPIA EXTERNA OK**.
- Simulacro DR aislado previo con el respaldo `20261224-034132` (04:40:40–04:40:59Z): `RTO=18s`, `RPO=3546s`, sin restos y producción sana (`docs/11`).

## 4. Cambios ejecutados

### 4.1 Paquetes y Docker

- `apt-get update` → `RC=0`.
- `DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold upgrade` → `RC=0` (04:46:56–04:56:45Z). Log: `apt-upgrade.log`.
- Resultado:
  - `docker-ce=5:29.10.2-1~ubuntu.24.04~noble`
  - `docker-ce-cli=5:29.10.2-1~ubuntu.24.04~noble`
  - `containerd.io=2.4.3-1~ubuntu.24.04~noble`
  - `docker-compose-plugin=5.8.1-1~ubuntu.24.04~noble`
  - `systemd=255.4-1ubuntu8.19`
  - `openssh-server=1:9.6p1-3ubuntu13.20`
- Docker se reinició a las `04:52:42Z`; cliente y servidor reportan `29.10.2`.
- **`fwupd`:** el daemon `1.9.16-1` quedó fallando tras el reinicio porque `libfwupd` ya estaba en `1.9.34` (`libfwupd version 1.9.34 does not match daemon 1.9.16`). Se instaló `fwupd=2.0.20-1ubuntu2~24.04.2` (agregó `libfwupd3` y `libdrm-amdgpu1`, sin eliminar paquetes), se ejecutó `systemctl reset-failed fwupd.service && systemctl start fwupd.service`; activo (`fwupd 2.0.20 ready for requests`). Log: `apt-fix-fwupd.log`.
- **Pendiente de kernel/reboot:** permanecen sin actualizar `linux-firmware`, `linux-generic`, `linux-headers-generic` y `linux-image-generic` (`6.8.0-155 → 6.8.0-163`). Requieren paquetes nuevos y una ventana de kernel separada; no se instalaron ni se reinició. `/var/run/reboot-required` existe por `libc6` y `apparmor`.
- `dpkg --audit` sin salida; `apt-get check` OK.

### 4.2 Contenedores después del reinicio de Docker

- Docker reinició y los contenedores con política de reinicio volvieron, **salvo `coolify-proxy-error-pages`** (exited 137).
- Causa: el contenedor reserva IP estática `10.0.1.2` en la red `coolify`, pero al reiniciar Docker `gamea-pki-admin` (IP dinámica) obtuvo `10.0.1.2` antes que `coolify-proxy-error-pages`; el arranque de este falló con `Address already in use`.
- Recuperación sin recrear contenedores ni tocar volúmenes:
  1. `docker network disconnect coolify gamea-pki-admin`.
  2. `docker start coolify-proxy-error-pages` → obtuvo `10.0.1.2`.
  3. `docker network connect --alias gamea-pki-admin --alias pki-admin coolify gamea-pki-admin` → `gamea-pki-admin` obtuvo `10.0.1.5`.
- Verificado: 11/11 contenedores en ejecución; `gamea-pki-admin` sano, alias conservados, `/admin` detrás de Traefik responde `302` hacia Authelia, portal `200`, `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`.
- **Riesgo residual (cerrado 2026-12-28T18:42:05Z):** la colisión se repitió con `coolify-db` el 2026-12-28 y se corrigió de forma permanente en la ventana Clase C del §9: reservas `IPAMConfig` estáticas para los 8 contenedores de la red `coolify` (`gamea-pki-admin` en `10.0.1.5` y `gamea-authelia` en `10.0.1.7`), con `ipam` validado 8/8 y post-check `FAIL=0 WARN=0`. `preflight-ventana-kernel.sh` y `post-ventana-kernel.sh` comprueban las reservas tras cada reinicio.

### 4.3 SSH

- Drop-in creado: `/etc/ssh/sshd_config.d/60-gamea-hardening.conf`.
- `sshd -t` OK; `systemctl reload ssh.service` y luego `systemctl restart ssh.service` (`05:03:34Z`) correctos; conexiones SSH nuevas funcionales.
- Valores efectivos: `x11forwarding no`, `maxauthtries 4`, `logingracetime 30`, `clientaliveinterval 300`, `clientalivecountmax 2`, `permitrootlogin without-password`, `kbdinteractiveauthentication no`, `permitemptypasswords no`, `pubkeyauthentication yes`.
- **`passwordauthentication yes` se conserva deliberadamente.** No existe una clave persistente del operador validada: `root` solo tiene la clave de Coolify (no disponible en la estación de trabajo), `cponce` tiene `authorized_keys` vacío y la clave local `coolify_host_ed25519` no fue aceptada. Deshabilitar contraseñas habría bloqueado el acceso administrativo. Queda pendiente instalar/validar la clave pública del operador y recién entonces deshabilitar `PasswordAuthentication`. **Resuelto 2026-12-29T12:49:54Z (§10):** clave pública del operador instalada y validada en `cponce`; drop-in `10-gamea-password-auth.conf` con `PasswordAuthentication no`; `sshd -T` efectivo `passwordauthentication no`; login por contraseña rechazado (`Permission denied (publickey)`); `root` conserva solo la clave de Coolify.

### 4.4 `fail2ban`

- Paquete `1.0.2-3ubuntu0.1`; servicio `enabled`/`active`.
- La configuración de paquete ya trae `[sshd] enabled = true`, `backend = systemd` y `banaction = nftables` (`/etc/fail2ban/jail.d/defaults-debian.conf`).
- Drop-in propio `/etc/fail2ban/jail.d/99-gamea-pki.local`:
  - `ignoreip = 127.0.0.1/8 ::1 172.16.230.5/32`
  - `bantime = 1h`, `findtime = 10m`, `maxretry = 5`
  - `[sshd] enabled = true`
- `fail2ban-client -t`: configuración correcta; jail `sshd` activa con journal `_SYSTEMD_UNIT=sshd.service`.
- Prueba de ban/unban con IP de documentación `203.0.113.10`: `Currently banned: 1`, aparición en tabla `inet f2b-table`; tras `unbanip`: `Currently banned: 0` y sin IP residual en `nft list ruleset` (`nft.post.txt`). `Total banned: 1` refleja solo la prueba.

### 4.5 `auditd`

- Paquete `1:3.1.2-2.1ubuntu0.1`; servicio `enabled`/`active`.
- Reglas propias `/etc/audit/rules.d/99-gamea-pki.rules`:
  - Vigilancia `-p wa` de `/etc/passwd`, `/etc/group`, `/etc/shadow`, `/etc/gshadow` (`identity`)
  - `/etc/sudoers`, `/etc/sudoers.d` (`scope`)
  - `/etc/ssh/sshd_config`, `/etc/ssh/sshd_config.d` (`sshd`)
  - `/etc/fail2ban` (`fail2ban`), `/etc/audit` (`auditconfig`)
  - Ejecución de `/usr/sbin/auditctl` (`auditctl`, `-p x`)
- `augenrules --load` `RC=0`; `auditctl -s`: `enabled 1`, `failure 1`, `lost 0`, `backlog 0`; `auditctl -l`: 11 reglas cargadas.
- `/var/log/audit/audit.log` operativo; se observaron eventos con claves `auditconfig`, `auditctl`, `fail2ban`, `identity`, `scope` y `sshd`.

### 4.6 Servicios de host

- `cron`, `rsyslog`, `polkit`, `udisks2`, `upower` reiniciados `RC=0` y activos.
- `ssh` reiniciado a las `05:03:34Z`, activo.
- `needrestart` aún recomienda reiniciar `dbus.service`, `getty@tty1.service`, `systemd-logind.service` y `unattended-upgrades.service`; se difirieron para evitar cortar sesiones/consola y se resolverán con el reinicio pendiente.
- `systemctl --failed`: vacío.

## 5. Validación final (2026-12-24T05:03–05:04Z)

- Docker: cliente/servidor `29.10.2`; servicio `active`.
- Contenedores: **11/11 running**, **0 unhealthy**; todos los `gamea-*` sanos y `coolify*` activos; `coolify-proxy-error-pages` en ejecución.
- CA: `/health` `{"status":"ok"}`, `/1.0/version` `{"version":"0.31.0"}`.
- PostgreSQL: `accepting connections`; `provisioners=2`; `authority_policies=1`.
- Portal: `/` `200`, `/roots.pem` `200`; `/admin` → `302` (Authelia).
- `validar-app-admin.sh`: `OK=30 WARN=0 FAIL=0`; A17 completo.
- SSH: `sshd -t` OK; valores endurecidos activos; `PasswordAuthentication yes` aún activo; conexiones nuevas exitosas. (Superado el 2026-12-29: `passwordauthentication no` efectivo, ver §10.)
- `fail2ban`: activo, 1 jail (`sshd`), 0 IPs actualmente bloqueadas.
- `auditd`: activo, 11 reglas, `enabled 1`, `lost 0`, eventos registrados.
- Monitor `--dry-run`: `FAIL=0 WARN=1` (solo aviso de 30 días del certificado `:443`, que vence `2027-01-11`; renovación automática diaria sin errores).
- Disco `/`: 28 % usado.
- Firewall `GAMEA-PKI`: reglas previas intactas; `fail2ban` agregó su tabla propia `inet f2b-table`.
- Respaldo `gamea-stepca-20261224-044618.tar.gz.gpg`: `sha256sum -c` OK; copia externa verificada.

## 6. Reversión

No fue necesario revertir la ventana completa; se documenta el procedimiento si aparece un fallo:

- **SSH:** retirar `/etc/ssh/sshd_config.d/60-gamea-hardening.conf` (respaldo en `/var/backups/gamea-pki/ventana-clase-c-20261224T0451Z/sshd-60-gamea-hardening.conf` y `configs-pre.tar.gz`), ejecutar `sshd -t` y `systemctl reload ssh.service`; si hiciera falta, restaurar `/etc/ssh/sshd_config` y `/etc/ssh/sshd_config.d` desde `configs-pre.tar.gz`.
- **`fail2ban`:** `systemctl disable --now fail2ban` y retirar `/etc/fail2ban/jail.d/99-gamea-pki.local`; si se requiere, `apt-get purge -y fail2ban`.
- **`auditd`:** retirar `/etc/audit/rules.d/99-gamea-pki.rules`, ejecutar `augenrules --load`; `systemctl disable --now auditd` (o `apt-get purge -y auditd` si se decide retirar).
- **Servicios:** los servicios reiniciados no cambiaron configuración; `systemctl restart` o el reinicio pendiente los deja en estado normal.
- **Docker/paquetes:** consultar las versiones exactas previas en `/var/backups/gamea-pki/ventana-clase-c-20261224T0451Z/package-versions.pre.txt` y fijarlas con `apt-get install -y docker-ce=<versión> docker-ce-cli=<versión> containerd.io=<versión> docker-compose-plugin=<versión>` (por ejemplo `docker-ce`/`docker-ce-cli=5:29.10.1-1~ubuntu.24.04~noble`, disponible en el repositorio) y luego `systemctl restart docker`.
- **Datos CA/PostgreSQL:** si un fallo de datos lo exigiera, restaurar desde `gamea-stepca-20261224-044618.tar.gz.gpg` con los runbooks de `docs/11`/`docs/19` y validar con `verificar-respaldo.sh --restore-test` y `auth/scripts/prueba-restauracion.sh`.
- **Evidencia:** conservar `/var/backups/gamea-pki/ventana-clase-c-20261224T0451Z/`; no borrar respaldos ni logs.

## 7. Pendientes y riesgos residuales

1. **Deshabilitar `PasswordAuthentication` (hecho 2026-12-29, §10):** clave pública del operador (`gamea-pki-admin@ssl.ca`, `SHA256:0+V1NcQThWcDtEmoAK9trrF/v21F4zathBkhBbyUgBY`) instalada y validada en `cponce`; drop-in `/etc/ssh/sshd_config.d/10-gamea-password-auth.conf` con `PasswordAuthentication no` (se lee antes de `50-cloud-init.conf`), `sshd -t` OK y `systemctl reload ssh.service`; `sshd -T` efectivo `passwordauthentication no`, `pubkeyauthentication yes`, `permitrootlogin without-password`, `kbdinteractiveauthentication no`; login por contraseña rechazado desde la estación (`Permission denied (publickey)`); `root` conserva solo la clave de Coolify.
2. **Ventana de kernel ejecutada 2026-12-28:** ventana `20261228T161545Z` con `--apply --upgrade --reboot`; post-check `2026-12-28T16:26:42Z` con **`FAIL=0 WARN=2`** y `uname -r` = `6.8.0-163-generic`; sin `/var/run/reboot-required`; CA, PostgreSQL, portal, Authelia, panel y `coolify-proxy-error-pages` en ejecución; endpoints OK; certificado vigente hasta `2027-01-26T04:26:46Z`; NTP OK. Versiones confirmadas: `linux-image-generic`, `linux-generic` y `linux-headers-generic` `6.8.0-163.163`; `linux-firmware 20240318.git3b128b60.0ubuntu3.1`. Respaldo `gamea-stepca-20261228-161547.tar.gz.gpg`; evidencia `/var/backups/gamea-pki/ventana-kernel-20261228T161545Z/post-check.log`. **Diagnóstico de los WARN:** (a) el `diff` de contenedores confirma que falta `coolify-db` (`postgres:15-alpine`), que quedó `exited (128)` con `failed to set up container networking: Address already in use`; (b) `coolify` está `unhealthy` y Coolify local responde `000`, coherente con la ausencia de `coolify-db`. Causa confirmada con `docker network inspect coolify`: `gamea-pki-admin` ocupaba `10.0.1.3/24` (aliases `gamea-pki-admin`, `pki-admin`) en la red `coolify`, la misma IP estática que necesita `coolify-db` (alias `postgres`). **Recuperado el 2026-12-28:** respaldo de red/contenedores en `/var/backups/gamea-pki/red-coolify-<STAMP>/`; se desconectó `gamea-pki-admin` de `coolify`, se arrancó `coolify-db` (`healthy`, `10.0.1.3`) y se reconectó `gamea-pki-admin` con sus alias (`10.0.1.5`); `coolify` quedó `healthy` y local `302`; post-check final `2026-12-28T18:14:24Z` con **`FAIL=0 WARN=0`**; `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`; 11 contenedores operativos. **Corrección permanente ejecutada 2026-12-28T18:42:05Z (§9):** 8/8 contenedores con `IPAMConfig` estático y post-check `FAIL=0 WARN=0`. Antecedentes: preparación 2026-12-28T14:35:38Z `FAIL=0 WARN=3`; `apt-get update` confirmó los candidatos aplicados.
3. **Colisión de IP en la red `coolify`:** verificar el estado de `coolify-db`, `coolify-proxy-error-pages`, `gamea-pki-admin` y `gamea-authelia` tras cada reinicio de Docker. **2026-12-24:** `coolify-proxy-error-pages` (`10.0.1.2`) falló con `Address already in use` y se recuperó reconectando `gamea-pki-admin`; **2026-12-28:** se repite con `coolify-db` (`10.0.1.3`, `exited 128`) tras la ventana de kernel; `gamea-pki-admin` ocupaba `10.0.1.3/24`. **Recuperado 2026-12-28:** desconexión temporal de `gamea-pki-admin`, arranque de `coolify-db` en `10.0.1.3` y reconexión de `gamea-pki-admin` en `10.0.1.5` con alias; post-check final `FAIL=0 WARN=0`. **Corrección permanente 2026-12-28T18:42:05Z (§9):** `gamea-pki-admin` reconectado con `--ip 10.0.1.5` y alias, 8/8 reservas `IPAMConfig` estáticas validadas y post-check `FAIL=0 WARN=0`; `gamea-authelia` ya tenía `ipam=10.0.1.7`. `post-ventana-kernel.sh` comprueba `gamea-pki-admin` (`healthy`), `coolify-proxy-error-pages`, `coolify` local y el conjunto de contenedores al cierre.
4. **Restos temporales (cerrado 2026-12-29, §10):** `/tmp/gamea-export-20261224T041435Z/` ya no existía antes de la ventana (comprobado `ausente` a las 12:48Z y en el precheck de las 12:49Z); no se ejecutó borrado adicional. Los respaldos `gamea-stepca-20261224-034132.tar.gz.gpg` y `gamea-stepca-20261224-044618.tar.gz.gpg` permanecen intactos en `/var/backups/gamea-pki/`.
5. **Cuenta temporal `certificado` (cerrada 2026-12-29, §10):** retirada con `userdel -f -r certificado` (`rc=0`); sin referencias en `passwd`/`group`/`shadow`/`gshadow`, sin home, sin procesos, sin crontab, sin archivo en `/etc/sudoers.d` y sin lingering. El acceso administrativo restante es `cponce` (clave pública del operador autorizada) y `root` (solo clave de Coolify).
6. **Residuos de red/CA:** siguen vigentes los bloqueos externos de SMTP/SIREGAR/DNS-01 (`docs/27`) y el residuo de vulnerabilidades de `step-ca 0.31.0` hasta una versión estable superior. **Verificación upstream 2026-12-28:** GitHub `smallstep/certificates` última release `v0.31.0`; Docker Hub solo `0.31.1-rc1*`, sin `0.31.1` estable.

## 8. Evidencia y trazabilidad

- Directorio remoto: `/var/backups/gamea-pki/ventana-clase-c-20261224T0451Z/` (logs `apt-update.log`, `apt-upgrade.log`, `apt-install-fail2ban-auditd.log`, `apt-fix-fwupd.log`, `backup.log`, `backup-restore-test.log`, `validar-app-admin.post.log`, `validacion-final.txt`, `sshd-T.post.txt`, `fail2ban-*.local`, `audit-*.rules`, `nft.post.txt`, entre otros).
- Respaldo: `gamea-stepca-20261224-044618.tar.gz.gpg` + `.sha256`; copia en `D:\respaldo`.
- Respaldo previo de referencia: `gamea-stepca-20261224-034132.tar.gz.gpg`, aún en `/var/backups/gamea-pki/` y copia externa.
- No se modificó `ca.json`, la política de emisión, la CRL, los provisioners, los certificados emitidos ni los datos de Authelia.

## 9. Reservas IP permanentes en la red `coolify` (preparación y ejecución 2026-12-28)

Motivo: la colisión se repitió dos veces (`coolify-proxy-error-pages`
`10.0.1.2` el 2026-12-24 y `coolify-db` `10.0.1.3` el 2026-12-28) porque
`gamea-pki-admin` quedó con IP dinámica en la red `coolify` tras la recuperación
del 2026-12-24. La IP esperada de `gamea-pki-admin` es `10.0.1.5` y la de
`gamea-authelia` es `10.0.1.7`; el resto de contenedores de Coolify ocupa
`10.0.1.2`–`10.0.1.9`.

Cambios preparados y aplicados en el repositorio (commit `4a6a0ae`, desplegado
en el servidor durante la ventana):

- `auth/app-admin/docker-compose.yml`: red `coolify` con
  `ipv4_address: 10.0.1.5`; `gamea-pki-app` sigue externa y dinámica.
- `auth/docker-compose.authelia.traefik.yml`: red `coolify` con
  `ipv4_address: 10.0.1.7`; se conserva `gamea-auth`.
- `scripts/preflight-ventana-kernel.sh`: añade chequeo de `coolify-db`
  (`running`/`healthy`) y de las reservas `10.0.1.2`–`10.0.1.9` en la red
  `coolify`; avisa si un contenedor tiene la IP esperada pero sin
  `IPAMConfig` estático.
- `scripts/post-ventana-kernel.sh`: exige `coolify-db` en ejecución y
  `healthy`, valida el estado de `coolify` y comprueba que
  `gamea-pki-admin` (`10.0.1.5`) y, si corresponde, `gamea-authelia`
  (`10.0.1.7`) tengan reserva estática.

Validación local ejecutada:

- `docker compose -f auth/app-admin/docker-compose.yml config -q` → RC=0;
  `config --format json` muestra `coolify.ipv4_address=10.0.1.5`.
- `docker compose -f auth/docker-compose.authelia.yml -f auth/docker-compose.authelia.traefik.yml config -q`
  → RC=0; muestra `coolify.ipv4_address=10.0.1.7`.
- `bash -n` en `scripts/preflight-ventana-kernel.sh`,
  `scripts/post-ventana-kernel.sh` y `scripts/ventana-kernel.sh` → RC=0.

### Ejecución de la ventana Clase C (2026-12-28T18:42:05Z)

- **Diagnóstico previo (solo lectura):** 7 de 8 contenedores tenían
  `IPAMConfig` estático igual a su IP esperada; `gamea-pki-admin` mostraba
  `ip=10.0.1.5 ipam=invalid IP` (reserva no válida, IP dinámica).
  `gamea-authelia` ya tenía `ip=10.0.1.7 ipam=10.0.1.7`, por lo que no se
  reconectó en vivo; sus alias vacíos se mantuvieron.
- **Repositorio en servidor:** `git -C /root/gamea-pki status` limpio;
  `git pull --ff-only` actualizó `9f6a9a5..4a6a0ae`
  (`HEAD=4a6a0ae feat(red): fijar reservas IP de panel y Authelia y reforzar chequeos`).
- **Respaldo:** `/var/backups/gamea-pki/red-coolify-20261228T184205Z/`
  (`network-coolify.json`, `containers.json`, `sha256sums.txt`; directorio
  root-only `0700`).
- **Cambio aplicado:** `docker network disconnect coolify gamea-pki-admin` →
  `docker network connect --ip 10.0.1.5 --alias gamea-pki-admin --alias pki-admin coolify gamea-pki-admin`.
  No se reinició Docker ni se recrearon contenedores.
- **Incidencia sin impacto:** la línea de fallback se ejecutó por error después
  de que la reconexión estática ya había tenido éxito; devolvió
  `endpoint with name gamea-pki-admin already exists in network coolify` y no
  alteró la reserva ni el estado final.
- **Inspección final (8/8):**
  - `coolify-proxy-error-pages` `10.0.1.2` (`ipam=10.0.1.2`)
  - `coolify-db` `10.0.1.3` (`ipam=10.0.1.3`, alias `postgres`)
  - `coolify-redis` `10.0.1.4` (`ipam=10.0.1.4`, alias `redis`)
  - `gamea-pki-admin` `10.0.1.5` (`ipam=10.0.1.5`, alias `gamea-pki-admin`, `pki-admin`)
  - `coolify-sentinel` `10.0.1.6` (`ipam=10.0.1.6`)
  - `gamea-authelia` `10.0.1.7` (`ipam=10.0.1.7`)
  - `coolify-proxy` `10.0.1.8` (`ipam=10.0.1.8`, alias `traefik`)
  - `coolify` `10.0.1.9` (`ipam=10.0.1.9`, alias `coolify-realtime`)
- **Salud y servicios:** 11 contenedores en ejecución; `coolify-db`
  `running/healthy`, `gamea-pki-admin` `running/healthy`, `coolify`
  `running/healthy`; `coolify-proxy-error-pages` y demás servicios `Up`.
- **Panel y portal:** `validar-app-admin.sh` **`OK=30 WARN=0 FAIL=0`**;
  A17 completo (`Remote-User/Groups/Name/Email` en auditoría); `/admin/` `302`,
  `/auth/` `200`, portal `/` `200`, CA `/health` OK (`0.31.0`).
- **Post-check final (2026-12-28T18:42:44Z):** **`FAIL=0 WARN=0`**; kernel
  `6.8.0-163-generic`; sin reinicio pendiente; NTP sincronizado; certificado
  servido por Traefik `notAfter=Jan 26 04:26:46 2027 GMT`; Coolify local
  `302`; `gamea-pki-admin` y `gamea-authelia` con reserva estática validada.
  Evidencia:
  `/var/backups/gamea-pki/red-coolify-20261228T184205Z/post-check/post-check.log`.
- **Cierre:** riesgo de colisión de IP eliminado; no se modificaron CA, CRL,
  PostgreSQL, certificados emitidos, secretos ni la configuración viva de
  Authelia.

## 10. Cierre de acceso temporal y deshabilitación de contraseña SSH (2026-12-29)

Motivo: cerrar el acceso temporal `certificado` (clase D) y pasar
`PasswordAuthentication` a `no` tras validar una clave pública persistente del
operador (clase C), con autorización expresa del operador para ejecutar las
acciones pendientes.

### Ejecución (2026-12-29T12:49:29Z–12:50:00Z)

- **Respaldo previo:** `/var/backups/gamea-pki/cierre-acceso-20261229T124929Z/`
  (root-only `0700`) con `sshd_config.pre`, `sshd_config.d.pre.tar.gz`,
  `sshd-T.pre.txt`, `root_authorized_keys.pre`,
  `cponce_authorized_keys.pre`, `home-certificado.pre.tar.gz`,
  `passwd.pre.txt`, `group.pre.txt`, `stat.pre.txt`, `estado.pre.txt`,
  `acciones.log` y `sha256sums.txt`.
- **Estado previo comprobado:** `PasswordAuthentication yes`; `certificado`
  uid `1001` con `sudo` (`(ALL : ALL) ALL`), contraseña activa, home solo con
  esqueleto de shell, sin crontab, sin archivo en `/etc/sudoers.d`, sin
  lingering y sin otros archivos uid `1001`; `cponce` uid `1000`, grupo `sudo`,
  `authorized_keys` vacío; `root` con una sola clave (`coolify`,
  `SHA256:tfZ3jL58ObAfJdfU6K/mEPV9QUJFEvJ5xPV0P38Llo0`).
- **Clave del operador en `cponce`:**
  `/home/cponce/.ssh/authorized_keys` (`0600 cponce:cponce`, `.ssh` `0700`) con
  la clave pública `gamea-pki-admin@ssl.ca`
  (`SHA256:0+V1NcQThWcDtEmoAK9trrF/v21F4zathBkhBbyUgBY`). Es la misma clave
  cuyo acceso a `root` se retiró el 2026-12-22; ahora queda autorizada solo
  para `cponce`. Login con clave validado desde la estación: `uid=1000(cponce)`
  con grupo `sudo`.
- **Acceso temporal de ventana:** la clave pública del operador se agregó a
  `/root/.ssh/authorized_keys` solo durante la ventana; al finalizar se
  restauró byte a byte desde el respaldo (`cmp` OK) y quedó únicamente la
  clave de Coolify (`1` línea). El login con la clave del operador como `root`
  fue rechazado después (`Permission denied (publickey)`).
- **Deshabilitar contraseña SSH:** creado
  `/etc/ssh/sshd_config.d/10-gamea-password-auth.conf` (`0644 root:root`) con
  `PasswordAuthentication no`; se lee antes de `50-cloud-init.conf` (que fija
  `yes`); `sshd -t` OK y `systemctl reload ssh.service` (`active`). Valores
  efectivos: `passwordauthentication no`, `pubkeyauthentication yes`,
  `permitrootlogin without-password`, `kbdinteractiveauthentication no`.
  Prueba desde la estación con `PubkeyAuthentication=no`,
  `PreferredAuthentications=password` y `BatchMode=yes`:
  `Permission denied (publickey)`.
- **Retiro de cuenta temporal:** `loginctl terminate-user certificado` y
  `pkill -TERM -u certificado`, luego `userdel -f -r certificado` (`rc=0`).
  Verificado: `getent passwd certificado` y `getent group certificado` sin
  resultado; sin referencias en `/etc/passwd`, `/etc/group`, `/etc/shadow` ni
  `/etc/gshadow`; `/home/certificado` eliminado; sin procesos; sin lingering.
- **Restos en `/tmp`:** `/tmp/gamea-export-20261224T041435Z` ya estaba ausente
  antes de la ventana (verificado en la auditoría previa y en el precheck);
  no se borró nada.
- **Limpieza local:** eliminado el archivo temporal de credencial usado por la
  estación para la conexión administrativa; no se registran secretos en
  documentos ni logs.

### Validación posterior

- Login con clave como `cponce` (`uid=1000`, grupos `sudo`): OK;
  `getent passwd certificado` vacío; `/home/certificado` ausente.
- Login con clave como `root`: `Permission denied (publickey)`; autorizados de
  `root` solo con `coolify`; `authorized_keys` de `cponce` con la clave del
  operador (`SHA256:0+V1…`).
- `auth/scripts/validar-app-admin.sh`: **`OK=30 WARN=0 FAIL=0`**; 11
  contenedores `Up`/`healthy`; CA `0.31.0` `/health ok`; Coolify MCP reporta
  `gamea-step-ca` `running:healthy`, `restart_count=0`.
- Evidencia remota: `/var/backups/gamea-pki/cierre-acceso-20261229T124929Z/`
  (`acciones.log`, `sha256sums.txt`).

### Reversión

- Restaurar `sshd_config.d` desde `sshd_config.d.pre.tar.gz` (o retirar
  `10-gamea-password-auth.conf`), ejecutar `sshd -t` y
  `systemctl reload ssh.service`.
- Restaurar `root_authorized_keys.pre` en `/root/.ssh/authorized_keys` y
  `cponce_authorized_keys.pre` en `/home/cponce/.ssh/authorized_keys` con
  `chown`/`chmod` originales (`stat.pre.txt`).
- Si se necesitara recrear la cuenta temporal: `useradd -m -s /bin/bash
  certificado`, asignar contraseña, agregar a `sudo` y restaurar
  `home-certificado.pre.tar.gz`; no se conserva su contraseña anterior.
- No se modificaron CA, CRL, PostgreSQL, certificados, contenedores ni
  configuración de Coolify.
