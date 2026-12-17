# Pruebas de Authelia (MFA) — `/auth`

> Complementa `docs/16-auth-mfa.md` §9 y §14. Estado: `/auth` desplegado el
> 2026-12-13 (commit `6e76ef1`), usuario `cponce` en `pki-admins`, sin segundo
> factor enrolado al momento de escribir este documento.
>
> Ninguna prueba de esta matriz modifica la CA ni el portal. Las que sí tocan
> el servicio (break-glass, restauración) se hacen en ventana y con respaldo.

## 1. Entorno

| Elemento | Valor |
|---|---|
| Host | `srv-sslpanel` (`172.16.100.120`) |
| Dominio | `ssl.ca.elalto.gob.bo` |
| Portal de login | `https://ssl.ca.elalto.gob.bo/auth/` |
| Contenedor | `gamea-authelia` (`authelia/authelia:4.39.28`) |
| Compose | `/root/gamea-pki/auth/docker-compose.authelia.yml` (+ `.traefik.yml`) |
| Respaldos | `/var/backups/gamea-pki/authelia-*` y `gamea-stepca-*.tar.gz.gpg` |
| Sesión | `1h` absoluta, `15m` inactividad, cookie `gamea_session` |
| Regulación | 5 intentos / 5 min, ban 15 min por IP |

Todas las pruebas se ejecutan como root en el servidor, salvo las de navegador,
que se hacen desde la estación de administración autorizada.

### 1.1 Estado al 2026-12-14

| Bloque | Verde | Pendiente / Observación |
|---|---|---|
| Portal y salud | A1, A2, A13 | — |
| Credenciales y sesión | A3, A4, A5, A6, A7, A8, A9, A10, A11 | — |
| Segundo factor | A16, A17 (forward-auth) | **Cerrado 2026-12-17T02:39:53Z:** TOTP superado el 2026-12-16T03:33:55Z (`TOTP successful=1`; `last_used_at` actualizado). Tras el redeploy del panel (2026-12-17T02:29Z), `PANEL_VIEW` y `ME_READ` registraron `Remote-User=cponce`, `Remote-Groups=["pki-admins"]`, `Remote-Name` y `Remote-Email`; `validar-app-admin.sh` `OK=27 WARN=0 FAIL=0` (`name=ok email=ok groups=ok`). WebAuthn no se usa: el segundo factor es TOTP |
| Configuración viva | A12 (probado 2026-12-14) | Con bind mount de archivo único (`./users.yml:/config/users.yml`), `fsnotify` no dispara `Reloaded successfully` ni con `sed -i` (cambia inodo) ni con `tee` in-place. Los cambios en `users.yml` se aplican con recreación controlada (`--force-recreate`, §8.1). Montar `users.yml` por directorio queda como mejora clase C. |
| Continuidad | A14, A15, B1, B2, B3 | — (`B2a`/`B2b`/`B2c`/`B3` verificados `[PASS]` en `be48a4f`) |

Cerrado fuera de la matriz: rotación del TOTP tras el incidente de manejo del
secreto, y corrección del script de PowerShell para Windows Server.

## 2. Matriz de pruebas

### 2.1 Ejecutables ahora (sin `/admin`)

| ID | Prueba | Comando / acción | Resultado esperado |
|---|---|---|---|
| A1 | `/auth/` sirve el portal de login | `curl -k -sS -o /dev/null -w '%{http_code}\n' https://ssl.ca.elalto.gob.bo/auth/` | `200` y cuerpo distinto al index del portal |
| A2 | Health de Authelia | `curl -k -sS https://ssl.ca.elalto.gob.bo/auth/api/health` | JSON `{"status":"OK"}` |
| A3 | Credenciales inválidas | formulario de login con contraseña errónea | error de autenticación, sin `500` ni traza |
| A4 | Login válido | usuario `cponce` + contraseña | sesión creada; cookie `gamea_session` |
| A5 | Logout | botón de salir o `POST /auth/api/logout` | cookie invalidada; `/auth/` vuelve a pedir credenciales |
| A6 | No enumeración de usuarios | login con usuario inexistente | mensaje genérico idéntico al de contraseña errónea |
| A7 | Fuerza bruta | 5+ intentos fallidos **dentro de `find_time` (5 min)** desde la misma IP | el 5.º **registra** el ban; la respuesta sigue siendo `401` genérico (el ban se confirma con A8) |
| A8 | Estado de baneos | `docker compose -f docker-compose.authelia.yml exec -T gamea-authelia authelia storage bans ip list --config /config/configuration.yml` | la IP de prueba aparece listada |
| A9 | Desbloqueo manual | `… authelia storage bans ip revoke <IP> --config /config/configuration.yml` (o `-i <id>`) | el ban desaparece y un **login con contraseña correcta** vuelve a funcionar |
| A10 | Expiración por inactividad | login, esperar 15 min sin actividad, recargar `/auth/` | exige credenciales de nuevo |
| A11 | Expiración absoluta | login, actividad intermitente durante 1 h | sesión cerrada a la hora |
| A12 | Cambio de `users.yml` | editar `users.yml` (p. ej. `displayname`) con respaldo y validar el YAML | con el mount actual no hay recarga: recrear `gamea-authelia` (§8.1); el login refleja el cambio |
| A13 | Sin puertos publicados | `docker inspect -f '{{range $p, $conf := .NetworkSettings.Ports}}{{range $conf}}{{if .HostPort}}{{$p}} {{end}}{{end}}{{end}}' gamea-authelia` | vacío |
| A14 | Regresión portal/CA | `curl` a `/`, `/roots.pem`, `/health`, `/1.0/health`, `:9000/health` | `200`, `200`, `200`, `404`, `200` |
| A15 | Break-glass | `docker stop gamea-authelia` y repetir A14 + A1 | portal y CA intactos; `/auth/` `502`/`503`/`504`; `docker start` restaura |

