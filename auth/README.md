# Authelia para rutas administrativas (scaffold)

> **Estado: `/auth` desplegado (2026-12-13) y `/admin` publicado con Authelia (2026-12-16).** El panel administrativo v1 de solo lectura (`auth/app-admin/`) está detrás de `authelia@file`; no emite, renueva ni revoca certificados y no modifica la CA. Empezar a Authelia con el override de Traefik fue un cambio **clase C** con ventana, respaldo y autorización expresa (ver §5.4); el despliegue del panel se registra en `docs/16` §14.5–14.7.

Diseño y criterios: [`docs/16-auth-mfa.md`](../docs/16-auth-mfa.md). Matriz de pruebas: [`docs/17-pruebas-authelia.md`](../docs/17-pruebas-authelia.md).

## 1. Alcance

- Authelia separado del compose de la CA, sin puertos publicados; solo Traefik lo alcanza por la red `coolify`.
- ForwardAuth **solo** para `/admin`. El portal público (`/`, `/roots.pem`, `/health`) y el API `:9000` no pasan por Authelia.
- Identidad local en archivo + TOTP/WebAuthn. LDAP/AD queda para una segunda etapa, cuando exista decisión y cuenta de servicio.
- Sin SMTP: notificaciones a archivo y reset presencial. No se promete auto-reset por correo.
- La app administrativa v1 (solo lectura, RBAC y auditoría) vive en `auth/app-admin/` y se despliega aparte con `scripts/desplegar-app-admin.sh`; este scaffold cubre el gate de autenticación y el portal `/auth`.

## 2. Archivos

| Archivo | Uso |
|---|---|
| `configuration.yml.template` | Configuración de Authelia sin secretos. Copiar a `configuration.yml` (ignorado). |
| `users.yml.example` | Usuarios de ejemplo. Copiar a `users.yml` (ignorado) y reemplazar el hash. |
| `.env.example` | Imagen fijada y rutas de secretos. Copiar a `.env` (ignorado). |
| `scripts/generar-secretos.sh` | Genera `jwt_secret`, `session_secret` y `storage_encryption_key` en `secrets/`. |
| `docker-compose.authelia.yml` | Servicio aislado, sin router y sin puertos publicados. |
| `docker-compose.authelia.traefik.yml` | Override que activa únicamente `/auth`; usar solo en ventana. |
| `traefik/dynamic-authelia.example.yml` | Middleware ForwardAuth `authelia@file`. |
| `traefik/routers-labels.example.yml` | Routers y prioridades de referencia (portal, `/auth`, `/admin`). |

Los archivos `configuration.yml`, `users.yml`, `.env`, `secrets/` y `data/` están en `.gitignore`. No commitear secretos, hashes reales ni la base SQLite.

## 3. Prerrequisitos y decisiones

Antes de una ventana de despliegue:

- NTP sincronizado en el servidor (TOTP depende de la hora).
- Decidir identidad: local (este scaffold) o LDAP/AD (requiere dominio, base DN, filtro, cuenta de servicio y TLS).
- Decidir SMTP; sin él, reset y notificaciones son manuales.
- Lista nominal de administradores y grupos (`pki-admins`, `pki-auditores`, etc.); el RBAC real lo aplica la app administrativa.
- Respaldo verificado de `/data/coolify/proxy/dynamic/`, del compose del portal y de la CA.
- Imagen de Authelia fijada por tag exacto o digest; no usar `latest`.
- Rollback probado: retirar el router/middleware de `/admin` o detener Authelia no debe afectar `/`, `/roots.pem`, `/health` ni `:9000`.

## 4. Preparación local (sin activar Traefik)

Ejecutar desde `auth/`:

```bash
cp .env.example .env
cp configuration.yml.template configuration.yml
cp users.yml.example users.yml
bash scripts/generar-secretos.sh
```

Editar `.env` y fijar `AUTHELIA_IMAGE` con una versión verificada. No cambiar las rutas `/secrets/...` salvo que se ajuste también el compose.

### 4.1 Generar los secretos en Windows

Si no hay WSL/openssl, generar los tres archivos con aleatoriedad criptográfica y copiarlos luego al servidor con permisos `0600`:

```powershell
$dir = Join-Path (Get-Location) "secrets"
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
foreach ($name in @("jwt_secret","session_secret","storage_encryption_key")) {
  $path = Join-Path $dir $name
  if (Test-Path $path) { Write-Host "Ya existe: $path"; continue }
  $bytes = New-Object byte[] 48
  $rng.GetBytes($bytes)
  [Convert]::ToBase64String($bytes) | Set-Content -NoNewline -Path $path
}
$rng.Dispose()
```

En Linux, verificar `chmod 600 secrets/*` y propietario root o la cuenta que ejecuta Docker. No imprimir valores ni subirlos al repositorio.

### 4.2 Hash de contraseña y usuarios

Generar el hash con la misma imagen fijada (pide contraseña y confirmación):

```bash
docker compose -f docker-compose.authelia.yml run --rm -it gamea-authelia \
  authelia crypto hash generate argon2
```

Reemplazar en `users.yml`:

- `nombre.apellido` por el usuario nominal.
- `<hash-argon2id-generado-localmente>` por el hash completo.
- `displayname`, `email` y `groups` por los datos reales.

No se declara TOTP en `users.yml`: el segundo factor se registra desde el portal de Authelia en el enrolamiento presencial. Authelia guarda el dispositivo en su base; los códigos de recuperación se entregan una vez y offline.

### 4.3 Validar sintaxis sin desplegar

```bash
docker compose -f docker-compose.authelia.yml config
docker compose -f docker-compose.authelia.yml \
  -f docker-compose.authelia.traefik.yml config

docker compose -f docker-compose.authelia.yml run --rm gamea-authelia \
  authelia config validate --config /config/configuration.yml
```

El primer comando no crea contenedores. El `run` de validación tampoco publica puertos ni activa routers; solo ejecuta el CLI dentro de la imagen.

### 4.4 Errores frecuentes con el hash Argon2id

`scripts/ventana-authelia.sh` aborta con `users.yml: password no es un Argon2id completo (...)`. El mensaje muestra solo los primeros 14 caracteres del valor; interpretación:

| Prefijo mostrado | Causa |
|---|---|
| `'<$argon2id$v=1…'` | Residuo de la plantilla: sobra el `<` antes del hash. |
| `'Digest: $argon…'` | Se copió la etiqueta `Digest: ` de la salida del comando. |
| `'$argon2id$v=19…'` (corto) | El hash quedó partido en dos líneas por el editor. |
| vacío / `''` | La línea `password:` quedó sin valor o con comillas desbalanceadas. |

No editar `users.yml` con nano/vi después de pegar el hash: el ajuste de línea, las comillas y el guardado con CRLF rompen el valor. **Tampoco pegar bloques de comandos dentro del archivo**: un `cat > … <<'EOF'` pegado en el editor deja el YAML inválido (Authelia lo reporta como `mapping values are not allowed in this context` en la línea de `users:`). Escribir la línea desde la terminal:

```bash
# Respaldo fuera del repositorio: un users.yml.bak.* dentro de auth/
# deja el repo sucio y el script aborta por cambios locales.
sudo mkdir -p /root/backups-auth
sudo cp -a users.yml "/root/backups-auth/users.yml.$(date -u +%Y%m%dT%H%M%SZ)"
```

```bash
cd /root/gamea-pki/auth
umask 077

# 1) Generar el digest. Copiar SOLO desde $argon2id$ hasta el final (sin "Digest: ").
docker compose -f docker-compose.authelia.yml run --rm -it gamea-authelia \
  authelia crypto hash generate argon2

# 2) Pegarlo sin historial ni editor y sustituir la única línea password:.
read -rsp 'Digest: ' DIGEST; echo
DIGEST="$DIGEST" python3 - <<'PY'
import os, re, sys
d = os.environ.get('DIGEST', '').strip()
if not re.fullmatch(r'\$argon2id\$v=\d+\$m=\d+,t=\d+,p=\d+\$[A-Za-z0-9+/]+\$[A-Za-z0-9+/]+', d):
    sys.exit('Digest invalido: debe empezar en $argon2id$ y caber en una sola linea')
p = 'users.yml'
t = open(p, encoding='utf-8').read()
pat = re.compile(r'(?m)^([ \t]*password:)[ \t]*.*$')
if len(pat.findall(t)) != 1:
    sys.exit('users.yml debe tener una sola linea password:')
t = pat.sub(lambda m: m.group(1) + " '" + d + "'", t)
open(p, 'w', encoding='utf-8').write(t)
print('password: actualizado')
PY
unset DIGEST
chmod 600 users.yml

# 3) Volver a validar en modo lectura.
sudo bash scripts/ventana-authelia.sh
```

