# 16. Autenticación y MFA para funciones administrativas

> Documento de diseño y registro de despliegue. **Estado 2026-12-16:** `/auth` y el panel v1 de solo lectura en `/admin` están desplegados detrás de Authelia con MFA; no hay emisión, renovación ni revocación desde el panel. Su objetivo original fue cerrar el gate P0 antes de agregar inventario, emisión, revocación o cualquier función de gestión; las funciones de escritura siguen fuera de alcance.

## 1. Decisión y alcance

La autenticación con MFA aplica a **funciones administrativas y de gestión**, no a todo el portal ni al API máquina-máquina de la CA.

| Superficie | Acceso | Control |
|---|---|---|
| `http://ssl.ca.elalto.gob.bo/` | Bootstrap interno | Público en la red interna; sin login; verificación de huella SHA-256 de `/roots.pem`. |
| `http://ssl.ca.elalto.gob.bo/roots.pem` | Distribución de raíz | Público en la red interna; sin login; integridad por huella publicada fuera de banda. |
| `https://ssl.ca.elalto.gob.bo/` y `/health` | Portal informativo | HTTPS con certificado interno; sin login; no contiene funciones administrativas. |
| `https://ssl.ca.elalto.gob.bo/admin/` (v1 solo lectura) | Consulta de CA, raíces, CRL, provisioners y auditoría | **MFA obligatorio** + RBAC + auditoría. Emisión/revocación no publicadas (v1). |
| `https://ssl.ca.elalto.gob.bo:9000` | API de step-ca (ACME, `step`) | **Sin MFA interactivo**: es máquina-máquina. Firewall por subred + provisioner con privilegio mínimo + TLS. |
| Consola/SSH del servidor | Operación de la CA | Llave/hardware + MFA del bastión; break-glass documentado. |

**Regla:** mientras no exista una ruta administrativa publicada, el portal estático no requiere login. El gate P0 se cierra cuando cualquier función nueva nazca detrás de MFA, no cuando se ponga login a la página de bootstrap.

## 2. Amenazas y requisitos

| Amenaza | Control esperado |
|---|---|
| Robo de contraseña por phishing o reutilización | Segundo factor (TOTP/WebAuthn), no solo contraseña. |
| Fuerza bruta / credential stuffing | Rate limit, bloqueo temporal, registro de intentos, contraseñas fuertes. |
| Secuestro de sesión | Cookies `Secure`, `HttpOnly`, `SameSite`, expiración corta, rotación. |
| Insider o cuenta compartida | Cuentas nominales, RBAC, auditoría de acciones, sin cuentas genéricas. |
| Pérdida del dispositivo MFA | Códigos de recuperación offline y procedimiento de reset presencial. |
| Bloqueo total del portal/CA | Break-glass por SSH/consola; Authelia no se interpone en `9000`. |
| Fuga de secretos | Secretos en Coolify/gestor, nunca en Git; rotación documentada. |
| Deriva de configuración | Configuración versionada, revisión y pruebas de regresión. |

Requisitos mínimos antes de publicar una función administrativa:

1. MFA para todas las cuentas administrativas.
2. RBAC: mínimo privilegio; separar lectura, emisión y revocación.
3. Auditoría: quién, qué, cuándo, resultado; retención definida.
4. Sesión segura y cierre por inactividad.
5. Recuperación y break-glass probados.
6. Respaldo de la configuración y de la base de identidad.
7. Validación de que `/roots.pem`, `/health` y `9000` siguen funcionando.

## 3. Alternativas evaluadas

| Opción | MFA | Complejidad | Encaje | Veredicto |
|---|---|---|---|---|
| **Authelia** | TOTP, WebAuthn, Duo | Media | Forward-auth nativo con Traefik; usuarios locales o LDAP; SQLite/PostgreSQL | **Recomendado** para esta PKI |
| Authentik | TOTP, WebAuthn, SSO | Alta | IdP completo con outpost proxy; requiere PostgreSQL, Redis, worker | Solo si se adopta SSO institucional |
| Keycloak | TOTP, WebAuthn, OIDC/SAML | Alta | IdP empresarial; requiere Java, DB, operación | Solo si AD/SSO lo exige |
| BasicAuth de Traefik | No | Baja | Un solo factor; sin sesión ni auditoría | No cumple MFA; solo emergencia |
| mTLS / VPN / bastión | Fuerte (algo que se tiene) | Media | Control de red; no es MFA de aplicación | Complementario, no sustituto |
| Cloudflare Access | Sí | Baja | Requiere exposición pública y Cloudflare | No aplica: portal interno |

**Decisión propuesta:** Authelia como proxy de autenticación delante de las rutas administrativas, con usuarios locales + TOTP/WebAuthn. Si se confirma AD/LDAP institucional, conectar Authelia a LDAP en una segunda etapa. No se implementa Authelia para el portal público ni para `9000`.

## 4. Arquitectura propuesta

