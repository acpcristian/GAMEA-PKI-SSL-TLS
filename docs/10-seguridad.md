# 10. Seguridad y Firewall

## Reglas UFW recomendadas en `172.16.100.120`

- `TCP 9000` (Smallstep CA): permitir únicamente desde `172.16.100.64/26`, `172.16.0.41` (SIREGAR) y subredes institucionales autorizadas. **Nunca abrir a `0.0.0.0/0`**.
- `TCP 22` (SSH) y `TCP 8000` (Coolify): restringidos a equipos de administración.
- **Claves privadas:** Nunca almacenar claves privadas de servidores clientes dentro de `gamea-step-ca`.
- **Raíz offline:** Retirar `/home/step/secrets/root_ca_key` tras la inicialización.

## Docker y UFW: cadena `DOCKER-USER`

UFW está inactivo y, aunque se activara, Docker publica `80/443/9000` sin pasar por él. El control efectivo es la cadena `DOCKER-USER`.

`linux/firewall-docker-user.sh` crea la cadena `GAMEA-PKI` y la engancha al inicio de `DOCKER-USER`. Las reglas usan `-i "${WAN_IF}"`, por lo que **solo restringen la entrada por la interfaz física**; no bloquean la salida de los contenedores (pulls, webhooks, ACME) ni el tráfico entre contenedores.

### Estrategia en dos etapas

1. **Cerrar Internet sin romper clientes internos:** permitir `172.16.0.0/16` y `10.0.0.0/8` a `80/443/9000`; los puertos administrativos (`8000/8080/6001/6002`) solo desde la estación de administración; el resto del TCP nuevo entrante por WAN se descarta.
2. **Endurecer el API de la CA:** reducir `CA_CIDRS` a `172.16.100.64/26`, `172.16.0.41` y las subredes concretas de clientes que solicitan certificados.

### Etapa 1: cerrar Internet sin romper clientes internos

```bash
cd /root/gamea-pki

# Dry-run: muestra las reglas sin aplicarlas
sudo ./linux/firewall-docker-user.sh

# Aplicar etapa 1 (cerrar Internet, permitir red interna)
sudo PORTAL_CIDRS="172.16.0.0/16 10.0.0.0/8" \
     CA_CIDRS="172.16.0.0/16 10.0.0.0/8" \
     ADMIN_CIDRS="172.16.230.5/32" \
     ./linux/firewall-docker-user.sh --apply

# Ver estado
sudo ./linux/firewall-docker-user.sh --status
```

### Puertos administrativos y cierre por defecto

`ADMIN_PORTS=8000,8080,6001,6002` (Coolify UI, dashboard de Traefik, terminal/realtime) solo se permiten desde `ADMIN_CIDRS`. Por defecto `ADMIN_CIDRS=172.16.230.5/32`; agregar un `/32` por cada estación de administración adicional antes de aplicar.

Después de las reglas de portal, CA y administración, la cadena aplica:

```text
-A GAMEA-PKI -i ens160 -p tcp -m conntrack --ctstate NEW -j DROP
```

Ese **DROP por defecto** cierra cualquier otro TCP nuevo que entre por WAN hacia un puerto publicado por Docker. No toca SSH (es tráfico del host, cadena `INPUT`) ni la salida de los contenedores (`-o`, no `-i`).

Antes de aplicar, verificar:

1. La IP de la estación de administración (`ipconfig` en Windows) coincide con `ADMIN_CIDRS`.
2. Se conserva una sesión SSH abierta como rescate; el cambio no afecta SSH.
3. Si Coolify despliega por webhook externo de GitHub hacia `8000`, ese webhook quedará bloqueado: desplegar manualmente desde la UI o crear un runner interno. Es el comportamiento buscado al cerrar Internet.

Validación:

```bash
# Desde la estación de administración: la UI debe cargar
curl -k -I http://172.16.100.120:8000

# Desde otra red interna no autorizada: debe fallar por timeout
curl -m 5 -I http://172.16.100.120:8000

# La cadena debe mostrar el DROP final
sudo iptables -S GAMEA-PKI
```