## 5. Ventana de activación (requiere autorización)

> Esta sección cambia producción. No ejecutarla sin plan, respaldo y aprobación.

### 5.0 Vía automatizada (recomendada)

`scripts/ventana-authelia.sh` reduce la activación de `/auth` a un dry-run y una aplicación con rollback. **No crea usuarios, secretos ni la app `/admin`**; exige que la ventana P0 (firewall) ya esté aplicada.

```bash
cd /root/gamea-pki/auth

# Solo lectura: valida firewall, NTP, configuración, usuarios, secretos, imagen
sudo bash scripts/ventana-authelia.sh

# Activar /auth
sudo bash scripts/ventana-authelia.sh --apply
```

Qué valida antes de tocar Traefik:

- Repo en `main`, limpio; firewall `GAMEA-PKI` activo con `DROP`; NTP sincronizado.
- `configuration.yml` con `server.address: tcp://:9091/auth` y `default_policy: deny`.
- `users.yml` con hash Argon2id real (no el placeholder) y permisos sin lectura para otros.
- Los tres secretos con permisos `0400/0600`; imagen fijada (no `:latest`).
- `/auth/` y `/admin/` aún sin router propio: el portal puede devolver su index (`200`) o `404`; si ya hay contenido distinto, aborta. Portal/CA sanos; red Docker `coolify`.
- `docker compose config` y `authelia config validate` en contenedor efímero.

Luego respalda en `/var/backups/gamea-pki/authelia-<fecha>/` (configuración, usuarios, secretos y dinámico), instala `authelia.yml`, levanta el compose base + override y valida que `/auth/` sea Authelia (cuerpo distinto al index del portal), `/auth/api/health`, portal, `/1.0/health`, `:9000/health`, que `/admin/` siga en el portal o `404` y que no haya puertos publicados. Si algo falla, baja el compose, restaura el dinámico y **conserva** el volumen `authelia_data`.

Rollback generado:

```bash
sudo bash /var/backups/gamea-pki/authelia-<fecha>/rollback.sh
```

El script asume la decisión ya documentada: **identidad local + notifier filesystem**. Si se decide LDAP/AD o SMTP, ajustar `configuration.yml` antes de la ventana y repetir la validación.

### 5.1 Respaldar configuración dinámica

```bash
sudo install -d -m 0750 /var/backups/gamea-pki
sudo cp /data/coolify/proxy/dynamic/custom-certificates.yaml \
  /var/backups/gamea-pki/custom-certificates-$(date +%F).yaml
if [ -f /data/coolify/proxy/dynamic/authelia.yml ]; then
  sudo cp /data/coolify/proxy/dynamic/authelia.yml \
    /var/backups/gamea-pki/authelia-$(date +%F).yml
fi
```

### 5.2 Instalar el middleware y activar `/auth`

```bash
# Desde auth/
sudo install -m 0644 traefik/dynamic-authelia.example.yml \
  /data/coolify/proxy/dynamic/authelia.yml

docker compose -f docker-compose.authelia.yml \
  -f docker-compose.authelia.traefik.yml up -d
```

El override solo agrega el router `/auth` (prioridad 400). No agrega `/admin` ni toca el router del portal (prioridad 200).

### 5.3 Verificar