```text
Navegador admin
   |
   | HTTPS 443 (cert interno)
   v
Traefik (Coolify)
   |-- Host ssl.ca... && PathPrefix(/admin) --> ForwardAuth Authelia --> app admin --> API CA (proxy server-side)
   |-- Host ssl.ca... (resto) --------------> portal estático (/, /roots.pem, /health)

Cliente step / ACME
   |
   | HTTPS 9000 (TLS de step-ca)
   v
step-ca  <-- firewall por subred + provisioner con privilegio mínimo
```

Componentes:

- **Authelia** como aplicación separada de Coolify (no dentro del compose de la CA), sin puertos publicados; solo Traefik la alcanza por la red interna.
- **Traefik ForwardAuth** aplicado únicamente al router administrativo (`/admin` o un host administrativo dedicado). El portal público conserva su router sin auth.
- **App administrativa** (futura): no recibe el token de la CA en el navegador. Un proxy server-side guarda el token en secretos de Coolify y aplica RBAC/auditoría.
- **CA `9000`**: sigue fuera de Authelia. Se protege con firewall, TLS, provisioners y auditoría de emisión.
- **Sesiones**: almacenamiento SQLite en volumen dedicado para el piloto; PostgreSQL si se requiere alta disponibilidad. Redis es opcional para sesiones distribuidas.
- **Notificaciones**: sin SMTP verificado, usar `notifier.filesystem` y revisión manual; no prometer auto-reset por correo.

## 5. Identidad y cuentas

Antes de implementar, confirmar por escrito:

1. ¿Existe AD/LDAP institucional? Si sí: dominio, base DN, filtro, cuenta de servicio y TLS del LDAP.
2. ¿Existe SMTP para notificaciones/reset? Si no: reset manual y notificaciones a archivo.
3. Lista nominal de administradores y roles (lectura, emisión, revocación, auditoría).
4. Política de contraseñas y duración de sesión.
5. Responsable de aprobar altas/bajas y custodiar códigos de recuperación.

Reglas:

- Una cuenta por persona; prohibido compartir la cuenta `admin`.
- MFA obligatorio para todas las cuentas con acceso a `/admin`.
- Los códigos de recuperación se entregan una vez, offline, y se invalidan al usarse.
- La baja de una persona revoca cuenta, sesiones, tokens y códigos.
- La cuenta de break-glass es local al servidor, no pasa por Authelia y su uso se registra.

## 6. Despliegue por etapas (cuando se autorice)

### Etapa 0 — Prerrequisitos

- NTP sincronizado (TOTP depende de la hora).
- Respaldo verificado de la CA y de la configuración de Traefik.
- Secretos generados y guardados fuera de Git, referenciados por archivo con `AUTHELIA_IDENTITY_VALIDATION_RESET_PASSWORD_JWT_SECRET_FILE`, `AUTHELIA_SESSION_SECRET_FILE` y `AUTHELIA_STORAGE_ENCRYPTION_KEY_FILE`. No usar `${...}` en el YAML: Authelia no interpola variables de shell.
- Ventana y rollback probado: retirar el middleware del router admin no debe afectar al portal ni a `9000`.

### Etapa 1 — Authelia aislado

- Nueva aplicación en Coolify, imagen fijada por digest, sin `ports:` publicados.
- Volumen `/data` para SQLite y notificaciones; `/config` para usuarios y configuración, con permisos restrictivos.
- `access_control` con `default_policy: deny` y una única regla de prueba para `/admin`.
- Healthcheck interno y logs a journald/Coolify.
- Vía automatizada preparada: `auth/scripts/ventana-authelia.sh` (dry-run por defecto) valida firewall P0, configuración, usuarios, secretos e imagen; respalda, activa solo `/auth` y genera rollback. No crea `/admin`.

### Etapa 2 — ForwardAuth en Traefik

- Middleware `authelia` con `address: http://<authelia>:9091/auth/api/authz/forward-auth` (Authelia escucha bajo `/auth`).
- Router administrativo de mayor prioridad que el público, solo para `PathPrefix('/admin')`.
- El router público del portal **no** lleva el middleware.
- Validar que un `GET /` sigue en 200 y que `GET /admin/` redirige al login cuando el router administrativo ya exista. Antes de la app, `/admin/` puede devolver el index del portal (`200`) o `404`; no se considera publicado.

### Etapa 3 — App administrativa y proxy a la CA

- La app admin se despliega detrás del router administrativo; no se publica directamente.
- El token del provisioner de administración vive solo en el servidor (variable de Coolify), nunca en JS del navegador.
- El proxy aplica RBAC, valida parámetros y registra cada emisión/revocación.
- La app no puede listar ni exportar claves privadas.

### Etapa 4 — Enrolamiento MFA

- Alta nominal de administradores.
- Registro de TOTP/WebAuthn en presencia del responsable.
- Entrega de códigos de recuperación offline.
- Prueba de login, logout, expiración y revocación de sesión.

### Etapa 5 — Validación y apertura del gate

- Pruebas de la sección 9 con evidencia.
- Revisión de logs y de intentos fallidos.
- Aprobación expresa para publicar la primera función administrativa.

## 7. Configuración de ejemplo (sin secretos)

> Ejemplo orientativo; validar sintaxis contra la versión fijada de Authelia antes de usarlo. El scaffold completo está en `auth/` (sin secretos ni despliegue). No commitear secretos, `users.yml` real ni hashes reales.