> A3/A6/A7 se pueden hacer sin navegador:
>
> ```bash
> curl -k -sS -X POST https://ssl.ca.elalto.gob.bo/auth/api/firstfactor \
>   -H 'Content-Type: application/json' \
>   -d '{"username":"cponce","password":"<erronea>","keepMeLoggedIn":false}' \
>   -w '\n%{http_code}\n'
> ```
>
> A7/A8/A9: la regulación banea la **IP de origen**. Si se prueba desde la
> estación de administración, esa estación queda 15 min sin poder autenticarse;
> conviene usar un host secundario o revocar el ban de inmediato con A9.
>
> La regulación cuenta los fallos desde la IP: dos intentos de A3/A6 hechos
> desde el propio servidor ya consumen 2 de los 5 del umbral.
>
> **Observado el 2026-12-13:** un bucle de 4 intentos no disparó el ban porque
> `max_retries: 5` exige 5 dentro de `find_time: 5m`, y los dos intentos de
> A3/A6 habían quedado fuera de esa ventana. Con 6 intentos seguidos sí se
> alcanza el umbral.
>
> **El estado de ban no se ve por HTTP.** El handler de primer factor responde
> `401` con `Authentication failed. Check your credentials.` tanto a una
> contraseña errónea como a una IP/usuario baneados (verificado en el código de
> Authelia 4.39: solo `ErrUserIsBanned` se trata aparte y con el mismo mensaje).
> La evidencia del ban es siempre `bans ip list`; la del desbloqueo es un
> **login correcto** tras revocar.
>
> Los comandos de `docker compose` se ejecutan desde `/root/gamea-pki/auth`,
> que es donde está `docker-compose.authelia.yml`; si no, falla con
> `compose file ... is invalid: no such file or directory`.
>
> Búsqueda de eventos de autenticación en los logs (Authelia registra
> `Successful/Unsuccessful 1FA authentication`):
>
> ```bash
> docker logs gamea-authelia 2>&1 | grep -iE '(un)?successful (1FA|2FA)|regulation' | tail -30
> ```

### 2.2 Diagnóstico de la regulación

Si se acumulan fallos y `bans ip list` sigue vacío, comprobar en este orden:

```bash
cd /root/gamea-pki/auth

# 1) Bans por usuario: si 'modes' no se aplicó, el ban queda en la cuenta, no en la IP
docker compose -f docker-compose.authelia.yml exec -T gamea-authelia \
  authelia storage bans user list --config /config/configuration.yml

# 2) ¿Qué archivo monta realmente el contenedor?
docker inspect -f '{{range .Mounts}}{{.Source}} => {{.Destination}} rw={{.RW}}{{"\n"}}{{end}}' gamea-authelia

# 3) ¿La configuración efectiva tiene el bloque regulation?
docker exec gamea-authelia cat /config/configuration.yml | grep -A5 '^regulation'
```

Sin errores de escritura en los logs (`failed to record`/`failed to save ban`), un
listado vacío de IP con intentos contabilizados apunta a que el modo efectivo es
`user` (el valor por defecto) y no `ip`: el ban se crea sobre `cponce` y se
revoca con `bans user revoke cponce`.

Si la configuración efectiva **sí** muestra `modes: - 'ip'` y tampoco hay bans de
usuario, el siguiente nivel es la propia tabla de intentos: si las filas no
coinciden en IP o en marca de tiempo con la ventana `find_time`, el regulador
nunca alcanza el umbral.

```bash
cd /root/gamea-pki/auth
TMPD=$(mktemp -d) && chmod 700 "$TMPD"
for f in db.sqlite3 db.sqlite3-wal db.sqlite3-shm; do
  docker cp "gamea-authelia:/data/${f}" "$TMPD/" 2>/dev/null || true
done
python3 - "$TMPD/db.sqlite3" <<'PY'
import sqlite3, sys, datetime
c = sqlite3.connect(sys.argv[1])
print("ahora(utc):", datetime.datetime.utcnow().isoformat(timespec="seconds"))
print("journal:", c.execute("pragma journal_mode").fetchone())
for t in ("authentication_logs", "banned_ip", "banned_user"):
    try: print(t, c.execute(f"select count(*) from {t}").fetchone()[0])
    except Exception as e: print(t, "ERR", e)
cols = [r[1] for r in c.execute("pragma table_info(authentication_logs)")]
print("columnas:", cols)
sel = [x for x in ("time","successful","banned","username","remote_ip","auth_type") if x in cols]
for r in c.execute(f"select {','.join(sel)} from authentication_logs order by time desc limit 10"):
    print(r)
PY
rm -rf "$TMPD"
```

