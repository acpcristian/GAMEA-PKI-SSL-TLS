# 18. Ventana de kernel y reinicio controlado

> **Clase C.** Reiniciar el host detiene Docker, la CA y el portal durante el
> arranque. Requiere ventana, respaldo verificado y aprobación expresa.
> **Estado:** ventana de kernel `20261228T161545Z` ejecutada y validada el
> 2026-12-28 (`uname -r` = `6.8.0-163-generic`; post-check final
> `2026-12-28T18:14:24Z`, **`FAIL=0 WARN=0`**). Evidencia en
> `/var/backups/gamea-pki/ventana-kernel-20261228T161545Z/`; respaldo previo
> `gamea-stepca-20261228-161547.tar.gz.gpg`. La colisión de IP de `coolify-db`
> con `gamea-pki-admin` detectada en el primer post-check (`FAIL=0 WARN=2`,
> 16:26:42Z) se recuperó el mismo 2026-12-28: `coolify-db` `healthy` en
> `10.0.1.3` y `gamea-pki-admin` reconectado en `10.0.1.5` con alias
> preservados. Corrección permanente de reservas IP ejecutada el
> 2026-12-28T18:42:05Z (ver §3 y `docs/29` §9). La ventana anterior
> `20261215T025557Z` (2026-12-15) pasó a
> `6.8.0-155-generic` con `FAIL=0 WARN=0`. **Fecha del análisis inicial:**
> 2026-12-14.

## 1. Objetivo

Pasar del kernel en ejecución `6.8.0-41-generic` al kernel ya instalado
`6.8.0-155-generic`, aplicar los parches pendientes de `noble-updates`/
`noble-security` y reiniciar una sola vez para que Docker, la CA, el portal y
Authelia arranquen con el kernel nuevo. Incluye el reinicio diferido de
`docker.service` que `needrestart` dejó pendiente.

No cambia firewall, DNS, certificados, configuración de la CA ni el compose. No
despliega nada nuevo.

> La ventana del 2026-12-28 reutilizó este procedimiento con
> `--apply --upgrade --reboot` para instalar y arrancar `6.8.0-163-generic`.

## 2. Estado actual (evidencia)

| Elemento | Valor |
|---|---|
| SO | Ubuntu Server 24.04 LTS |
| Kernel en ejecución | `6.8.0-41-generic` |
| Kernel instalado | `6.8.0-155-generic` |
| `/var/run/reboot-required` | presente |
| `needrestart` | difirió `docker.service` |
| CA / portal / Authelia | `running`, sin cambios pendientes |
| Respaldo | `backup.sh` incluye CA, PostgreSQL y Authelia; verificación con `verificar-respaldo.sh` |
| Certificado del portal | vigente hasta 2027-01-09 (renovación automática activa) |

Fuente: `docs/14-analisis-brecha-prompt-vs-produccion.md` (hallazgo 16,
reconfirmado el 2026-12-13). El estado real se confirma con
`scripts/preflight-ventana-kernel.sh`.

## 3. Procedimiento

### 3.1 Preflight (solo lectura)

```bash
cd /root/gamea-pki
sudo bash scripts/preflight-ventana-kernel.sh
```

Comprueba kernel en ejecución/instalado, `/boot`, espacio, NTP, Docker y
contenedores, endpoints (`/`, `/roots.pem`, `/health`, `/1.0/health`, `:9000`,
`/auth/`), certificado servido, respaldo reciente, passphrase legible y unidades
fallidas. **No modifica nada.** Si hay `FAIL`, no abrir la ventana.

#### Evidencia del preflight de preparación (2026-12-28T14:35:38Z)

- Repo `/root/gamea-pki` en `2eb128e`; `git status --short` vacío.
- Resultado: **`FAIL=0 WARN=3`**; `Preflight OK`.
- WARN esperados: `linux-image-6.8.0-163-generic` y
  `/boot/vmlinuz-6.8.0-163-generic` aún no instalados; la ventana con
  `--upgrade` los instala (sin `--upgrade` se bloquea).