### 7.1 Secretos

Los tres valores obligatorios se cargan por archivo; el YAML no los contiene:

| Clave | Variable `_FILE` | Archivo en el scaffold |
|---|---|---|
| `identity_validation.reset_password.jwt_secret` | `AUTHELIA_IDENTITY_VALIDATION_RESET_PASSWORD_JWT_SECRET_FILE` | `/secrets/jwt_secret` |
| `session.secret` | `AUTHELIA_SESSION_SECRET_FILE` | `/secrets/session_secret` |
| `storage.encryption_key` | `AUTHELIA_STORAGE_ENCRYPTION_KEY_FILE` | `/secrets/storage_encryption_key` |

Generar cada uno con al menos 64 caracteres aleatorios (`openssl rand -base64 48`), permisos `0600` y respaldo custodiado. Sin `storage.encryption_key` no se puede descifrar la base de Authelia.

`configuration.yml` (fragmento; Authelia escucha bajo `/auth` para no exigir un host nuevo):

```yaml
server:
  address: 'tcp://:9091/auth'

log:
  level: info

theme: dark

# No declarar aquí jwt_secret, session.secret ni storage.encryption_key:
# se inyectan por archivo con las variables _FILE del entorno.

authentication_backend:
  file:
    path: /config/users.yml
    password:
      algorithm: 'argon2'
      argon2:
        variant: 'argon2id'

access_control:
  default_policy: deny
  rules:
    - domain: 'ssl.ca.elalto.gob.bo'
      resources:
        - '^/admin(/.*)?$'
      policy: two_factor

session:
  name: 'gamea_session'
  expiration: '1h'
  inactivity: '15m'
  same_site: 'lax'
  cookies:
    - domain: 'ssl.ca.elalto.gob.bo'
      authelia_url: 'https://ssl.ca.elalto.gob.bo/auth'
      default_redirection_url: 'https://ssl.ca.elalto.gob.bo/'

storage:
  local:
    path: '/data/db.sqlite3'

notifier:
  filesystem:
    filename: '/data/notifications.txt'

regulation:
  modes:
    - 'ip'
  max_retries: 5
  find_time: '5m'
  ban_time: '15m'

totp:
  issuer: 'GAMEA PKI'
  algorithm: 'sha1'
  digits: 6
  period: 30
  skew: 1

webauthn:
  display_name: 'GAMEA PKI'
  attestation_conveyance_preference: 'indirect'
  enable_passkey_login: false
```

`users.yml` (fragmento; los valores reales se generan y custodian fuera de Git):

```yaml
users:
  nombre.apellido:
    displayname: 'Nombre Apellido'
    password: '<hash-argon2id-generado-localmente>'
    email: 'nombre.apellido@elalto.gob.bo'
    groups:
      - 'pki-admins'
```

### 7.2 Routers y middleware

El scaffold usa el proveedor de archivos para el middleware y el proveedor Docker para los routers (misma lógica que el portal, que ya funciona con la IP del contenedor):

| Router | Regla | Prioridad | Middleware |
|---|---|---:|---|
| Authelia | `Host(...) && PathPrefix('/auth')` | 400 | Ninguno; es el portal de login |
| Admin | `Host(...) && (Path('/admin') || PathPrefix('/admin/'))` | 300 | `authelia@file` |
| Portal | `Host(...)` | 200 | Ninguno |

Middleware dinámico (`/data/coolify/proxy/dynamic/authelia.yml`):

```yaml
http:
  middlewares:
    authelia:
      forwardAuth:
        address: 'http://gamea-authelia:9091/auth/api/authz/forward-auth'
        trustForwardHeader: true
        authResponseHeaders:
          - 'Remote-User'
          - 'Remote-Groups'
          - 'Remote-Name'
          - 'Remote-Email'
```

`trustForwardHeader: true` solo es seguro si Traefik es el único borde y elimina cabeceras externas; si hay otro proxy delante, desactivarlo y configurar IPs de confianza.

El router administrativo debe ser **distinto** del público y tener mayor prioridad; el público no debe incluir `authelia`. El detalle ejecutable está en `auth/README.md`; no se publica ninguna función administrativa con este scaffold.

## 8. CA, provisioners y MFA

MFA no aplica al API máquina-máquina. Los controles son otros:

- **`clientes` (JWK):** usado por automatización y emisión; password en archivo `600` dentro del contenedor; rotación periódica; mínimo privilegio; auditar emisiones.
- **`admin`:** si no se usa, deshabilitarlo. Si se usa, password fuerte, custodia offline y ejecución solo desde la estación de administración con SSH/hardware; no exponerlo a la app web.
- **ACME:** si se habilita, con política restringida, rate limit y DNS-01 o reto interno; no MFA.
- **Firewall:** `9000` solo desde subredes de clientes/servidores autorizados; inventario previo (ver `docs/10-seguridad.md`).
- **Auditoría:** registrar emisiones, renovaciones y revocaciones; no registrar claves privadas ni tokens.
- **Rotación:** evaluar `clientes` y `admin` después del inventario de exposición; no rotar a ciegas.

## 9. Validación mínima