```bash
docker compose -f docker-compose.authelia.yml \
  -f docker-compose.authelia.traefik.yml ps
docker logs --tail=50 gamea-authelia

curl -k -sS -o /dev/null -w '%{http_code}\n' https://ssl.ca.elalto.gob.bo/auth/
curl -k -I https://ssl.ca.elalto.gob.bo/
curl -k -I https://ssl.ca.elalto.gob.bo/roots.pem
curl -k -I https://ssl.ca.elalto.gob.bo/health
curl -k -I https://ssl.ca.elalto.gob.bo/1.0/health
curl -k -I https://ssl.ca.elalto.gob.bo:9000/health
```

Esperado: `/auth/` responde el portal de login de Authelia (cuerpo distinto al index del portal); `/`, `/roots.pem` y `/health` siguen en `200` sin login; `/1.0/health` sigue en `404`; `:9000/health` sigue en `200`. `/admin/` puede seguir devolviendo el index del portal (`200`) o `404`: todavía no hay app administrativa. No probar `/admin` como si el forward-auth existiera.

### 5.4 Resultado de la ventana (2026-12-13)

Ejecutada con `--apply`, `exit=0`, commit `6e76ef1`:

| Validación | Resultado |
|---|---|
| `users.yml` (hash + YAML) | `[OK]` (preflight PyYAML) |
| `config validate` | `Configuration parsed and loaded successfully` |
| Contenedor | `running`, sin `HostPort`, en la red `coolify` |
| `/auth/` | `200`, contenido propio (distinto del index del portal) |
| `/auth/api/health` | `200`, contenido propio |
| `/`, `/roots.pem`, `/health` | `200`, `200`, `200` sin login |
| `/1.0/health` | `404` (sin cambios) |
| `:9000/health` | `200` |
| `/admin/` | sigue sirviendo el index del portal (sin router admin) |

- Respaldo y rollback: `/var/backups/gamea-pki/authelia-20261213T030324Z/`.
- Salida completa: `/var/backups/gamea-pki/apply-authelia-20261213T030321Z.log` (modo `600`).
- Usuario habilitado: `cponce` (`pki-admins`); **sin segundo factor enrolado todavía**.
- `chown: /config/configuration.yml: Read-only file system` en el log es ruido esperado del entrypoint por el montaje `:ro`; no impide el arranque.

Estado posterior (2026-12-16): TOTP de `cponce` enrolado y login 2FA verificado; logout, expiraciones, fuerza bruta y break-glass en verde; panel v1 desplegado y validado en host (`docs/16` §14.5–14.7, `docs/17` §4). La matriz con comandos y evidencia está en `docs/17-pruebas-authelia.md`; el enrolamiento de nuevas cuentas se hace con `scripts/enrolar-totp.sh <usuario>`.

## 6. Rollback

```bash
docker compose -f docker-compose.authelia.yml \
  -f docker-compose.authelia.traefik.yml down
sudo rm -f /data/coolify/proxy/dynamic/authelia.yml
```

- No usar `down -v`: conserva el volumen `authelia_data` y la base.
- Al detener Authelia, el portal público y `:9000` no se tocan.
- Si Traefik queda con un router residual, reiniciar el proxy solo en ventana y con respaldo.
- Restaurar `/data/coolify/proxy/dynamic/` desde `/var/backups/gamea-pki/` si algo más cambió.
- Verificar de nuevo `/`, `/roots.pem`, `/health`, `/1.0/health` y `:9000/health`.

## 7. Seguridad y operación

