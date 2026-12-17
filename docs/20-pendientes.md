# 20. Estado consolidado de pendientes

> Actualizado 2026-12-16 tras el cierre de 2FA/A17 y la corrección de CRL
> (`docs/16` §14.7, `docs/17` §4). Clasificación según `AGENTS.md` §3.
> Solo se marca «hecho» lo que tiene evidencia verificable; lo demás indica
> exactamente qué falta, quién puede ejecutarlo y con qué autorización.

## 1. Pendientes inmediatos de autenticación y panel

| # | Pendiente | Clase | Estado | Quién / cómo |
|---|---|---|---|---|
| 1 | Evidencia de `Remote-Name` y `Remote-Email` (A17 completo) | C (redeploy) + A (verificación) | **Parcial.** `Remote-User=cponce` y `Remote-Groups=["pki-admins"]` verificados el 2026-12-16T03:33:55Z. Repo actualizado y panel redeplegado el 2026-12-17T02:29Z (`git pull --ff-only` a `1605bd6`, contenedor `healthy`, `readyz` 200, `/admin/` sin sesión `302`; pre-deploy `validar-app-admin.sh` `OK=26 WARN=1 FAIL=0`). `app.py` ya registra `name`/`email`, pero aún no hay acceso autenticado posterior al redeploy | Solo falta que el operador abra `https://ssl.ca.elalto.gob.bo/admin/` y `/admin/api/me` con sesión 2FA (sin pegar cookies ni TOTP) y ejecute `sudo bash auth/scripts/validar-app-admin.sh`: debe reportar `Remote-* en auditoría: ... name=ok email=ok` |
| 2 | Limpieza de restos `authelia-*` y `apply-*.log` | D | **Dry-run ejecutado en host 2026-12-17T02:30Z.** Respaldo más reciente `gamea-stepca-20261216-033654.tar.gz.gpg` verificado (checksum OK; contiene `authelia/users.yml`, `db.sqlite3` y `secrets/`). Inventario: 4 directorios `authelia-20261213T*` y 2 logs `apply-authelia-20261213T*.log`; no se borró nada. Helper ajustado (rama `main`) para aceptar también directorios `authelia-*` con las mismas salvaguardas | Tras `git pull --ff-only`: `sudo CONFIRM_CLEANUP=YES bash auth/scripts/limpiar-restos.sh --apply` con las 6 rutas explícitas mostradas en el inventario (sin comodines). La limpieza es irreversible |
| 3 | Cuentas nominales con MFA y recuperación offline | C | **Parcial.** `cponce` (`pki-admins`) con TOTP y login 2FA verificado. Authelia 4.39 no emite códigos de recuperación: la recuperación es `authelia storage user totp delete <usuario>` desde el servidor (break-glass registrado) | Definir lista nominal de administradores; crear/actualizar entradas en `users.yml`; enrolar TOTP presencialmente con `auth/scripts/enrolar-totp.sh <usuario>` (el URI solo sale por `/dev/tty`) |
| 4 | Probar baja/revocación de usuario | B/C | **Pendiente.** Ya probados logout, expiraciones (A10/A11), fuerza bruta (A7–A9) y break-glass (A15) | En ventana con un usuario de prueba nominal: retirar de `users.yml`, recrear Authelia (`docs/17` §8.1), revocar sesiones/TOTP con el CLI y documentar en la matriz `docs/17` |
| 5 | Decidir identidad LDAP/AD vs. local | Decisión | **Pendiente de información institucional** (`docs/14` §14.11): dominio, base DN, filtro, cuenta de servicio, TLS | Responsable institucional; sin decisión no se implementa LDAP/AD |
| 6 | Decidir SMTP vs. recuperación manual | Decisión | **Pendiente.** Hoy `notifier.filesystem` y reset presencial; no hay credenciales SMTP verificadas | Responsable institucional; si se confirma SMTP, ajustar `configuration.yml`, probar y registrar |
| 7 | Aprobación expresa para funciones administrativas más allá de lectura | C | **Parcial.** Panel v1 de solo lectura desplegado en ventana autorizada (2026-12-16). Emisión/renovación/revocación siguen fuera del panel: requieren provisioner dedicado y custodia de clave en el contenedor (decisión clase C sobre la CA) | No implementar hasta decisión expresa, diseño de custodia y prueba de emisión/revocación permitida/denegada |

## 2. Pendientes operativos del servidor (sin acceso SSH desde el agente)