- WARN de sesión: sin `SSH_CLIENT`; para el reinicio usar SSH o consola con
  acceso de recuperación (hipervisor).
- Kernel en ejecución `6.8.0-155-generic`; `/var/run/reboot-required` por
  `libc6` y `apparmor`; NTP sincronizado.
- Docker/contenedores: CA, PostgreSQL, portal, Authelia y `gamea-pki-admin`
  sanos; `coolify-proxy-error-pages` en ejecución; 11 contenedores activos.
- Endpoints: portal `200`, `/roots.pem` `200`, `/health` `200`, `/1.0/health`
  `404`, CA `:9000/health` `200`, `/admin/` `302`, `/auth/` `200`.
- Certificado `ssl.ca.elalto.gob.bo`: vence `2027-01-26T04:26:46Z` (>15 días);
  SAN correcta; Traefik sirve el certificado del archivo.
- Respaldo reciente: `gamea-stepca-20261228-033916.tar.gz.gpg` (10 h), checksum
  presente; `/boot` con ~42 GB libres; sin unidades systemd fallidas; Coolify
  local `302`.
- Observación: `apt list --upgradable` mostró `0` en la caché actual; la
  ventana `--upgrade` ejecuta `apt-get update` antes de actualizar.
- **Verificación de repositorio apt (2026-12-28, posterior al preflight):**
  `git pull --ff-only` a `4282616`; `sudo apt-get update` completó correctamente.
  Candidatos confirmados:
  - `linux-image-generic`: `6.8.0-163.163` (instalado `6.8.0-155.155`).
  - `linux-generic` y `linux-headers-generic`: actualizables a `6.8.0-163.163`.
  - `linux-firmware`: actualizable de `20240318.git3b128b60-0ubuntu2.26` a
    `20240318.git3b128b60.0ubuntu3.1`.
  La ventana con `--upgrade` dispone del kernel objetivo documentado.
- **No autorizado aún:** no se ejecutó `--apply` ni `--reboot`.

### 3.2 Preparación (dry-run y respaldo)

```bash
sudo bash scripts/ventana-kernel.sh            # dry-run: muestra el plan
sudo bash scripts/ventana-kernel.sh --apply    # respalda y prepara, sin reiniciar
```

`--apply` ejecuta, en este orden:

1. Preflight y bloqueo contra ventanas simultáneas.
2. Snapshot en `/var/backups/gamea-pki/ventana-kernel-<fecha>/`: `uname`,
   `dpkg` de kernels, `docker ps`/`inspect`, unidades fallidas, iptables, `df`,
   memoria y rutas.
3. `scripts/backup.sh` con la passphrase del timer.
4. `sha256sum -c` del respaldo y `scripts/verificar-respaldo.sh`
   (contenido de CA/PostgreSQL/Authelia). Si falla, aborta.
5. Validación final de portal, CA y Authelia antes de continuar.

Sin `--upgrade` no se instala nada; solo se prepara el reinicio al kernel que ya
está en `/boot`.

### 3.3 Parcheo opcional

```bash
sudo bash scripts/ventana-kernel.sh --apply --upgrade
```

Ejecuta `apt-get update` y `apt-get -y --with-new-pkgs upgrade` con
`NEEDRESTART_MODE=l` y `NEEDRESTART_SUSPEND=1`: instala paquetes nuevos
(incluido el kernel si faltara) y **no reinicia servicios ahora**; el reinicio
los levanta con el kernel nuevo. No hace `dist-upgrade` ni elimina paquetes.
Puede haber un corte breve si algún trigger de `dpkg` reinicia `docker`, por eso
se hace dentro de la ventana.

### 3.4 Reinicio (opt-in explícito)

```bash
sudo CONFIRM_REBOOT=YES bash scripts/ventana-kernel.sh --apply --reboot
```

`--apply --reboot` repite preflight y respaldo, valida y recién entonces
`systemctl reboot`. Sin `CONFIRM_REBOOT=YES` el script se detiene antes. El
reinicio tarda; la sesión SSH se corta.