> `/admin/` solo debe responder `302`/`401` cuando exista el router administrativo. Antes de la app, el portal puede devolver su index (`200`) o `404`; eso no significa que `/admin` esté publicado.

| Prueba | Esperado |
|---|---|
| `curl -k -I https://ssl.ca.elalto.gob.bo/` | `200` sin login |
| `curl -k -sS -o /dev/null -w '%{http_code}' https://ssl.ca.elalto.gob.bo/auth/` | Authelia `200`/`302`; cuerpo distinto al index del portal |
| `curl -k -I https://ssl.ca.elalto.gob.bo/roots.pem` | `200` sin login |
| `curl -k -I https://ssl.ca.elalto.gob.bo/admin/` | Con router admin: `302`/`401` hacia Authelia, nunca `200` directo. Sin app: index del portal o `404` |
| Login sin segundo factor | Rechazado |
| Login con TOTP/WebAuthn correcto | Sesión creada; cookie `Secure`, `HttpOnly`, `SameSite` |
| Logout / expiración | Sesión invalidada; `/admin` vuelve a pedir login |
| `curl -k https://ssl.ca.elalto.gob.bo:9000/health` | `200`; Authelia no interviene |
| `curl -k https://ssl.ca.elalto.gob.bo/health` | `200`; el portal público sigue igual |
| Fuerza bruta | Rate limit/bloqueo y registro |
| Baja de usuario | Sesiones y accesos revocados |
| Break-glass | Procedimiento probado sin depender de Authelia |

## 10. Operación, respaldo y recuperación

- Respaldar `/config` de Authelia (usuarios, SQLite, notificaciones) y los secretos en el gestor; probar restauración.
- Monitorear el servicio Authelia y el forward-auth; si cae, el portal público debe seguir disponible (el router admin puede fallar cerrado, no abrir).
- NTP: una deriva de reloj invalida TOTP.
- Actualizaciones de Authelia y Traefik con ventana y rollback.
- Reset de contraseña/MFA: presencial o por procedimiento aprobado; no autoservicio sin SMTP verificado.
- Break-glass: acceso por SSH/consola al servidor; retirar temporalmente el middleware del router admin; el portal y `9000` no se tocan. Registrar el uso.

## 11. Riesgos y decisiones abiertas

- **Identidad:** ¿LDAP/AD o usuarios locales? Sin decisión no se implementa la fuente de identidad.
- **SMTP:** sin credenciales verificadas no hay auto-reset; el diseño usa notificaciones a archivo.
- **Ruta administrativa:** `/admin` en el mismo host (sin nuevo certificado) o `admin.ssl...` (requiere SAN y DNS). Se propone `/admin` para evitar cambios de certificado.
- **Disponibilidad:** Authelia es un punto único; el portal público no debe depender de él.
- **Bypass:** validar normalización de rutas, mayúsculas y `PathPrefix` para que no se evade el router admin.
- **Secretos:** nunca en Git; la app admin no recibe el token de la CA en el navegador.
- **Alcance:** no poner MFA a `/roots.pem` ni a `9000`; rompería el bootstrap y la automatización.
- **Legal/operativo:** definir retención de auditoría y responsables de cuentas.

## 12. Criterios para abrir el gate P0

- [x] HTTPS del portal validado (`/`, `/roots.pem`, `/health` en 200; `/1.0/` en 404).
- [x] Ventana P0 aplicada en el host (2026-12-12): cadena `GAMEA-PKI` activa con `DROP` por defecto y logging de `9000`.
- [x] Firewall aplicado con puertos administrativos restringidos y `DROP` por defecto (actualizado 2026-12-15).
- [x] `CA_CIDRS` reducido con inventario y logging de `9000` (actualizado 2026-12-15; IPs: 172.16.100.64/26, 172.16.230.5/32, 172.16.0.41/32, 10.0.3.5/32, 10.0.3.1/32, 10.0.3.3/32).
- [x] Authelia desplegado en `/auth` (2026-12-13); forward-auth en `/admin` con cabeceras `Remote-*` verificado (302 a login, middleware recargado 2026-12-15).
- [x] App administrativa v1 de solo lectura con RBAC, auditoría y consulta a la CA con TLS verificado (`auth/app-admin/`, corregida 2026-12-15: sin token ni clave en el contenedor; desplegada y validada en host el 2026-12-16, §14.5–14.7).
- [ ] Cuentas nominales con MFA y recuperación offline. **Parcial:** `cponce` (`pki-admins`) tiene TOTP y login 2FA verificado el 2026-12-16T03:33:55Z; faltan más cuentas nominales. Authelia 4.39 no emite códigos de recuperación: la recuperación de dispositivo perdido es `storage user totp delete` desde el servidor, con autorización y registro.
- [x] Respaldo/restauración de Authelia y break-glass probados (B2/B3 `--from-live` y A15, 2026-12-14).
- [ ] Aprobación expresa para publicar la primera función administrativa. **Parcial:** el panel v1 de solo lectura se desplegó en ventana autorizada (2026-12-16, §14.5–14.7); cualquier operación de emisión/renovación/revocación sigue pendiente de aprobación y de un provisioner dedicado (clase C).