Lectura: `authentication_logs` debe tener las filas recientes con
`successful=0`, `remote_ip=172.16.100.120` y `time` dentro de los últimos 5
minutos. Si el conteo es 0 (sin errores de escritura) o la IP/tiempo no
coinciden, el problema está en la filtración de la consulta del regulador y no
en la política.

**Lección del 2026-12-13:** `bans ip list` **oculta los bans vencidos**. El ban
de IP sí se creó (fila en `banned_ip` con `source=regulation`, vencimiento a los
15 min) y el 6.º intento quedó marcado `banned=1` en `authentication_logs`; el
listado salió vacío porque se consultó **después** del vencimiento. Para
A7-A9 hay que listar de inmediato o leer la tabla:

```bash
# dentro del mismo bloque de inspección
print(c.execute("select id, expires, ip, source, reason from banned_ip").fetchall())
```

### 2.3 Reto de segundo factor

| ID | Prueba | Alcance |
|---|---|---|
| A16 | Reto TOTP | **Verificado 2026-12-16T03:33:55Z**: TOTP superado; la ruta con policy `two_factor` (`/admin`) quedó probada en A17 |
| A17 | WebAuthn y forward-auth (`Remote-User`, `Remote-Groups`, `Remote-Name`, `Remote-Email`) | **Cerrado 2026-12-17T02:39:53Z** con la app administrativa detrás de `authelia@file`: `PANEL_VIEW`/`ME_READ` registraron `cponce`, `pki-admins`, `name` y `email`; `validar-app-admin.sh` `OK=27 WARN=0 FAIL=0`. WebAuthn no se usa (TOTP) |

**Estado verificado el 2026-12-16T03:33:55Z:** el operador completó el TOTP.
`authentication_logs` registra `TOTP successful=1` para `cponce` desde
`172.16.230.5` y `totp_configurations.last_used_at=2026-12-15
23:33:55-04:00` (`user_preferences.second_factor_method=totp`). Los dos fallos
TOTP del 2026-12-13 quedan como historial. La 1FA y el aviso
`requires 2FA, cannot be redirected yet` ya habían sido verificados; el código
se ingresó en `/auth/2fa/one-time-password`. La ruta con policy `two_factor`
(`/admin`) quedó probada en A17 (ver §2.3.2).

Evidencia de enrolamiento (histórica):

```bash
# Debe imprimir un URI otpauth:// (contiene el secreto: solo en pantalla)
docker compose -f docker-compose.authelia.yml exec -T gamea-authelia \
  authelia storage user totp generate cponce \
  --config /config/configuration.yml --issuer 'GAMEA PKI'
```

y la decisión de política se puede consultar sin publicar nada:

```bash
docker compose -f docker-compose.authelia.yml exec -T gamea-authelia \
  authelia access-control check-policy \
  --config /config/configuration.yml \
  --url https://ssl.ca.elalto.gob.bo/admin/ --username cponce
```

Salida esperada: la URL cae en la regla `two_factor` (hoy `default_policy: deny`).

### 2.3.1 Propuesta para verificar forward-auth sin app (A17, **clase C**)

No ejecutar sin autorización. El objetivo es comprobar que el middleware
`authelia@file` intercepta antes del backend y que, una vez autenticado, Traefik
inyecta las cabeceras `Remote-*`.

Requisito previo: `/data/coolify/proxy/dynamic/authelia.yml` instalado (ventana
del 2026-12-13) y respaldo de ese directorio y del compose del portal.

Router temporal (añadir al override de Authelia, **no** al portal):

```yaml
labels:
  - 'traefik.http.routers.pki-test-forward.rule=Host(`ssl.ca.elalto.gob.bo`) && PathPrefix(`/pki-test`)'
  - 'traefik.http.routers.pki-test-forward.entrypoints=https'
  - 'traefik.http.routers.pki-test-forward.priority=450'
  - 'traefik.http.routers.pki-test-forward.middlewares=authelia@file'
  - 'traefik.http.routers.pki-test-forward.service=gamea-authelia'
  - 'traefik.http.routers.pki-test-forward.tls=true'
```

Verificación:

```bash
# Sin sesión: el middleware debe redirigir al login
curl -k -sS -o /dev/null -w '%{http_code} -> %{redirect_url}\n' \
  https://ssl.ca.elalto.gob.bo/pki-test
```

Esperado: `302` hacia `/auth/?rd=...`. Con sesión válida (cookie del navegador)
la petición llega al backend y responde `404`/`200` según el servicio; las
cabeceras `Remote-User`/`Remote-Groups` solo se pueden inspeccionar con una app
que las devuelva, así que esa parte se cierra con la app administrativa real.