Para la próxima ventana (`6.8.0-163-generic` aún no instalado) usar
`--apply --upgrade --reboot` (o preparar con `--apply --upgrade` y luego
`--apply --reboot`); sin `--upgrade` el script se detiene si el kernel objetivo
no está instalado. Si `apt` ofrece un kernel más nuevo, pasar
`TARGET_KERNEL=<versión>-generic` explícitamente.

### 3.5 Validación posterior

```bash
sudo bash scripts/ventana-kernel.sh --check
```

Espera hasta 5 minutos a que portal y CA respondan, y hasta 3 minutos a
Authelia. Comprueba:

- `uname -r` = kernel objetivo y `/var/run/reboot-required` ausente.
- `docker.service` activo; `gamea-step-ca`, `gamea-step-db`, `gamea-pki-portal`
  y (si estaba) `gamea-authelia` en ejecución; mismas imágenes que antes.
- Endpoints `200/200/200/404/200` y `/auth/` `200`.
- Traefik sirve el mismo certificado del archivo.
- NTP sincronizado (TOTP depende de la hora) y Coolify local responde.

La salida queda en `<WORK_DIR>/post-check.log`; `FAIL>0` cierra la ventana como
fallida.

#### Evidencia del post-check (2026-12-28T16:26:42Z)

- Ventana `20261228T161545Z`; `uptime` 6 min; respaldo previo
  `gamea-stepca-20261228-161547.tar.gz.gpg`.
- Kernel: en ejecución y objetivo `6.8.0-163-generic`; sin
  `/var/run/reboot-required`.
- Docker/contenedores: `gamea-step-ca`, `gamea-step-db`, `gamea-pki-portal`,
  `gamea-authelia`, `gamea-pki-admin` y `coolify-proxy-error-pages` en
  ejecución; `gamea-pki-admin`, CA, PostgreSQL, portal y Authelia `healthy`;
  `coolify` en estado `unhealthy`; `coolify-db` (`postgres:15-alpine`) está
  `exited (128)` y desapareció de `docker ps`.
- Endpoints: portal y CA responden; HTTP/HTTPS `/` `200`, `/roots.pem` `200`,
  `/health` `200`, `/1.0/health` `404`, CA `:9000/health` `200`, `/admin/`
  `302`, Authelia `/auth/` `200`; Traefik sirve el certificado del archivo
  (`notAfter=Jan 26 04:26:46 2027 GMT`); NTP sincronizado; sin unidades
  systemd fallidas.
- Resultado: **`FAIL=0 WARN=2`**:
  1. cambió el conjunto de contenedores/imágenes respecto al estado previo:
     el `diff` confirma que la única diferencia es la ausencia de `coolify-db`
     en `docker-ps.after`;
  2. Coolify local respondió `000` y `coolify` figura `unhealthy`, coherente con
     la caída de `coolify-db`.
- Diagnóstico de `coolify-db`: `docker inspect` reporta `status=exited`,
  `exit=128`, `err=failed to set up container networking: Address already in
  use`. **Confirmado con `docker network inspect coolify`:** `gamea-pki-admin`
  ocupa `10.0.1.3/24` en la red `coolify` con aliases `[gamea-pki-admin
  pki-admin]`; `coolify-db` tiene la IP estática `10.0.1.3` y alias `postgres`
  en esa red. Causa: colisión de IP entre `gamea-pki-admin` (dinámica) y
  `coolify-db` (estática) al arrancar Docker tras el reinicio.
- Versiones confirmadas tras `--upgrade`: `linux-image-generic`,
  `linux-generic` y `linux-headers-generic` `6.8.0-163.163`; `linux-firmware`
  `20240318.git3b128b60.0ubuntu3.1`.
- Evidencia completa:
  `/var/backups/gamea-pki/ventana-kernel-20261228T161545Z/post-check.log`.