### Etapa 2a: instrumentar `9000` sin bloquear

`linux/firewall-docker-user.sh` agrega una regla `LOG` rate-limited para nuevos intentos a `CA_PORTS`, con prefijo `GAMEA-PKI-9000`. **No cambia el acceso**: solo registra. Sirve para inventariar clientes que conectan poco (por ejemplo, solo al renovar).

```bash
cd /root/gamea-pki
git pull --ff-only
sudo install -m 644 linux/systemd/gamea-pki-firewall.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl restart gamea-pki-firewall.service
sudo iptables -S GAMEA-PKI | grep GAMEA-PKI-9000
```

Ver eventos en vivo:

```bash
sudo journalctl -k -f | grep GAMEA-PKI-9000
```

Esperar un periodo representativo (idealmente 7 días), luego usar `scripts/auditoria-9000.sh`; su sección de kernel log agrega IPs y subredes. El rate limit es 10/min con burst 20; si hay mucho tráfico, complementar con `ss`, conntrack y logs de la CA.

### Etapa 2b: inventario antes de reducir `CA_CIDRS`

No reducir `9000` a una lista incompleta: los clientes pueden conectar solo al renovar. `scripts/auditoria-9000.sh` es **solo lectura** y muestra reglas/contadores, conexiones establecidas, conntrack, IPs en logs de la CA, eventos `GAMEA-PKI-9000` y, opcionalmente, una captura de SYN sin payload.

```bash
cd /root/gamea-pki

# Snapshot: reglas, conexiones, conntrack y logs de la CA
sudo bash ./scripts/auditoria-9000.sh

# Muestra de 30 min en horario representativo (guardar fuera del repo)
sudo bash ./scripts/auditoria-9000.sh --capture 1800 \
  | tee /root/auditoria-9000-$(date +%F).txt

# Dry-run con la propuesta (no aplica); agregar las subredes observadas
sudo PROPOSED_CA_CIDRS="172.16.100.64/26 172.16.230.5/32 172.16.0.41/32 172.16.X.0/24" \
  bash ./scripts/auditoria-9000.sh
```

- La propuesta base incluye la subred del servidor (`172.16.100.64/26`), el equipo de administración (`172.16.230.5/32`) y SIREGAR (`172.16.0.41/32`).
- Agregar solo las subredes de clientes observadas; no incluir `10.0.0.0/8` ni `172.16.0.0/16` completos sin evidencia.
- La captura es una muestra: complementar con inventario de clientes (CMDB/DHCP/DNS), configuración de los clientes `step` y logs de la CA.
- No commitear la salida de la auditoría: contiene IPs internas.

Aplicar la etapa 2 después de validar desde cada subred cliente:

```bash
sudo CA_CIDRS="172.16.100.64/26 172.16.230.5/32 172.16.0.41/32 172.16.X.0/24" \
  ./linux/firewall-docker-user.sh --apply
```

> `--apply` recrea la cadena `GAMEA-PKI` (ventana de milisegundos). Aplicar en horario de baja actividad; SSH no se toca.
>
> Antes de cambiar nada, `--apply` guarda un snapshot en `/var/backups/gamea-pki/iptables-filter-<fecha>.rules` y lo restaura automáticamente si la aplicación falla a mitad. Conservar ese archivo para rollback manual: `sudo iptables-restore < /var/backups/gamea-pki/iptables-filter-<fecha>.rules`.

Persistir el cambio en la unidad systemd (si no, un reinicio vuelve a la etapa 1):

```bash
sudo sed -i 's|^Environment="CA_CIDRS=.*|Environment="CA_CIDRS=172.16.100.64/26 172.16.230.5/32 172.16.0.41/32 172.16.X.0/24"|' \
  /etc/systemd/system/gamea-pki-firewall.service
sudo systemctl daemon-reload
sudo systemctl restart gamea-pki-firewall.service
```

Reversión inmediata a la etapa 1 si un cliente válido queda bloqueado:

```bash
sudo CA_CIDRS="172.16.0.0/16 10.0.0.0/8" ./linux/firewall-docker-user.sh --apply
```

- `WAN_IF` se autodetecta desde el default route (`ens160`); se puede forzar con `WAN_IF=ens160`.
- `PORTAL_PORTS=80,443`; `CA_PORTS=9000`; `ADMIN_PORTS=8000,8080,6001,6002`.
- `ADMIN_CIDRS` debe contener la IP de la estación de administración; si se deja vacío o incorrecto, la UI de Coolify queda bloqueada (SSH sigue disponible).
- Persistencia: `linux/systemd/gamea-pki-firewall.service`. Al aplicar la etapa 2, actualizar `CA_CIDRS` en la unidad y reiniciar el servicio; si no, un reinicio vuelve a la etapa 1.
- **SSH (22) no se toca**: si una red autorizada queda mal configurada, se puede entrar por SSH y revertir.
- **IPv6:** `linux/firewall-docker-user.sh` es IPv4. Los puertos administrativos se cierran por IPv6 con `linux/firewall-ipv6.sh` (ver más abajo). Verificar `ip -6 addr show scope global`; si aparece IPv6 global en `ens160`, no aplicar la ventana IPv6 sin replicar antes portal/CA.
- **Validación:** probar desde **otro equipo** de la red interna; desde el propio servidor el tráfico es local y no pasa por `DOCKER-USER`.

### Reversión

Restauración exacta desde el snapshot creado por `--apply`:

```bash
sudo iptables-restore < /var/backups/gamea-pki/iptables-filter-<fecha>.rules
```

O retirar la cadena (el portal/CA quedan con las reglas de Docker por defecto):

```bash
sudo iptables -D DOCKER-USER -j GAMEA-PKI
sudo iptables -F GAMEA-PKI
sudo iptables -X GAMEA-PKI
```

## IPv6: puertos administrativos (interino)

Auditoría del 2026-12-12:

- `ens160` **no** tiene IPv6 global ni ULA; solo link-local (`fe80::/64`).
- La red Docker `coolify` tenía `EnableIPv6=true` con ULA `fd5a:6e25:5339::/64` (auditoría 2026-12-12). **Actualización 2026-12-22:** se recreó la red sin IPv6 (`EnableIPv6=false`, id `64e1f1ef…`, solo `10.0.1.0/24`), con respaldo en `/var/backups/gamea-pki/network-coolify-20261222T041952Z` y parche en `/data/coolify/source/upgrade.sh`; ver `docs/26-politica-crl-red.md` §4.
- Docker publica `80/443/8000/8080/9000/6001/6002` en `[::]` y agrega reglas `DOCKER` IPv6 para los contenedores de Coolify (`::6`, `::7`). Aunque la red `coolify` ya no tenga IPv6, los listeners `[::]` de `docker-proxy` pueden persistir; el filtro IPv6 de esta sección sigue siendo el control efectivo.
- `DOCKER-USER` IPv6 estaba **vacío**: un equipo del mismo L2 podía alcanzar `8000/8080/6001/6002` por la link-local del servidor y saltarse `ADMIN_CIDRS`. No había logging IPv6.

`linux/firewall-ipv6.sh` y `linux/systemd/gamea-pki-firewall6.service` cierran ese camino:

- `GAMEA-PKI6` en `DOCKER-USER` (camino DNAT/forwarded).
- `GAMEA-PKI6-IN` en `INPUT` (camino `docker-proxy`).
- Solo `-i ens160`, solo IPv6 y solo `ADMIN_PORTS`; no toca portal/CA, IPv4, SSH ni la red Docker.
- `LOG_ADMIN=1` registra intentos con prefijo `GAMEA-PKI6-ADMIN`.
- `ADMIN_CIDRS6` vacío: no hay estación administrativa IPv6 definida.

