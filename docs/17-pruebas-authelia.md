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
| A12 | Recarga de `users.yml` | editar `users.yml` (p. ej. `displayname`) y guardar | Authelia recarga (`Watching file for changes`); sin reinicio |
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

### 2.3 Diagnóstico de la regulación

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

### 2.2 Reto de segundo factor

| ID | Prueba | Alcance |
|---|---|---|
| A16 | Reto TOTP | **Ejecutable hoy en `/auth`**: con un dispositivo enrolado el portal pide el código; la ruta con policy `two_factor` (`/admin`) sigue pendiente |

**Verificado el 2026-12-13:** el login completo del portal (contraseña + TOTP)
funciona; la política `two_factor` se aplica a `/admin` pero esa ruta aún no
está publicada, así que la prueba de forward-auth queda para A17.
| A17 | WebAuthn y forward-auth (`Remote-User`, `Remote-Groups`) | requiere la app administrativa detrás del middleware `authelia@file` |

Mientras A16/A17 esperan, la evidencia de enrolamiento es:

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

## 3. Respaldo y restauración

| ID | Prueba | Comando | Resultado esperado |
|---|---|---|---|
| B1 | Respaldo programado incluye Authelia | `sudo /usr/local/sbin/…` o `systemctl start gamea-pki-backup.service` y luego `gpg -d <archivo>.gpg \| tar -tzf -` | aparecen `authelia/users.yml`, `authelia/db.sqlite3`, `authelia/secrets/*` |
| B2 | Restauración aislada | `cd /root/gamea-pki/auth && sudo bash scripts/prueba-restauracion.sh` | arranca con `Startup complete`, `storage encryption check --verbose` sin errores, TOTP de `cponce` presente y política `two_factor` |
| B3 | Control negativo | incluido en el mismo script (clave de cifrado distinta) | el descifrado falla y el script lo reporta como esperado |

> La copia de `db.sqlite3` se hace en caliente. Para una copia consistente,
> detener `gamea-authelia` durante el respaldo (solo afecta `/auth`).

## 4. Registro de ejecución

| ID | Fecha (UTC) | Responsable | Resultado | Evidencia |
|---|---|---|---|---|
| A1 | 2026-12-13 | root (consola) | OK — `200`, contenido propio | `curl`; log `apply-authelia-20261213T030321Z.log` |
| A2 | 2026-12-13 | root (consola) | OK — `{"status":"OK"}` | `curl` |
| A3 | 2026-12-13 | root (consola) | OK — `401` `Authentication failed. Check your credentials.` | `curl` a `/auth/api/firstfactor` |
| A4 | 2026-12-13 | operador (navegador) | **OK** — login completo: contraseña + TOTP aceptado | `authentication_logs` (`1FA` y `TOTP` con `successful=1`) |
| A5 | | | | |
| A6 | 2026-12-13 | root (consola) | OK — `401` con mensaje idéntico a A3 (sin enumeración) | `curl` con usuario inexistente |
| A7 | 2026-12-13 | root (consola) | **OK** — 5 fallos → ban `ID 2` (`Expires 00:29:52-04:00`); el 6.º intento queda `banned=1` | `authentication_logs` + fila en `banned_ip` |
| A8 | 2026-12-13 | root (consola) | **OK** — `bans ip list`: `172.16.100.120`, `Source=regulation`, `Reason=Exceeding Maximum Retries` | salida del CLI en la consola |
| A9 | 2026-12-13 | root (consola) | **OK** — `revoke` `SUCCESS` sobre el ban `ID 2`; nuevo ciclo creó `ID 3`, revocado también; listado final `No results` | `bans ip list` + `bans ip revoke` |
| A10 | | | | |
| A11 | | | | |
| A12 | | | | |
| A13 | 2026-12-13 | root (consola) | OK — sin `HostPort` | `docker inspect` vacío |
| A14 | 2026-12-13 | root (consola) | OK — `200/200/200/404/200` | bucle `curl` a portal, `roots.pem`, health y `:9000/health` |
| A15 | 2026-12-13 | root (consola) | OK — `/auth/` `504` con Authelia detenida; portal y CA sin cambios | `docker stop/start gamea-authelia` |
| A16 | 2026-12-13 | operador (navegador) | **OK (portal)** — el reto TOTP se exige y se acepta; `/admin` con forward-auth queda en A17 | login completo + política `two_factor` verificada |
| A17 | | | | |
| B1 | 2026-12-13 | root (consola) | OK — el archivo contiene `authelia/` | `gamea-stepca-20261213-032253.tar.gz.gpg` |
| B2 | | | | |
| B3 | | | | |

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
> **Resuelto el 2026-12-13:** el reloj del host y del contenedor estaba en UTC y
> sincronizado, así que la causa era el secreto anterior en la app. Tras reenrolar
> con `--force` y escanear el secreto vigente, el login completo (contraseña +
> TOTP) funcionó. Authelia no emite códigos de recuperación: la recuperación de un
> dispositivo perdido es `storage user totp delete` desde el servidor.

## 5. Criterios de aceptación

- A1–A15 y B1 en verde antes de considerar cerrada la etapa de Authelia.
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
- CLI oficial: `authelia storage user totp generate`, `authelia storage bans ip`,
  `authelia access-control check-policy`.