- Recuperado el 2026-12-28: se liberó `10.0.1.3`, `coolify-db` arrancó
  `healthy` en `10.0.1.3` y `gamea-pki-admin` se reconectó en `10.0.1.5` con
  aliases `gamea-pki-admin` y `pki-admin` preservados. La corrección
  permanente de las IP estáticas/reservas de la red `coolify` se ejecutó el
  2026-12-28T18:42:05Z (ver más abajo y `docs/29` §9).

#### Recuperación y post-check final (2026-12-28T18:14:24Z)

- Respaldo previo de red y contenedores en
  `/var/backups/gamea-pki/red-coolify-<STAMP>/` (`network-coolify.json`,
  `containers.json`).
- Secuencia aplicada: `docker network disconnect coolify gamea-pki-admin` →
  `docker start coolify-db` (`healthy`, `10.0.1.3/24`) →
  `docker network connect --alias gamea-pki-admin --alias pki-admin coolify
  gamea-pki-admin` (`10.0.1.5/24`).
- Resultado: 11 contenedores en ejecución; `coolify` `healthy` y Coolify local
  `302`; `coolify-db` `healthy`; `gamea-pki-admin` `healthy`; CA, PostgreSQL,
  portal, Authelia, `coolify-proxy-error-pages` y `coolify-sentinel`
  operativos; `validar-app-admin.sh` **`OK=30 WARN=0 FAIL=0`**.
- Post-check final `2026-12-28T18:14:24Z`: **`FAIL=0 WARN=0`**; mismos
  contenedores e imágenes que antes del reinicio; sin unidades systemd
  fallidas; portal, CA, Authelia, `/admin/` (`302`), certificado
  (`notAfter=Jan 26 04:26:46 2027 GMT`) y NTP OK.
- Evidencia: `/var/backups/gamea-pki/ventana-kernel-20261228T161545Z/post-check.log`.
- **Corrección permanente ejecutada (2026-12-28T18:42:05Z):** se fijaron las
  IP de `gamea-pki-admin` (`10.0.1.5`) y `gamea-authelia` (`10.0.1.7`) en los
  compose del repo (`4a6a0ae`); la inspección previa confirmó 7/8 reservas
  estáticas y solo `gamea-pki-admin` con `ipam=invalid IP`. Se reconectó
  `gamea-pki-admin` con `--ip 10.0.1.5` y alias preservados; inspección final
  8/8 con `ipam` correcto, 11 contenedores activos, `coolify-db`/`coolify`/
  `gamea-pki-admin` `healthy`, `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0` y
  post-check `18:42:44Z` **`FAIL=0 WARN=0`**. Evidencia:
  `/var/backups/gamea-pki/red-coolify-20261228T184205Z/`. Ver `docs/29` §9.

## 4. Riesgos y mitigaciones

| Riesgo | Mitigación |
|---|---|
| Corte de CA/portal durante el arranque | Ventana; el estado es persistente (volúmenes `step_ca_data`, `step_db_data`, `authelia_data`). |
| El host no vuelve a la red | Consola del hipervisor y arranque del kernel anterior desde GRUB. |
| `/boot` lleno al instalar kernel | El preflight falla con menos de 100 MB libres. |
| Fallo de `apt` a mitad | `set -e` aborta antes del reinicio; revisar `apt.log` y `dpkg --audit`. |
| Certificado vencido tras el reinicio | Preflight falla si vence en ≤7 días; el timer renueva si quedan ≤15. |
| Authelia no vuelve | `restart: unless-stopped`; la validación reintenta 3 min; break-glass en `docs/17`. |
| Sesiones TOTP invalidadas por reloj | NTP se comprueba antes y después. |
| Respaldo no restaurable | `verificar-respaldo.sh` corre antes del reinicio; si falla, no se reinicia. |

Ventana sugerida: fuera de horario de emisión de certificados, con la estación
de administración conectada y el hipervisor accesible. No coincide con ventanas
de firewall, TLS o Authelia.

## 5. Reversión

El script no reinstala el kernel antiguo automáticamente. Si el host arranca
pero algo falla de forma crítica:

1. **Volver al kernel anterior** (preferido): reiniciar y, en GRUB, elegir
   *Advanced options for Ubuntu* → `6.8.0-41-generic` → arrancar. Docker y los
   contenedores usan los mismos volúmenes; no se pierde estado.
2. Confirmar con el post-check: `uname -r`, portal, CA, Authelia y NTP.
3. Congelar la actualización mientras se diagnostica:
   `sudo apt-mark hold linux-image-6.8.0-155-generic` (liberar con `unhold`).
4. No eliminar el kernel antiguo ni el respaldo hasta validar varios días.

Si el arranque nuevo no llega a la red, usar la consola del hipervisor, elegir el
kernel anterior en GRUB y registrar el incidente.

## 6. Autorización y registro

- [x] Autorización expresa de la ventana (clase C), fecha y responsable.
- [x] Preflight sin `FAIL`.
- [x] Respaldo nuevo verificado (`sha256` + `verificar-respaldo.sh`).
- [x] Reinicio autorizado con `CONFIRM_REBOOT=YES`.
- [x] Post-check con `FAIL=0`; registrar `uname -r` y hora UTC.

| Fecha (UTC) | Responsable | Acción | Resultado | Evidencia |
|---|---|---|---|---|
| 2026-12-15T02:57:24Z | `cponce` / `root` | Ventana `20261215T025557Z` (`--apply --reboot` + `--check`) | `FAIL=0 WARN=0`; `uname -r` = `6.8.0-155-generic`; CA, DB, Portal, Authelia, Coolify y NTP OK | `/var/backups/gamea-pki/gamea-stepca-20261215-025557.tar.gz.gpg`, `/var/backups/gamea-pki/ventana-kernel-20261215T025557Z/post-check.log` |
| 2026-12-28T16:15:45Z (post-check inicial 16:26:42Z) | `root` | Ventana `20261228T161545Z` (`--apply --upgrade --reboot` + `--check`) | `FAIL=0 WARN=2` inicial; `uname -r` = `6.8.0-163-generic`; paquetes de kernel `6.8.0-163.163` y `linux-firmware 20240318.git3b128b60.0ubuntu3.1`; sin reinicio pendiente; CA/DB/Portal/Authelia/Panel/error-pages y endpoints OK; NTP OK. WARN: `coolify-db` `exited (128)` por `Address already in use` (colisión IP `10.0.1.3` con `gamea-pki-admin`), `coolify` `unhealthy` y Coolify local `000` | `/var/backups/gamea-pki/gamea-stepca-20261228-161547.tar.gz.gpg`, `/var/backups/gamea-pki/ventana-kernel-20261228T161545Z/post-check.log` |
| 2026-12-28T18:14:24Z | `root` | Recuperación red `coolify` (`disconnect/connect gamea-pki-admin`, `start coolify-db`) + post-check final | `coolify-db` `healthy` `10.0.1.3`; `gamea-pki-admin` `healthy` `10.0.1.5` con aliases preservados; 11 contenedores; `coolify` `healthy` y local `302`; `validar-app-admin.sh` `OK=30 WARN=0 FAIL=0`; post-check final **`FAIL=0 WARN=0`** | `/var/backups/gamea-pki/red-coolify-<STAMP>/`, `/var/backups/gamea-pki/ventana-kernel-20261228T161545Z/post-check.log` |

## 7. Referencias

- `scripts/preflight-ventana-kernel.sh` — preflight de solo lectura.
- `scripts/ventana-kernel.sh` — respaldo, parcheo opcional y reinicio opt-in.
- `scripts/post-ventana-kernel.sh` — validación posterior y evidencia.
- `scripts/backup.sh` y `scripts/verificar-respaldo.sh` — respaldo y verificación.
- `docs/11-respaldos.md` — custodia y restauración.
- `docs/17-pruebas-authelia.md` — break-glass y matriz de Authelia.
- `docs/14-analisis-brecha-prompt-vs-produccion.md` — hallazgo del kernel.