## 13. Referencias

- Authelia: configuración, `access_control`, `session`, `storage`, `notifier`, forward-auth y método de secretos por archivo (`_FILE`).
- Traefik: ForwardAuth middleware y routers por prioridad.
- Smallstep: provisioners, políticas y claims de `step-ca`.
- `docs/10-seguridad.md`: firewall, auditoría de `9000`, etapas.
- `docs/15-https-portal.md`: HTTPS, certificado interno, renovación y rollback.
- `auth/README.md`: scaffold de Authelia, secretos por archivo, routers y rollback; no se despliega solo.

## 14. Registro de despliegue

### 14.1 Ventana `/auth` — 2026-12-13

| Dato | Valor |
|---|---|
| Commit | `6e76ef1` (`main` limpio) |
| Script | `auth/scripts/ventana-authelia.sh --apply` |
| Resultado | `exit=0`; `FAIL=0`; `WARN=4` preexistentes |
| Imagen | `authelia/authelia:4.39.28` |
| Respaldo/rollback | `/var/backups/gamea-pki/authelia-20261213T030324Z/` |
| Log completo | `/var/backups/gamea-pki/apply-authelia-20261213T030321Z.log` (`600`) |
| Usuario | `cponce` (`pki-admins`) — sin segundo factor enrolado |

Verificado tras el arranque:

| Comprobación | Resultado |
|---|---|
| `/auth/` | `200` con contenido propio (distinto del index del portal) |
| `/auth/api/health` | `200` con contenido propio |
| `/`, `/roots.pem`, `/health` | `200` sin login |
| `/1.0/health` | `404` (sin cambios) |
| `:9000/health` | `200` |
| `/admin/` | index del portal; sin router administrativo |
| Contenedor | `running`, sin `HostPort`, red `coolify` |

Notas:

- `config validate` **no** valida `users.yml`; el preflight del script sí (PyYAML). Dos intentos previos fallaron por sintaxis de `users.yml` y por un falso positivo de puertos `EXPOSE` (corregidos en `edc9eb8`, `323d916`).
- `chown: /config/configuration.yml: Read-only file system` es ruido esperado del entrypoint por el montaje `:ro`.
- Incidente operativo: pegar bloques de comandos dentro de `users.yml` dejó el YAML inválido. Escribir el archivo solo desde terminal y respaldar fuera del repositorio.

### 14.2 Estado de la etapa (actualizado 2026-12-15)

1. [x] Enrolar TOTP para `cponce` (`auth/scripts/enrolar-totp.sh`); el secreto se rotó con `--force` tras el incidente de manejo. Authelia no emite códigos de recuperación: la recuperación es `storage user totp delete` desde el servidor.
2. [x] Login completo (contraseña + TOTP): **cerrado 2026-12-16T03:33:55Z**. `authentication_logs` registra `TOTP successful=1` para `cponce` desde `172.16.230.5` y `totp_configurations.last_used_at=2026-12-15 23:33:55-04:00`. El panel registró `PANEL_VIEW` con `Remote-User=cponce` y `Remote-Groups=["pki-admins"]`. También están verificados regulación de fuerza bruta (A7–A9), no enumeración (A6), break-glass (A15) y regresión portal/CA (A14).
3. [x] Logout (A5), expiración por inactividad (A10) y expiración absoluta (A11), 2026-12-14. A12: el bind mount de archivo único no permite recarga en caliente; el cambio de `users.yml` se aplica con recreación controlada (`docs/17-pruebas-authelia.md` §8.1).
4. [x] Restauración aislada (B2/B3) con `auth/scripts/prueba-restauracion.sh --from-live` (2026-12-14): arranque, descifrado, TOTP, política `two_factor` y control negativo en verde.
5. [ ] Limpiar restos `authelia-*` y `apply-*.log` previos al respaldo general (clase D, con autorización) — procedimiento en `docs/17-pruebas-authelia.md` §7; helper seguro `auth/scripts/limpiar-restos.sh` (dry-run por defecto, `--apply` con `CONFIRM_CLEANUP=YES` y rutas explícitas).
6. [x] Middleware Authelia para `/admin` instalado y recargado (2026-12-15); interceptación `302` a login verificada.
7. [x] App administrativa v1 de solo lectura corregida (2026-12-15; `auth/app-admin/` con RBAC, auditoría y proxy a endpoints públicos de la CA; sin secretos). Ver §14.4.
8. [x] Desplegar app administrativa en ventana autorizada (clase C): `auth/scripts/desplegar-app-admin.sh` (2026-12-16T02:29Z: contenedor `healthy`, `readyz` 200 contra la CA, `/admin/` sin sesión 302). Evidencia en §14.5; validación en host y retirada del backend temporal A17 en §14.6.
9. [x] Captura de `Remote-*` con sesión 2FA: **A17 forward-auth cerrado para las cuatro cabeceras el 2026-12-17T02:39:53Z**. El acceso real del 2026-12-16T03:33:55Z verificó `Remote-User=cponce` y `Remote-Groups=["pki-admins"]`; tras el redeploy del panel del 2026-12-17T02:29Z (§14.8), las entradas `PANEL_VIEW` (02:39:37Z) y `ME_READ` (02:39:53Z) registraron `user`, `name`, `email`, `groups` e IP de estación. `validar-app-admin.sh`: `OK=27 WARN=0 FAIL=0`, `Remote-* en auditoría: ME_READ user=cponce name=ok email=ok groups=ok`. WebAuthn no se usa: el segundo factor es TOTP.