Retirada: eliminar el router, `docker compose ... up -d` para recrear el
contenedor sin la etiqueta y confirmar que `/pki-test` deja de existir (`404`).

> **Verificado el 2026-12-14:** mediante `/data/coolify/proxy/dynamic/a17-test.yaml` (`priority: 450`, `middlewares: [authelia@file]`), `https://ssl.ca.elalto.gob.bo/pki-test` sin sesión devolvió `HTTP/2 403` (`content-length: 13`, `default_policy: deny` de Authelia interceptando antes del backend). Tras retirar `a17-test.yaml`, `/pki-test` volvió al portal (`200`) y `/auth/` siguió en `200`. Queda pendiente validar `Remote-User`/`Remote-Groups` cuando exista la app administrativa en `/admin`.

### 2.3.2 Cierre de A17 con backend temporal en `/admin` (clase C)

La regla `access_control` de `configuration.yml` ya declara `^/admin(/.*)?$`
con `policy: two_factor`, así que **no** hace falta editar Authelia ni
reiniciarla. Basta con publicar un backend desechable en `/admin` detrás de
`authelia@file` y comprobar las cabeceras.

Archivos preparados (no ejecutados):

- `auth/test/forwardauth/docker-compose.yml` — `nginx:1.31.11-alpine` fijado por
  tag y digest, sin puertos, solo red `coolify`, router temporal
  `pki-admin-test` con prioridad 300 y middleware `authelia@file`. El
  `nginx.conf` devuelve solo las cuatro cabeceras `Remote-*` (nunca la cookie).
- `auth/scripts/prueba-forwardauth.sh` — solo lectura por defecto; `--apply`
  exige `CONFIRM_FORWARDAUTH=YES`, verifica con `check-policy` que `/admin`
  evalúa `two_factor` y retira el contenedor si el router no redirige;
  `--remove` restaura `/admin` y valida `/auth/`.

Secuencia autorizada:

```bash
cd /root/gamea-pki
sudo git pull --ff-only
sudo bash auth/scripts/prueba-forwardauth.sh              # solo lectura

sudo CONFIRM_FORWARDAUTH=YES bash auth/scripts/prueba-forwardauth.sh --apply
# Abrir https://ssl.ca.elalto.gob.bo/admin con sesión 2FA (cponce + TOTP)
# y anotar Remote-User, Remote-Groups, Remote-Name y Remote-Email.

sudo bash auth/scripts/prueba-forwardauth.sh --remove
# pide confirmar que ya viste las cabeceras; no retirar antes de abrir /admin.
```

Evidencia esperada: `--apply` imprime `/admin sin sesión -> 302/401` (interceptado
por `authelia@file`); el navegador autenticado muestra las cuatro cabeceras;
`--remove` deja `/admin` en el index del portal o `404` y `/auth/` en `200/302`.
No se registran cookies ni secretos.

Riesgo: publica una ruta `/admin` durante la prueba. Está protegida por
`authelia@file` y no expone puertos; el rollback es `--remove` (o
`docker rm -f gamea-pki-authz-echo`). No modifica Authelia, `configuration.yml`,
la CA ni los certificados.

> **Ejecutado el 2026-12-15T03:14Z:** preflight `[ OK ] política /admin/: two_factor`;
> `--apply` desplegó `gamea-pki-authz-echo` y `/admin` sin sesión devolvió `302`
> a `/auth/?rd=https%3A%2F%2Fssl.ca.elalto.gob.bo%2Fadmin&rm=GET`; `--remove`
> retiró el contenedor y `/admin` volvió al portal (`200`). **Pendiente:** abrir
> `/admin` en el navegador con sesión 2FA **antes** de retirar, para capturar
> `Remote-User`, `Remote-Groups`, `Remote-Name` y `Remote-Email`. Sin ese paso
> A17 queda parcial: el `302` prueba la interceptación, no la inyección.
>
> **Actualizado el 2026-12-16T02:29Z:** el panel real (`gamea-pki-admin`, v1 de
> solo lectura) está desplegado detrás de `authelia@file` (`docs/16` §14.5).
> La captura pendiente se obtiene abriendo `https://ssl.ca.elalto.gob.bo/admin/`
> y `https://ssl.ca.elalto.gob.bo/admin/api/me` con la sesión 2FA activa: el
> dashboard y el JSON muestran `Remote-User`, `Remote-Groups`, `Remote-Name` y
> `Remote-Email` tal como los inyecta Traefik. No pegar cookies ni TOTP.
>
> **Verificado el 2026-12-16T02:47Z:** la validación en host
> (`auth/scripts/validar-app-admin.sh`) encontró el backend temporal
> `gamea-pki-authz-echo` aún `running` (router `pki-admin-test` con
> `PathPrefix(`/admin`)`, prioridad 300), que interceptaba `/administrator` y
> `/adminX` con `403` de Authelia. Se retiró con `docker compose -f
> auth/test/forwardauth/docker-compose.yml down` y ambas rutas pasan a `200` del
> portal. Resultado final `OK=25 WARN=1 FAIL=0` (`docs/16` §14.6); el único
> `WARN` es `/data/audit.log` aún sin crear hasta el primer acceso autenticado.
> La captura `Remote-*` con sesión 2FA seguía pendiente en esa fecha (cerrada
> para `Remote-User`/`Remote-Groups` el 2026-12-16T03:33:55Z; ver §2.3.2 y §4).
>
> **Cerrado 2026-12-17T02:39:53Z:** el acceso real del 2026-12-16T03:33:55Z con
> TOTP dejó en `/data/audit.log` `PANEL_VIEW` con `user=cponce`,
> `groups=["pki-admins"]` e IP de estación `172.16.230.5`;
> `authentication_logs` tiene `TOTP successful=1`. Tras el redeploy del panel
> (2026-12-17T02:29Z), `PANEL_VIEW` (02:39:37Z) y `ME_READ` (02:39:53Z)
> registraron además `name` y `email`; `validar-app-admin.sh` dio
> `OK=27 WARN=0 FAIL=0`. **A17 queda verificado para las cuatro cabeceras**
> (`Remote-User`, `Remote-Groups`, `Remote-Name`, `Remote-Email`). WebAuthn no se
> usa (segundo factor TOTP). La corrección del `404` de CRL deshabilitada está en
> `docs/16` §14.7 y el redeploy en `docs/16` §14.8.