- **Sin puertos publicados:** no agregar `ports:`; Traefik llega por `coolify`.
- **Secretos por archivo:** `AUTHELIA_*_FILE`; no usar `${...}` en el YAML. Sin `storage.encryption_key` no se puede descifrar la base.
- **`users.yml` escribible:** Authelia puede reescribirlo en un reset de contraseña; respaldarlo y no versionarlo.
- **`trustForwardHeader`:** solo si Traefik es el único borde. Si hay otro proxy, desactivarlo y configurar IPs de confianza.
- **NTP:** una deriva invalida TOTP.
- **URI de enrolamiento TOTP:** es equivalente a la contraseña del segundo factor. El script `scripts/enrolar-totp.sh` lo emite solo en `/dev/tty`; no pegarlo en chat, tickets ni capturas. Si se filtra, rotar de inmediato con `--force`.
- **Sin SMTP:** `notifier.filesystem`; revisar `/data/notifications.txt` y hacer reset presencial.
- **Break-glass:** SSH/consola al servidor; retirar temporalmente el middleware del router admin o detener Authelia. El portal y `9000` no dependen de Authelia. Registrar el uso.
- **Respaldo:** volumen `authelia_data`, `users.yml`, configuración y los tres secretos; probar restauración. Sin los secretos, la base no sirve. La SQLite se copia junto con `-wal` y `-shm`; si faltan, se pierde el último estado (p. ej. un TOTP recién enrolado).
- **Restauración:** `scripts/prueba-restauracion.sh` levanta una copia aislada (sin red ni puertos) desde el respaldo cifrado y valida descifrado, TOTP y política; incluye control negativo con clave distinta.
- **Limpieza de restos:** las copias puntuales `authelia-*` y los `apply-*.log` anteriores al respaldo general son **clase D**; el procedimiento con verificación previa está en `docs/17-pruebas-authelia.md` §7 y el helper seguro es `scripts/limpiar-restos.sh` (inventario y verificación de respaldo por defecto; `--apply` exige `CONFIRM_CLEANUP=YES` y rutas explícitas). No borrar sin autorización expresa.
- **Actualizaciones:** imagen fijada; cambiar tag/digest en ventana, validar y tener rollback.
- **RBAC:** Authelia autentica y aplica MFA; la autorización fina (lectura/emisión/revocación) y la auditoría de acciones son responsabilidad de la app administrativa.

## 8. Pendientes antes de abrir el gate P0

- [x] Ventana automatizada de `/auth` preparada (`scripts/ventana-authelia.sh`) y **ejecutada el 2026-12-13** (§5.4).
- [x] A1–A11, A13–A16 en verde; A15 (break-glass) verificado sin impacto en portal ni CA (`docs/17-pruebas-authelia.md` §1.1).
- [x] A5 (logout), A10 (inactividad) y A11 (expiración absoluta), 2026-12-14. A12: sin recarga en caliente por el mount actual; el cambio de `users.yml` se aplica recreando el contenedor (`docs/17-pruebas-authelia.md` §8.1).
- [x] B2/B3: `scripts/prueba-restauracion.sh --from-live` en verde el 2026-12-14 (arranque, descifrado, TOTP, política y control negativo).
- [ ] Decidir LDAP/AD o mantener identidad local.
- [ ] Confirmar SMTP o aceptar reset manual.
- [x] App administrativa v1 de solo lectura con RBAC, auditoría y TLS verificado hacia la CA (`auth/app-admin/`, corregida 2026-12-15; sin token ni clave en el contenedor; `docs/16` §14.4).
- [x] Desplegar la app administrativa en ventana y validar forward-auth real en `/admin` (2026-12-16T02:29Z; `302` sin sesión, `readyz` 200, validación en host `OK=26 WARN=0 FAIL=0`; `docs/16` §14.5–14.7).
- [ ] Enrolar cuentas nominales con TOTP/WebAuthn y entregar recuperación offline. **Parcial:** `cponce` con TOTP y login 2FA verificado el 2026-12-16T03:33:55Z; faltan más cuentas nominales. Authelia 4.39 no emite códigos de recuperación: la recuperación es `storage user totp delete` desde el servidor (documentado en `docs/16` §14.2).
- [ ] Probar baja de usuario, expiración de sesión, fuerza bruta y break-glass. **Parcial:** expiración (A10/A11), fuerza bruta (A7–A9) y break-glass (A15) en verde; falta probar la baja/revocación de un usuario.
- [x] Procedimiento de respaldo/restauración de Authelia documentado (`docs/17-pruebas-authelia.md` §3) y probado con `scripts/prueba-restauracion.sh --from-live` (B2/B3, 2026-12-14).
- [ ] Aprobación expresa para publicar la primera función administrativa. **Parcial:** el panel v1 de solo lectura se desplegó en ventana autorizada (`docs/16` §14.5–14.7); emitir/renovar/revocar sigue fuera de alcance y requiere decisión y provisioner dedicado (clase C).