### 14.3 Verificación de la matriz — 2026-12-13

| Bloque | Evidencia |
|---|---|
| A1, A2 | `/auth/` `200`; `/auth/api/health` `{"status":"OK"}` |
| A3, A6 | `401` idéntico con contraseña errónea y con usuario inexistente (sin enumeración) |
| A4 | **cerrado 2026-12-16T03:33:55Z**: `TOTP successful=1` para `cponce`; `last_used_at` actualizado; dashboard del panel accesible |
| A7, A8 | 5 fallos registran ban (`banned_ip`, `source=regulation`, `reason=Exceeding Maximum Retries`) y el 6.º intento queda `banned=1` |
| A9 | `bans ip revoke` correcto y login posterior con contraseña válida |
| A13 | contenedor `running` sin `HostPort` |
| A14 | `/`, `/roots.pem`, `/health` `200`; `/1.0/health` `404`; `:9000/health` `200` |
| A15 | con Authelia detenido el portal y la CA siguen sirviendo; `/auth/` responde `504`; `docker start` restaura |
| A16 | **cerrado 2026-12-16T03:33:55Z**: reto TOTP superado (`TOTP successful=1`) y `last_used_at` actualizado |
| B1 | `gamea-stepca-20261213-032253.tar.gz.gpg` contiene `authelia/configuration.yml`, `users.yml`, `.env`, `secrets/`, `db.sqlite3` y `notifications.txt` |

Detalle, comandos y tabla de evidencia en `docs/17-pruebas-authelia.md`.

### 14.4 Auditoría y corrección de la app administrativa — 2026-12-15 (clase B)

El primer borrador (`a67a8a7`) no era desplegable. Hallazgos verificados contra
las fuentes oficiales de step-ca (`smallstep/certificates`, `api/api.go`,
`api/sign.go`, `api/revoke.go`), `docs/05-provisioners.md` y prueba local:

| Hallazgo | Evidencia | Resolución en v1 |
|---|---|---|
| `/1.0/certificates` y `/1.0/certificates/<serial>` no existen en step-ca | `api/api.go` `Route()` | Eliminados; el panel no inventa inventario |
| `/1.0/sign` exige `csr` + `ott` (las SAN van en los claims del token) | `api/sign.go` `Validate()` | Emisión fuera de v1 (requiere provisioner dedicado, clase C) |
| Éxito de `/1.0/sign` es `201`, no `200` | `render.JSONStatus(..., StatusCreated)` | Sin emisión; el proxy acepta cualquier 2xx |
| `/1.0/revoke` exige `ott`, `reasonCode` y `passive:true` | `api/revoke.go` | Revocación fuera de v1 |
| El provisioner real es `Admin JWK`, no `admin` | `docs/05-provisioners.md` | Se eliminó `ADMIN_PROVISIONER` |
| Un token estático no autoriza a un provisioner JWK (OTT por solicitud) | `docs/05-provisioners.md` §59–63 | Se eliminó `ADMIN_TOKEN_FILE`; la app no tiene secretos |
| `PathPrefix('/admin')` sin `StripPrefix` y rutas en `/` | compose + `app.py` | Blueprint bajo `/admin`; regla estricta `/admin` o `/admin/` |
| `docker secret` es exclusivo de Swarm | script + `external: true` | Eliminado; la raíz pública se monta como archivo `:ro` |
| Digest de imagen inventado en el Dockerfile | `sha256:8b4b0f5f…` repetido | Digest real de `python:3.12-slim-bookworm` (Docker Hub) |
| `verify=False` si faltaba la raíz | `app.py` anterior | La app no arranca sin raíz; `CA_URL` debe ser `https://` |
| POST sin control de origen sobre cookie de Authelia | `app.py` anterior | Panel solo lectura: todo método no-GET responde `405` |
| `remote_addr` era la IP del proxy | `app.py` anterior | `ProxyFix(x_for=1)`: IP real en rate limit y auditoría |
| `gunicorn` instalado pero se ejecutaba `python app.py` | Dockerfile anterior | `CMD` usa gunicorn (`gthread`, 1 worker) |
| `SESSION_TIMEOUT` sin uso y `users:manage` placeholder | `app.py` anterior | Eliminados; RBAC solo con permisos efectivos |
| `audit.log` sin rotación | `app.py` anterior | Rotación a `.1` con umbral configurable |
| Rutas en `/admin` con healthcheck externo | README anterior | `healthz` interno; `readyz` verifica la CA desde el contenedor |

Validación local (clase A, sin producción): 26/26 pruebas con el cliente de
pruebas de Flask (401/403/405/429, RBAC, CSP con nonce, autoescape, IP real,
rotación, configuración inválida falla cerrado) y 7/7 contra un servidor HTTPS
de prueba con TLS verificado (health, version, roots `201`, provisioners,
`401` upstream sin filtrar cuerpo, raíz distinta → fallo cerrado). El script
de despliegue pasa `bash -n` y el compose `yaml.safe_load`.