## 3. Respaldo y restauración

| ID | Prueba | Comando | Resultado esperado |
|---|---|---|---|
| B1 | Respaldo programado incluye Authelia | `sudo /usr/local/sbin/…` o `systemctl start gamea-pki-backup.service` y luego `gpg -d <archivo>.gpg \| tar -tzf -` | aparecen `authelia/users.yml`, `authelia/db.sqlite3`, `authelia/secrets/*` |
| B2 | Restauración aislada | `cd /root/gamea-pki/auth && sudo bash scripts/prueba-restauracion.sh` | arranca con `Startup complete`, `storage encryption check --verbose` sin errores, TOTP de `cponce` presente y política `two_factor` |
| B3 | Control negativo | incluido en el mismo script (clave de cifrado distinta) | el descifrado falla y el script lo reporta como esperado |

> La copia de `db.sqlite3` se hace en caliente. Desde `scripts/backup.sh` se
> copian también `db.sqlite3-wal` y `db.sqlite3-shm` (sin ellos se pierden las
> transacciones pendientes, como el TOTP recién enrolado) y el script de prueba
> los restaura si están en el archivo. Los respaldos anteriores a este cambio
> pueden no traer el WAL: la prueba lo advierte. Para una copia totalmente
> consistente, detener `gamea-authelia` durante el respaldo (solo afecta `/auth`).
>
> El respaldo del 2026-12-13 03:22Z es anterior a la rotación del TOTP de
> `cponce`; B2c valida que el TOTP del respaldo sobrevive, no que coincida con el
> vigente. Para validar el estado actual usar `--from-live` o un respaldo nuevo.
>
> `authelia storage encryption check` imprime
> `Storage Encryption Key Validation: SUCCESS|FAILURE` y **devuelve 0 en ambos
> casos**. Por eso B2b exige el texto `SUCCESS` y B3 exige `FAILURE`/`UNKNOWN` sin
> `SUCCESS`. B3 ejecuta la CLI en un contenedor de una sola pasada: con la clave
> incorrecta el servidor aborta al arrancar y no queda vivo para `docker exec`
> (lección del 2026-12-14).

## 4. Registro de ejecución