El DNAT IPv6 de Docker excluye `! -s fe80::/10`: los clientes del mismo L2 con origen link-local **no** pasan por `DOCKER-USER`, sino por `docker-proxy` (`INPUT`). Por eso `GAMEA-PKI6-IN` es el control efectivo para ese caso; `GAMEA-PKI6` cubre el resto.

La prueba link-local solo aplica desde un equipo en el **mismo L2/VLAN** que `ens160` (`172.16.100.0/24`). Desde `172.16.230.5` u otra subred no hay ruta a `fe80::`; eso no es un fallo del filtro. En Windows usar `curl.exe` (no `curl`, que es alias de `Invoke-WebRequest`).

```bash
cd /root/gamea-pki
sudo ./linux/firewall-ipv6.sh --status   # estado actual
sudo ./linux/firewall-ipv6.sh            # dry-run
```

Ventana con respaldo y rollback:

```bash
sudo bash ./scripts/ventana-ipv6.sh            # dry-run
sudo bash ./scripts/ventana-ipv6.sh --apply
```

Rollback: `sudo bash /var/backups/gamea-pki/ventana-ipv6-<fecha>/rollback.sh`.

> El rollback **no** es parte de la validación: elimina las cadenas IPv6 y reabre el bypass. Ejecutarlo solo para revertir de verdad. La ruta exacta la imprime la ventana al final.

**Hecho 2026-12-22 (bloque 1.4):** se retiró `EnableIPv6` de la red `coolify` y se recreó con solo IPv4 (`10.0.1.0/24`); los 8 contenedores se reconectaron preservando IPv4 y alias, y `upgrade.sh` quedó parcheado para no volver a crearla con `--ipv6`. Evidencia, respaldos y rollback en `docs/26-politica-crl-red.md` §4. Los listeners `[::]` de `docker-proxy` se mantienen aunque el backend no tenga IPv6; el filtro de esta sección sigue siendo el control durable. No aplicar `disable_ipv6=1` en `ens160` sin revisar antes si algo depende de la link-local.

## Ventana P0 automatizada (firewall etapa 1 + timer TLS)

`scripts/ventana-p0.sh` reduce la ventana a dos comandos y genera su propio rollback. Es **clase C**: aplica firewall y timer en producción; no ejecutar fuera de ventana ni sin autorización.

```bash
cd /root/gamea-pki
git pull --ff-only

# 1) Preflight de SOLO LECTURA: no modifica nada
sudo bash ./scripts/preflight-ventana-p0.sh

# 2) Ensayo: muestra el plan sin aplicar
sudo bash ./scripts/ventana-p0.sh

# 3) Ventana
sudo bash ./scripts/ventana-p0.sh --apply

# Opcional: probar una emisión forzada en la misma ventana
sudo bash ./scripts/ventana-p0.sh --apply --test-renewal
```

Qué hace `--apply`:

1. Valida que el repo esté limpio y en `main`, y ejecuta el preflight; aborta si hay fallos.
2. Crea `/var/backups/gamea-pki/ventana-p0-<fecha>/` (modo `0700`) con:
   - `iptables-filter.rules` (snapshot exacto),
   - copia de `/data/coolify/proxy/dynamic` y `/data/coolify/proxy/certs` (contiene material sensible),
   - unidades systemd previas,
   - `state.env` y `rollback.sh`.
3. Instala y habilita `gamea-pki-firewall.service` (etapa 1: red interna y `DROP` por defecto).
4. Instala y habilita `gamea-pki-portal-tls.timer`; ejecuta el servicio una vez (sin forzar emisión).
5. Valida portal `80/443`, `/roots.pem`, `/health`, `/1.0/health` y CA `:9000/health`.
6. Si algo falla, restaura iptables y unidades automáticamente.

Rollback manual (también se imprime al final):

```bash
sudo bash /var/backups/gamea-pki/ventana-p0-<fecha>/rollback.sh
```

Límites deliberados:

- **No reduce `CA_CIDRS`**: eso requiere logging y `scripts/auditoria-9000.sh` (etapa 2b).
- **No despliega Authelia** ni la app administrativa: ventana separada.
- El timer renueva con umbral de 15 días; si el certificado vence en menos, el preflight lo advierte y conviene usar `--test-renewal`.
- Validar siempre desde **otro equipo**: el tráfico local al servidor no pasa por `DOCKER-USER`.

### Checklist go/no-go de la ventana

Antes de `--apply`, confirmar:

- [ ] `scripts/preflight-ventana-p0.sh` termina con `FAIL=0`.
- [ ] La IP de la estación de administración coincide con `ADMIN_CIDRS` (`172.16.230.5/32` por defecto). El preflight imprime `SSH client`.
- [ ] Hay una sesión SSH de rescate abierta; el cambio no afecta `INPUT`/SSH.
- [ ] Coolify responde localmente (`http://127.0.0.1:8000/` en `200`/`302`).
- [ ] El certificado del portal tiene >15 días o se acepta ejecutar `--test-renewal`.
- [ ] No hay deploys abiertos en Coolify y la CA está `healthy`.
- [ ] Se acepta que el webhook externo de GitHub hacia `8000` quedará bloqueado; los deploys serán manuales o por runner interno.
- [ ] Ventana de baja actividad y responsable disponible para rollback.

No ejecutar la ventana desde una VPN inestable ni sin consola/SSH de rescate.

## Endurecimiento SSH, `fail2ban` y `auditd` (ventana 2026-12-24)

Ejecutado en `srv-sslpanel` en la ventana clase C documentada en `docs/29`:

- **SSH** `/etc/ssh/sshd_config.d/60-gamea-hardening.conf`: `X11Forwarding no`, `MaxAuthTries 4`, `LoginGraceTime 30`, `ClientAliveInterval 300`, `ClientAliveCountMax 2`, `PermitRootLogin without-password`, `KbdInteractiveAuthentication no`, `PermitEmptyPasswords no`. **`PasswordAuthentication no` desde el 2026-12-29** mediante `/etc/ssh/sshd_config.d/10-gamea-password-auth.conf` (se lee antes de `50-cloud-init.conf`, que fija `yes`); la clave pública del operador (`gamea-pki-admin@ssl.ca`, `SHA256:0+V1…`) está autorizada en `cponce` (`0600 cponce:cponce`) y validada, mientras `root` conserva solo la clave de Coolify. Evidencia en `docs/29` §10.
- **`fail2ban`**: `/etc/fail2ban/jail.d/99-gamea-pki.local` con `ignoreip = 127.0.0.1/8 ::1 172.16.230.5/32`, `bantime = 1h`, `findtime = 10m`, `maxretry = 5`, jail `sshd` con backend `systemd` y acción `nftables` de la configuración de paquete. La tabla propia `inet f2b-table` es independiente de `GAMEA-PKI`.
- **`auditd`**: `/etc/audit/rules.d/99-gamea-pki.rules` vigila `passwd/group/shadow/gshadow`, `sudoers*`, `sshd_config*`, `fail2ban`, `audit` y la ejecución de `auditctl` (11 reglas). Se carga con `augenrules --load`; el servicio queda habilitado.
- **Reversión:** retirar el drop-in SSH y recargar `sshd`; `systemctl disable --now fail2ban` y retirar el `.local`; retirar las reglas propias de auditoría, `augenrules --load` y `systemctl disable --now auditd`. La evidencia previa está en `/var/backups/gamea-pki/ventana-clase-c-20261224T0451Z/`.
- **Estado 2026-12-29:** `PasswordAuthentication no` efectivo y cuenta temporal `certificado` retirada (`userdel -f -r`, sin referencias ni restos); `root` solo con clave de Coolify; `cponce` con clave del operador. El reboot por `libc6`/`apparmor` y la actualización de kernel/firmware `6.8.0-163` se atendieron en la ventana de kernel del 2026-12-28 (`docs/18`). Evidencia del cierre de acceso: `/var/backups/gamea-pki/cierre-acceso-20261229T124929Z/` y `docs/29` §10.