### 14.5 Despliegue del panel de solo lectura — 2026-12-16T02:29Z (clase C)

| Dato | Valor |
|---|---|
| Commit | `9568ae0` (`main` limpio tras `git pull --ff-only`) |
| Script | `auth/scripts/desplegar-app-admin.sh --apply` (con `CONFIRM_DEPLOY=YES`) |
| Preflight | OK: middleware con `Remote-*`, CA en ejecución, compose válido |
| Contenedor CA usado | `gamea-step-ca-j68uqracufs0utok9sompah0-20261215T204420` |
| Raíz pública | `/etc/gamea-pki/root_ca.crt` (0644); CN `GAMEA Autoridad Certificadora Institucional Root CA`; `notAfter` 2036-12-05 |
| Estado previo | `/var/backups/gamea-pki/app-admin-20261216T022921Z/pre-state.txt` (sin secretos) |
| Imagen | `gamea-pki-admin:local` (base `python:3.12-slim-bookworm@sha256:44cf1793…`) |
| Contenedor | `gamea-pki-admin` `Up (healthy)`, `8080/tcp` sin publicación de puerto |
| Red | `coolify` (según compose) |
| Volumen | `app-admin_pki-admin-data` → `/data/audit.log` |
| `readyz` interno | `200 {"ca":"ok","status":"ready","upstream_status":200}` |
| `/admin/` sin sesión | `302` (Authelia intercepta antes del backend) |

Notas:

- El preflight mostró `[WARN] Raíz de la CA ausente en /etc/gamea-pki/root_ca.crt`;
  es lo esperado: `--apply` la copia del contenedor de la CA antes del build.
- El script habría retirado el despliegue si `/admin/` sin sesión no hubiera
  respondido `302/401`; no fue necesario.
- Queda pendiente la captura de `Remote-*` con sesión 2FA (§14.2 ítem 9):
  abrir `https://ssl.ca.elalto.gob.bo/admin/` y `/admin/api/me` en el navegador
  autenticado. No pegar cookies ni códigos TOTP en logs ni en documentos.

### 14.6 Validación en host tras el despliegue — 2026-12-16T02:47Z (clase A)

Script de solo lectura: `auth/scripts/validar-app-admin.sh` (`d8e3236`; ajuste
de salida `readyz` en `7489571`). Resultado final: **`OK=25 WARN=1 FAIL=0`**.

- **Hallazgo y corrección**: el backend temporal A17 `gamea-pki-authz-echo`
  seguía `running` con el router `pki-admin-test` (`PathPrefix(`/admin`)`,
  prioridad 300, `authelia@file`). Interceptaba `/administrator` y `/adminX`
  con `403` (*default deny* de Authelia). Se retiró con
  `sudo docker compose -f auth/test/forwardauth/docker-compose.yml down`
  (`Stopped` → `Removed`); `/administrator` y `/adminX` pasan a `200` (portal).
- **Externas anónimas**: `/admin`, `/admin/`, `/admin/healthz`, `/admin/readyz`,
  `/admin/api/me`, `/admin/api/ca/health`, `/admin/api/audit` → `302`;
  `/`, `/roots.pem`, `/health`, `/pki-test`, `/auth/` → `200`.
- **Contenedor**: `running/healthy`; `Config.User=appuser` (`uid=10001`);
  `ExposedPorts` `8080/tcp` sin publicación; `ReadonlyRootfs=true`;
  `CapDrop=["ALL"]`; `SecurityOpt=["no-new-privileges:true"]`; red `coolify`;
  router `pki-admin` priority `300`, middleware `authelia@file`, regla
  `Host(`ssl.ca.elalto.gob.bo`) && (Path(`/admin`) || PathPrefix(`/admin/`))`.
- **CA**: `readyz` interno `200 {"ca":"ok","status":"ready","upstream_status":200}`;
  `:9000/health` `{"status":"ok"}`; `:9000/version` `0.30.2`.
- **`WARN` único**: `/data/audit.log` aún no existe (volumen vacío hasta el
  primer acceso autenticado).
- **Endurecimiento** (`d8e3236`): `desplegar-app-admin.sh` rechaza routers o
  archivos dinámicos con `PathPrefix(/admin)` sin barra final y valida `/adminX`
  tras aplicar.
- **Pendiente entonces**: captura de `Remote-*` con sesión 2FA (§14.2 ítem 9),
  resuelta en §14.7. Tras el primer acceso autenticado, repetir
  `validar-app-admin.sh` para ver las entradas de `/data/audit.log`.
- **Acceso del operador (2026-12-16T02:51Z)**: la 1FA con `cponce` fue aceptada
  (`POST /api/firstfactor`); el aviso `requires 2FA, cannot be redirected yet`
  es el paso normal antes del segundo factor. El navegador terminó en
  `/auth/settings/two-factor-authentication?rd=...` con el TOTP `GAMEA PKI`
  creado el 2026-12-13 00:16:43-04:00 y `last_used_at=NULL` ("Nunca usado").
  No hubo ningún `POST /api/secondfactor`. La página de Ajustes solo gestiona
  dispositivos; el código se ingresa en `/auth/2fa/one-time-password`.