| ID | Fecha (UTC) | Responsable | Resultado | Evidencia |
|---|---|---|---|---|
| A1 | 2026-12-13 | root (consola) | OK — `200`, contenido propio | `curl`; log `apply-authelia-20261213T030321Z.log` |
| A2 | 2026-12-13 | root (consola) | OK — `{"status":"OK"}` | `curl` |
| A3 | 2026-12-13 | root (consola) | OK — `401` `Authentication failed. Check your credentials.` | `curl` a `/auth/api/firstfactor` |
| A4 | 2026-12-16 | operador (navegador) | **OK** — login completo con contraseña + TOTP verificado el 2026-12-16T03:33:55Z; sesión `gamea_session` creada | `authentication_logs` `TOTP successful=1` para `cponce`; `last_used_at` actualizado |
| A5 | 2026-12-14 | operador (navegador) | **OK** — el logout invalida la sesión; al recargar, `/auth/` vuelve a pedir credenciales | confirmación del operador (sin captura) |
| A6 | 2026-12-13 | root (consola) | OK — `401` con mensaje idéntico a A3 (sin enumeración) | `curl` con usuario inexistente |
| A7 | 2026-12-13 | root (consola) | **OK** — 5 fallos → ban `ID 2` (`Expires 00:29:52-04:00`); el 6.º intento queda `banned=1` | `authentication_logs` + fila en `banned_ip` |
| A8 | 2026-12-13 | root (consola) | **OK** — `bans ip list`: `172.16.100.120`, `Source=regulation`, `Reason=Exceeding Maximum Retries` | salida del CLI en la consola |
| A9 | 2026-12-13 | root (consola) | **OK** — `revoke` `SUCCESS` sobre el ban `ID 2`; nuevo ciclo creó `ID 3`, revocado también; listado final `No results` | `bans ip list` + `bans ip revoke` |
| A10 | 2026-12-14 | operador (navegador) | **OK** — tras 15 min sin actividad la sesión expira y `/auth/` pide credenciales | confirmación del operador (sin captura) |
| A11 | 2026-12-14 | operador (navegador) | **OK** — la sesión se cierra al cumplirse 1 h, aun con actividad intermitente | confirmación del operador (sin captura) |
| A12 | 2026-12-14 | root (consola) | **Hallazgo** — con bind mount de archivo único no se dispara `Reloaded successfully` (ni `sed -i` ni `tee` in-place); se adopta recreación controlada del contenedor | `docker logs` sin línea de recarga; §1.1 y §8.1 |
| A13 | 2026-12-13 | root (consola) | OK — sin `HostPort` | `docker inspect` vacío |
| A14 | 2026-12-13 | root (consola) | OK — `200/200/200/404/200` | bucle `curl` a portal, `roots.pem`, health y `:9000/health` |
| A15 | 2026-12-13 | root (consola) | OK — `/auth/` `504` con Authelia detenida; portal y CA sin cambios | `docker stop/start gamea-authelia` |
| A16 | 2026-12-16 | operador (navegador) | **OK** — reto TOTP superado el 2026-12-16T03:33:55Z; `last_used_at` actualizado y dashboard accesible | `authentication_logs` `TOTP successful=1`; `totp_configurations.last_used_at=2026-12-15 23:33:55-04:00` |
| A17 | 2026-12-17 | root (consola) | **OK** — `authelia@file` intercepta `/admin` con `302`; flujo real 2FA dejó `user=cponce`, `name`, `email` y `groups=["pki-admins"]` en `PANEL_VIEW` (02:39:37Z) y `ME_READ` (02:39:53Z) de `/data/audit.log`. `validar-app-admin.sh` `OK=27 WARN=0 FAIL=0` (`name=ok email=ok groups=ok`) | `302` verificado `curl -k`; `check-policy` `two_factor`; `PANEL_VIEW`/`ME_READ`; `validar-app-admin.sh` |
| B1 | 2026-12-13 | root (consola) | OK — el archivo contiene `authelia/` | `gamea-stepca-20261213-032253.tar.gz.gpg` |
| B2 | 2026-12-14 | root (consola) | **OK** — `--from-live`: `Startup complete`, `encryption check` `SUCCESS`, TOTP presente, política `two_factor` | salida `[ OK ]` B2a/B2b/B2c del script |
| B3 | 2026-12-14 | root (consola) | **OK** — con clave distinta `Storage Encryption Key Validation: FAILURE`; producción `running`, sin contenedores temporales | salida `[ OK ]` B3 del script |

> 2026-12-13: al intentar enrolar `cponce` el CLI respondió
> `cponce already has a TOTP configuration`. El origen de ese TOTP es anterior a
> esta sesión de trabajo (base creada el 2026-12-13 02:06Z). No había riesgo de
> bloqueo porque todavía no existe ninguna ruta con `two_factor`; se regeneró con
> `scripts/enrolar-totp.sh cponce --force`.
>
> **Incidente de manejo de secreto (mismo día):** el URI `otpauth://` del
> enrolamiento se pegó en un canal de chat. El secreto se considera
> **comprometido** y debe rotarse con `--force` antes de cerrar la sesión
> presencial. Medidas aplicadas: el script ahora emite el URI solo en `/dev/tty`
> (no se puede capturar con `| tee` ni con `> archivo`), advierte sobre no
> pegarlo y aborta si no hay terminal interactiva. No se registra el valor en
> este documento.
>
> **Fallo de TOTP en el primer login (2026-12-13 04:02-04:03Z):** tras una 1FA
> correcta desde `172.16.230.5`, dos códigos TOTP fueron rechazados
> (`auth_type=TOTP`, `successful=0`). Causas probables, en orden: (1) la app
> conserva el secreto de una generación anterior al `--force`, (2) deriva de
> reloj en el teléfono o en el servidor. Antes de reintentar: verificar
> `timedatectl` (`NTPSynchronized=yes`) y volver a enrolar escaneando el URI
> vigente. Los fallos de TOTP no alimentan la regulación (solo cuenta `1FA`).
>
> **Corrección 2026-12-16:** la afirmación anterior de que el login completo
> (contraseña + TOTP) había funcionado no está respaldada por la base viva:
> `totp_configurations.last_used_at` es `NULL`, `totp_history` está vacía y
> `authentication_logs` no tiene ningún `auth_type='TOTP' AND successful=1`.
> La credencial vigente se creó el 2026-12-13 00:16:43-04:00; el operador debe
> completar el código TOTP que muestra la app en `/auth/2fa/one-time-password`.
> Si el autenticador conserva una generación anterior, hay que reenrolar/rotar
> con autorización (clase C) y sin pegar el secreto. La página
> `/auth/settings/two-factor-authentication` solo gestiona dispositivos, no
> completa el segundo factor. Authelia no emite códigos de recuperación: la
> recuperación de un dispositivo perdido es `storage user totp delete` desde el
> servidor.