Estos puntos dependen de ejecución manual en `srv-sslpanel`; los scripts ya
están en el repositorio:

| Pendiente | Clase | Referencia / comando |
|---|---|---|
| Simulacro periódico de restauración y copia externa semanal | B/C | `docs/11-respaldos.md`; `scripts/verificar-respaldo.sh --restore-test`; copiar `.tar.gz.gpg` y `.sha256` a almacenamiento institucional y verificar hash |
| Aplicar/validar etapas pendientes de firewall y logging de `9000` | C | `docs/10-seguridad.md`; `scripts/preflight-ventana-p0.sh`, `scripts/ventana-p0.sh --apply`, `scripts/auditoria-9000.sh` |
| Quitar `EnableIPv6` de la red Docker `coolify` y recrearla | C | `docs/10-seguridad.md` (ventana aparte; reinicia Traefik/Coolify). El filtro `gamea-pki-firewall6.service` es el control durable actual |
| Aplicar política/claims y provisioner ACME con política | C | `scripts/aplicar-politica.sh` (preparado); decisión D sobre `ca.json`; plantilla `config/ca-policy-template.json` incompleta (ver `docs/14` P1-20) |
| Habilitar CRL y `crlDistributionPoints` | C/D | `ca.json` tiene `"crl": null`; el panel ya informa `enabled:false` sin error (`docs/16` §14.7). Requiere respaldo, ventana y reemisión |
| Repositorio privado / sanitización | C | `docs/14` P1-2; requiere decisión y Deploy Key/GitHub App |
| Imágenes fijadas por digest, escaneo y auto-updates | B/C | `docs/14` P1-9/P1-10; `docker-compose.yml` usa tags flotantes en PostgreSQL/portal |
| Reinicio/parcheo de host y kernel | C | **Hecho** 2026-12-15 (`docs/18`); mantener ventanas periódicas de parcheo |
| Prueba del script PowerShell en Windows Server real | B | `windows/solicitar-certificado.ps1`; falta probar en un Windows Server real (PS 5.1) |
| Cierre de matriz `docs/17` §4 y criterios de aceptación | A | Actualizado con evidencia del 2026-12-16; mantener al día con cada prueba |

## 3. Pendientes de alcance mayor (roadmap `docs/14` §14.8)

| Ola | Pendiente | Estado |
|---|---|---|
| 1 | Monitor de vencimientos con deduplicación e historial; alertas de salud de CA/portal/disco | **Probado `--dry-run` en host 2026-12-17.** Detectó y se corrigió un falso positivo con el certificado de 24 h de step-ca (`:9000`): ahora se evalúa en horas (WARN ≤8 h, FAIL ≤2 h) con timer cada 6 h. **Pendiente:** volver a validar `--dry-run` tras el ajuste e instalar timer en ventana; configurar `NOTIFY_CMD` cuando existan credenciales SMTP/Telegram verificadas |
| 1 | Rotación de logs del portal | **Preparado en repo (clase B/C).** `docker-compose.yml` agrega `logging` json-file 10m x5 al portal igual que CA/DB; se aplica en el próximo redeploy de la app (requiere ventana) |
| 2 | HTTPS del panel y separación portal/panel | **Hecho** (portal HTTPS con certificado interno; panel `/admin` detrás de Authelia; `docs/15`, `docs/16`) |
| 2 | Habilitar 2FA en Coolify y revisar accesos | **Pendiente** (no verificable por MCP sin permisos) |
| 3 | Inventario de certificados en el panel | **Limitado:** step-ca no expone listado; requiere acceso controlado a PostgreSQL o registro institucional |
| 3 | Revocación/CRL y rotación de intermedia documentadas | **Parcial:** runbooks en `docs/19`; CRL deshabilitada en la CA |
| 4 | Cert Warden + DNS-01 acme-dns | **No implementado**; depende de decisiones DNS (`docs/14` §14.11) y del NS real |
| 5 | Agentes de distribución Linux/Windows con validación y rollback | **Parcial:** scripts manuales en `linux/` y `windows/`; sin agentes ni orquestación |
| 6 | Simulacro DR RPO/RTO, 17 pruebas con evidencia, capacitación | **Pendiente**; runbooks y plantilla de evidencia en `docs/19` |

## 4. Regla de cierre

Cada pendiente se marca hecho solo con evidencia (comando, salida redactada,
fecha UTC y responsable). Ningún pendiente de este documento justifica tocar la
CA o los certificados ya emitidos sin respaldo, ventana y autorización expresa.