### 14.7 CRL deshabilitada sin error rojo y cierre de 2FA/A17 — 2026-12-16T03:40Z (clase C)

**Causa:** la CA tiene `"crl": null`; `GET /1.0/crl` responde `404` de forma
esperada. El panel v1 lo convertía en `502 {"error":"ca_error"}` y el navegador
lo mostraba en rojo, como si la CA hubiera fallado.

**Cambio (commit `cbfd2c6`):** `_ca_endpoint()` acepta `not_found_message` y
`api_ca_crl()` trata el `404` como estado informativo:

```json
{"ok":true,"enabled":false,"upstream_status":404,"message":"CRL no habilitada en step-ca"}
```

Los demás errores de la CA conservan `ca_requires_auth`/`ca_error` y `502`.

**Despliegue y validación:**

| Comprobación | Resultado |
|---|---|
| Preflight `desplegar-app-admin.sh` | OK: middleware, CA, compose y routers sin conflicto |
| Respaldo de estado previo | `/var/backups/gamea-pki/app-admin-20261216T034009Z/pre-state.txt` |
| Contenedor | `gamea-pki-admin` `Up (healthy)`; sin puertos publicados |
| `readyz` interno | `200 {"ca":"ok","status":"ready","upstream_status":200}` |
| `GET /admin/api/ca/crl` con `Remote-User/Groups` | `200 {"enabled":false,...}` |
| Panel: health/version/roots/provisioners | `200/200/200/200` (roots upstream `201`) |
| `/admin/` sin sesión | `302` (Authelia); `/adminX` `200` (portal) |
| Auditoría | `CA_CRL success=true`, `state=not_enabled` |
| `validar-app-admin.sh` | `OK=26 WARN=0 FAIL=0` |

**2FA/A17:** a las `2026-12-16T03:33:55Z` el operador completó el TOTP:
`authentication_logs` tiene `TOTP successful=1` para `cponce` y
`totp_configurations.last_used_at=2026-12-15 23:33:55-04:00`. El dashboard
registró `PANEL_VIEW` con `Remote-User=cponce` y
`Remote-Groups=["pki-admins"]`; A17 queda verificado para usuario/grupos.
`Remote-Name`/`Remote-Email` no se registraron en esa entrada y se pueden
confirmar abriendo `/admin/api/me` con la sesión activa.

**Alcance:** no se modificó la CA, `ca.json`, los certificados ni Authelia. La
CRL sigue deshabilitada. Habilitarla y añadir `crlDistributionPoints` a los
certificados es un cambio de CA (clase C/D) que requiere respaldo, ventana y
reemisión; no forma parte de esta corrección.

### 14.8 Registro de `Remote-Name`/`Remote-Email` en auditoría y redeploy — 2026-12-17T02:29Z (clase C)

**Cambio (commits `32728aa`/`1605bd6`):** `auth/app-admin/app.py` añade `name` y
`email` a cada entrada JSONL de `/data/audit.log`, tomados de `Remote-Name` y
`Remote-Email`; `validar-app-admin.sh` revisa la última entrada
`PANEL_VIEW`/`ME_READ` y reporta `name=ok email=ok` cuando están presentes.

**Evidencia en host:**

| Comprobación | Resultado |
|---|---|
| `git pull --ff-only` | `2f3dc2d..1605bd6`; árbol actualizado |
| Preflight y despliegue | `desplegar-app-admin.sh --apply` OK; respaldo previo `app-admin-20261217T022944Z/pre-state.txt` |
| Imagen y contenedor | `gamea-pki-admin:local` reconstruida; `Up (healthy)`; `readyz` interno 200 con CA `ok` |
| `/admin/` sin sesión | `302` (Authelia); `/adminX` `200` (portal) |
| `validar-app-admin.sh` (pre-acceso) | `OK=26 WARN=1 FAIL=0`; único WARN: `name`/`email` vacíos en la última entrada antigua (`PANEL_VIEW` de 2026-12-16) |
| Regresión | portal `/`, `/roots.pem`, `/health`, `/pki-test`, `/auth/` 200; CA `:9000/health` ok, versión 0.30.2 |

**Acceso autenticado posterior (2026-12-17T02:39Z):** el operador abrió el panel
con 2FA. `/data/audit.log` registró:

- `2026-12-17T02:39:37+00:00` `PANEL_VIEW` `user=cponce`, `name` y `email` presentes, `groups=["pki-admins"]`, `ip=172.16.230.5`.
- `2026-12-17T02:39:53+00:00` `ME_READ` con los mismos cuatro campos de identidad.

`validar-app-admin.sh` finalizó con `OK=27 WARN=0 FAIL=0` y
`Remote-* en auditoría: ME_READ user=cponce name=ok email=ok groups=ok`.
**A17 queda cerrado para `Remote-User`, `Remote-Groups`, `Remote-Name` y
`Remote-Email`.** No se modificó la CA ni Authelia.