## 5. Criterios de aceptación

- A1–A15 y B1–B3 en verde antes de considerar cerrada la etapa de Authelia.
- A16/A17 en verde **antes** de exponer cualquier función administrativa.
- Cualquier desviación se documenta con salida real (sin secretos) y se corrige
  antes de avanzar de fase.
- Break-glass registrado (fecha, motivo, quién) si se usa en producción.

## 6. Referencias

- `docs/16-auth-mfa.md` — diseño, configuración y registro de despliegue.
- `auth/README.md` — operación, secretos, rollback.
- `auth/scripts/ventana-authelia.sh` — ventana y validaciones automáticas.
- `auth/scripts/enrolar-totp.sh` — enrolamiento de segundo factor.
- `auth/scripts/prueba-restauracion.sh` — restauración aislada (B2) y control negativo (B3).
- `auth/scripts/prueba-forwardauth.sh` — A17: backend temporal en `/admin` y cabeceras `Remote-*` (clase C).
- `auth/test/forwardauth/docker-compose.yml` — nginx desechable para A17.
- CLI oficial: `authelia storage user totp generate`, `authelia storage bans ip`,
  `authelia access-control check-policy`.

## 7. Mantenimiento y limpieza (**clase D**)

Durante la puesta en marcha quedaron restos que no son necesarios para operar:
copias de seguridad puntuales de `authelia/` anteriores a la inclusión en el
respaldo general y registros `apply-*.log` de ventanas fallidas. Su borrado es
**clase D**: requiere autorización expresa, listado previo y verificación de que
existe un respaldo vigente que ya incluya Authelia (B1).

Regla previa: no se borra nada hasta confirmar que el respaldo más reciente
contiene `authelia/users.yml`, `authelia/db.sqlite3` y `authelia/secrets/`.

```bash
# 1) Inventario (solo lectura)
sudo ls -lh /var/backups/gamea-pki/
sudo ls -lh /var/backups/gamea-pki/authelia-* 2>/dev/null
sudo ls -lh /var/backups/gamea-pki/apply-*.log 2>/dev/null

# 2) Confirmar que el respaldo general más reciente incluye Authelia (B1)
ULTIMO="$(sudo ls -t /var/backups/gamea-pki/gamea-stepca-*.tar.gz.gpg | head -n1)"
sudo gpg --batch --quiet --passphrase-file /root/.config/gamea-pki/backup.pass \
  -d "${ULTIMO}" | tar -tzf - | grep -E '^authelia/(users\.yml|db\.sqlite3|secrets/)'
```

Solo si el paso 2 muestra los tres elementos, el responsable autoriza el
borrado concreto (lista exacta, no comodines) y se ejecuta:

```bash
# 3) Borrado autorizado con el helper (rutas explícitas, sin comodines)
cd /root/gamea-pki
sudo CONFIRM_CLEANUP=YES bash auth/scripts/limpiar-restos.sh --apply \
  /var/backups/gamea-pki/authelia-20261213T020624Z \
  /var/backups/gamea-pki/authelia-20261213T021447Z \
  /var/backups/gamea-pki/authelia-20261213T024732Z \
  /var/backups/gamea-pki/authelia-20261213T030324Z \
  /var/backups/gamea-pki/apply-authelia-20261213T024730Z.log \
  /var/backups/gamea-pki/apply-authelia-20261213T030321Z.log
```

**Ejecutado el 2026-12-17 (antes de 02:46Z):** el helper reverificó el respaldo
`gamea-stepca-20261216-033654.tar.gz.gpg` (checksum y contenido `authelia/`) y
borró los 4 directorios y 2 logs autorizados; los respaldos generales no se
tocaron. El helper admite archivos `authelia-*`/`apply-*.log` y directorios
`authelia-*` con las mismas salvaguardas (sin symlinks, rutas explícitas,
`CONFIRM_CLEANUP=YES`).

Reversión: no aplica (borrado definitivo); por eso el paso 1 y 2 son
obligatorios y el respaldo general no se toca en ningún caso.

## 8. Próximos pasos operativos

| Orden | Acción | Estado | Evidencia |
|---|---|---|---|
| 1 | A5, A10, A11 (logout y expiraciones) | hecho 2026-12-14 | §4 |
| 2 | B2/B3 (`prueba-restauracion.sh --from-live`) | hecho 2026-12-14 (`be48a4f`) | §4 |
| 3 | A12 (cambio de `users.yml`) | hecho 2026-12-14; procedimiento de recreación | §8.1 |
| 4 | Ventana de kernel (`6.8.0-41` → `6.8.0-155`) | hecha 2026-12-15T02:55Z | `docs/18-ventana-kernel.md` (`FAIL=0 WARN=0`) |
| 5 | A17: Middleware `authelia@file` instalado y probado | hecho 2026-12-15 | `curl /admin/` → `302` a login; middleware recargado en `coolify-proxy` |
| 6 | App administrativa v1 de solo lectura corregida (`auth/app-admin/`) | hecha 2026-12-15 (clase B) | RBAC, auditoría, sin secretos; auditoría de hallazgos en `docs/16` §14.4 |
| 7 | Desplegar app administrativa | hecho 2026-12-16T02:29Z (clase C) | `healthy`, `readyz` 200 contra la CA, `/admin/` sin sesión `302` (`docs/16` §14.5) |
| 8 | Captura `Remote-*` con sesión 2FA | **Hecho 2026-12-17T02:39:53Z.** Tras el redeploy del panel (02:29Z), `PANEL_VIEW` y `ME_READ` registraron `user`, `name`, `email` y `groups`; `validar-app-admin.sh` `OK=27 WARN=0 FAIL=0` (`name=ok email=ok groups=ok`) | §2.3.2; `docs/16` §14.8 |
| 9 | Limpieza de restos `authelia-*` y `apply-*.log` | **Hecho 2026-12-17 (antes de 02:46Z).** Respaldo `gamea-stepca-20261216-033654.tar.gz.gpg` reverificado y borrado con `limpiar-restos.sh --apply` de los 4 directorios `authelia-20261213T*` y 2 logs `apply-authelia-20261213T*.log`; respaldos generales intactos | §7; `docs/20-pendientes.md` |

La limpieza fue clase D (borrado irreversible) y no modificó la CA ni los
certificados ya emitidos. La app administrativa requiere ventana y aprobación
expresa por su impacto en la autenticación y la exposición de rutas.

### 8.1 A12: cambio de `users.yml` con recreación controlada

Hallazgo del 2026-12-14: con `./users.yml:/config/users.yml` (bind mount de
archivo único) `fsnotify` no detecta cambios ni con `sed -i` (nuevo inodo) ni con
`tee` in-place. Authelia solo recarga cuando el archivo está dentro de un
directorio montado; cambiar el mount es una mejora **clase C** para otra ventana.

Mientras tanto, el procedimiento es editar, validar el YAML y recrear el
contenedor. Recrear interrumpe `/auth` unos segundos; el portal, `/roots.pem`,
`/health` y `:9000` no dependen de Authelia. No toca la CA ni los certificados.

```bash
cd /root/gamea-pki/auth
TS=$(date -u +%Y%m%dT%H%M%SZ)
BK="/var/backups/gamea-pki/users.yml.a12-${TS}"
sudo install -d -m 700 /var/backups/gamea-pki
sudo cp -a users.yml "${BK}"
sudo test -s "${BK}" || { echo 'respaldo inválido'; exit 1; }

# Cambio inocuo in-place (conserva permisos) y validación antes de recrear.
sudo sed "s/^\( *displayname: *\).*/\1'A12 $(date -u +%H:%M)'/" "${BK}" \
  | sudo tee users.yml >/dev/null
sudo python3 -c 'import yaml; yaml.safe_load(open("users.yml"))' \
  || { echo 'YAML inválido: restaurando'; sudo tee users.yml < "${BK}" >/dev/null; exit 1; }

sudo docker inspect -f '{{.State.StartedAt}}' gamea-authelia   # anotar
sudo docker compose -f docker-compose.authelia.yml \
  -f docker-compose.authelia.traefik.yml up -d --force-recreate gamea-authelia
sudo docker inspect -f '{{.State.StartedAt}}' gamea-authelia   # debe cambiar
curl -k -sS -o /dev/null -w '%{http_code}\n' https://ssl.ca.elalto.gob.bo/auth/
```

Validar el login (el nombre visible cambia en el portal) y revertir:

```bash
cd /root/gamea-pki/auth
BK="$(ls -t /var/backups/gamea-pki/users.yml.a12-* 2>/dev/null | head -n1)"
sudo test -s "${BK}" || { echo 'falta el respaldo A12'; exit 1; }
sudo tee users.yml < "${BK}" >/dev/null
sudo python3 -c 'import yaml; yaml.safe_load(open("users.yml"))'
sudo docker compose -f docker-compose.authelia.yml \
  -f docker-compose.authelia.traefik.yml up -d --force-recreate gamea-authelia
curl -k -sS -o /dev/null -w '%{http_code}\n' https://ssl.ca.elalto.gob.bo/auth/
```

Registrar: hora, `StartedAt` antes/después, código de `/auth/` y login correcto.
Si el YAML falla o Authelia no arranca, restaurar `${BK}` y recrear; el volumen
`authelia_data` no se toca. La reversión completa es restaurar `${BK}` y recrear
de nuevo (ya incluido en el bloque anterior).
