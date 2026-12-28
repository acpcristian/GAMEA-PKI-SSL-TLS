# 33. Umbral de vencimiento a 15 días y vencimiento natural de certificados anteriores (2026-12-28)

> **Estado: cambio preparado y validado localmente; despliegue en producción
> pendiente de acceso/ventana en `srv-sslpanel`.**
> Clase **B/C** (umbral de aviso del panel y scripts operativos de solo lectura;
> requiere reconstruir y recrear el contenedor del panel con rollback).
> Commit del cambio: `fc468ae` (`fix(umbral): avisar vencimiento a 15 dias y
> mantener critico en 7`).
> No se modificaron PostgreSQL, la CRL, `ca.json` ni la CA; **no se revocó
> ningún certificado**. Las tres emisiones antiguas del portal siguen su curso
> y vencerán naturalmente entre el 2027-01-08 y el 2027-01-11.

---

## 1. Objetivo

Revisar el umbral de «por vencer» del panel, que marcaba como `expiring` un
certificado recién emitido de 30 días, y dejar documentado que los certificados
antiguos del portal **no se revocan** sino que vencen naturalmente.

La autorización del operador fue ejecutar los pasos convenientes cuidando que
no se rompa el sistema ni su funcionamiento. Este documento distingue lo ya
hecho localmente de lo que queda pendiente en el servidor.

## 2. Auditoría del estado previo

### 2.1 Panel

- `auth/app-admin/app.py` clasificaba con `days_left <= 7` como `expiring`
  crítico y `days_left <= 30` como `expiring` con severidad `warning`.
- `auth/app-admin/templates/dashboard.html` repetía el umbral fijo en dos
  lugares: el encabezado de alertas («Por vencer en 30 días o menos») y la
  etiqueta del contador («Por vencer (30 días)»), además de la barra de avance.
- Un certificado de 30 días recién emitido quedaba con ~29 días restantes
  (`int(segundos // 86400)`), por lo que siempre nacía como `expiring`. Esto
  explicaba que el portal nuevo del 2026-12-27 apareciera en alertas desde el
  primer día.

### 2.2 Otros umbrales operativos con el mismo problema

| Archivo | Comportamiento previo | Consecuencia |
|---|---|---|
| `scripts/monitor-salud.sh` | Buckets `0 1 3 7 15 30`; `WARN` hasta 30 días | Un certificado nuevo de 30 días dejaba `state.tsv` en `warn:30` y generaba un aviso diario/por estado |
| `scripts/verificar-inventario-hosts.sh` | `WARN_DAYS=30` por defecto | Los hosts con certificado de 30 días recién emitido quedaban en `WARN` |
| `scripts/preflight-ventana-kernel.sh` | `openssl checkend` a 30 días con `warn` | El preflight avisaba siempre que el portal tuviera un certificado de 30 días |

### 2.3 Renovación y certificados del portal

- El script del portal (`scripts/renovar-certificado-portal.sh`) renueva cuando
  faltan **≤15 días**; el timer corre a diario a las 04:15 UTC.
- El certificado activo del portal es el serial decimal
  `333184618387471913170103077260119473888`
  (`FAA905FAAB73C8FAE936D9F961DF7EE0`), emitido el 2026-12-27T04:25:46Z y con
  vencimiento el 2027-01-26T04:26:46Z.
- Las tres emisiones anteriores siguen **no revocadas**:

| Serial decimal | Serial hex | Vence (UTC) |
|---|---|---|
| `160937101315554223837032482569128717912` | `79135BB6D6C4D1A5A507E3ADD3A32E58` | 2027-01-08T04:20:46Z |
| `92614342482106927854897553409677746732` | `45ACDFA0C0091A2436B822A29DC0622C` | 2027-01-09T17:47:58Z |
| `298036346518290325296776895091163522316` | `E037B661A6A1CEE72B0E16F59F4BE50C` | 2027-01-11T03:13:35Z |

La decisión de no revocarlas ya fue documentada en `docs/32`; se mantiene sin
cambios.

## 3. Decisión de umbral

Política adoptada:

- **Aviso (`expiring`, `warning`):** `days_left <= EXPIRY_WARN_DAYS`, con valor
  por defecto **15 días**.
- **Crítico (`expiring`, `critical`):** `days_left <= EXPIRY_CRIT_DAYS`, con
  valor por defecto **7 días**.
- **Activo (`active`):** más de 15 días restantes.

Motivos:

1. Un certificado nuevo de 30 días queda `active` durante sus primeros ~15
   días, en lugar de alertar desde la emisión.
2. El aviso a 15 días coincide con el momento en que el portal ya es elegible
   para renovación; si el timer fallara, queda una ventana de aviso antes del
   nivel crítico de 7 días.
3. El umbral crítico de 7 días se conserva sin cambios.
4. Los umbrales son configurables (`EXPIRY_WARN_DAYS`, `EXPIRY_CRIT_DAYS`) y la
   aplicación falla cerrada si `EXPIRY_WARN_DAYS < EXPIRY_CRIT_DAYS`.

## 4. Cambios realizados (commit `fc468ae`)

- `auth/app-admin/app.py`:
  - nuevas variables `EXPIRY_WARN_DAYS=15` y `EXPIRY_CRIT_DAYS=7` con
    validación al arranque;
  - clasificación de certificados usando los umbrales configurados;
  - umbrales efectivos expuestos en `thresholds` de `/admin/api/system/health`
    (dentro de `inventory`) y `/admin/api/inventory`;
  - el dashboard recibe `expiry_warn_days` desde la configuración.
- `auth/app-admin/templates/dashboard.html`:
  - encabezado y etiqueta del contador usan el umbral servido por el backend;
  - `EXPIRY_WINDOW_DAYS` se renderiza con `{{ expiry_warn_days|tojson }}` y la
    barra de avance usa ese valor (sin `30` fijo).
- `auth/app-admin/docker-compose.yml`: variables explícitas
  `EXPIRY_WARN_DAYS: '15'` y `EXPIRY_CRIT_DAYS: '7'`.
- `auth/app-admin/README.md`: documentación de umbrales y de su exposición en
  la API.
- `auth/app-admin/tests/test_app.py`:
  - prueba de frontera con certificados de 30, 16, 15, 8 y 7 días;
  - verificación de `thresholds` en salud e inventario;
  - aserciones del dashboard para el texto y el valor renderizado.
- `scripts/monitor-salud.sh`: buckets de vencimiento normal `0 1 3 7 15`
  (`WARN <=15`; `FAIL <=7`), sin bucket de 30.
- `scripts/verificar-inventario-hosts.sh`: `WARN_DAYS` por defecto `15`.
- `scripts/preflight-ventana-kernel.sh`: aviso de certificado del portal a
  `<=15 días` (el fallo crítico a `<=7 días` no cambia).

No se tocaron la CA, PostgreSQL, la CRL, el portal ni certificados.

## 5. Validación local realizada

- `python -m unittest tests.test_app -q`:
  `Ran 20 tests ... OK (skipped=1)` (`TEST_APP_RC=0`).
- `python -m unittest tests.test_admin_v3 -q`:
  `Ran 4 tests ... OK` (ejecutado en proceso separado; en Windows `discover`
  conjunto comparte estado de módulo entre suites, comportamiento previo).
- Script renderizado del dashboard extraído con la aplicación Flask y
  `node --check`: `NODE_CHECK_RC=0`; el HTML renderizado contiene
  `var EXPIRY_WINDOW_DAYS = 15;`.
- `python -m py_compile` sobre `app.py` y `test_app.py`: OK.
- `git diff --check`: sin errores.
- `bash -n scripts/monitor-salud.sh scripts/preflight-ventana-kernel.sh
  scripts/verificar-inventario-hosts.sh` (Git Bash): `BASH_SYNTAX_OK`.
- Prueba de frontera de `cert_bucket` del monitor: 30/16 → sin bucket,
  15/8 → `15`, 7 → `7`, 1 → `1`, 0 → `0` (`MONITOR_THRESHOLD_OK`).
- Validación de configuración inválida (`EXPIRY_WARN_DAYS=5`,
  `EXPIRY_CRIT_DAYS=7`): el proceso sale con código 1 y mensaje
  `EXPIRY_WARN_DAYS=5 debe ser >= EXPIRY_CRIT_DAYS=7`.

## 6. Despliegue en producción (pendiente)

El 2026-12-28 no hubo acceso SSH operativo desde la estación de trabajo (no se
dispuso de la credencial temporal y la clave de root fue rechazada). Por eso el
contenedor de producción sigue con la imagen anterior y `/root/gamea-pki` sigue
en `c3d5cf7` hasta que el administrador ejecute la ventana.

Procedimiento exacto, en `srv-sslpanel`:

```bash
cd /root/gamea-pki

# 1. Preservar y verificar estado local; no borrar scripts/__pycache__/ ni ssh-backup/
git status --short
git fetch origin
git merge --ff-only origin/main
git log -2 --oneline

# 2. Sintaxis de los scripts modificados
bash -n scripts/monitor-salud.sh scripts/preflight-ventana-kernel.sh scripts/verificar-inventario-hosts.sh

# 3. Preflight del panel (solo lectura) y despliegue controlado con rollback
sudo bash auth/scripts/desplegar-app-admin.sh
sudo CONFIRM_DEPLOY=YES bash auth/scripts/desplegar-app-admin.sh --apply

# 4. Validación del panel
sudo bash auth/scripts/validar-app-admin.sh

# 5. Comprobar variables y marcador de plantilla en el contenedor
docker inspect -f 'status={{.State.Status}} health={{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' gamea-pki-admin
docker exec gamea-pki-admin printenv EXPIRY_WARN_DAYS EXPIRY_CRIT_DAYS
docker exec gamea-pki-admin sh -lc "grep -c 'expiry_warn_days' /app/templates/dashboard.html"

# 6. Verificación del monitor y actualización de su estado (clase B)
sudo bash scripts/monitor-salud.sh --dry-run
sudo systemctl start gamea-pki-monitor.service
systemctl show gamea-pki-monitor.service -p Result -p ExecMainStatus
```

Resultados esperados:

- `desplegar-app-admin.sh --apply` con `APPLY_RC=0` y directorio de respaldo
  `/var/backups/gamea-pki/app-admin-<timestamp>/`; anotar la imagen de rollback
  `gamea-pki-admin:rollback-<timestamp>`.
- Contenedor `healthy`; `EXPIRY_WARN_DAYS=15`, `EXPIRY_CRIT_DAYS=7`.
- `validar-app-admin.sh`: `OK=30 WARN=0 FAIL=0`.
- `/admin/api/system/health` e `/admin/api/inventory` (con sesión 2FA o
  verificación interna autorizada) exponen:
  `thresholds: {"expiring_days": 15, "critical_days": 7}`.
- Inventario visible del panel: el certificado nuevo del portal debe figurar
  `active`; las tres emisiones antiguas deben figurar `expiring` con severidad
  `warning` mientras les queden entre 8 y 15 días, y luego `expiring` crítica
  al entrar en `<=7` días; el resumen conserva `expired` sin degradar la salud.
- `monitor-salud.sh --dry-run`: el certificado del portal (30 días) ya no debe
  generar un `WARN` por sí solo; no debe aparecer `umbral 30` en el estado
  nuevo. Tras `systemctl start`, el estado `warn:30` anterior debe resolverse y
  quedar en `ok` (o en el estado que corresponda a otros controles).

### Rollback

- **Panel:** usar la imagen de rollback que imprimió `--apply`:
  ```bash
  docker tag gamea-pki-admin:rollback-<timestamp> gamea-pki-admin:local
  docker compose -f /root/gamea-pki/auth/app-admin/docker-compose.yml up -d --force-recreate
  ```
  El cambio no altera datos ni volúmenes; el respaldo de `--apply` se conserva.
- **Scripts:** `git revert fc468ae` en el repositorio, `git pull --ff-only` y
  volver a ejecutar la verificación; no hay estado persistente afectado salvo
  el historial del monitor (que registra la transición).

## 7. Vencimiento natural de los certificados anteriores

No se revoca ni elimina ninguno de los tres certificados antiguos. Su plan es:

1. Permanecen en `x509_certs` y en el panel como `expiring` hasta su fecha de
   vencimiento.
2. Al pasar su `notAfter` (2027-01-08, 2027-01-09 y 2027-01-11) pasan a
   `expired` con severidad `critical`; siguen presentes en alertas e inventario
   histórico y **no degradan** `/api/system/health` (comportamiento ya probado
   por `test_vencidos_historicos_no_degradan`).
3. Traefik debe seguir sirviendo el certificado vigente
   `333184618387471913170103077260119473888`, renovado por el timer antes del
   2027-01-26.
4. La CRL no cambia por estos vencimientos porque los seriales no fueron
   revocados.

Verificación de solo lectura recomendada después del 2027-01-11 (por ejemplo,
desde el panel con sesión 2FA o consultando el inventario):

```bash
# En el panel, con sesión válida, revisar /admin/api/inventory?status=expired
# y confirmar que los tres seriales antiguos figuran expired y no revoked.
```

Si en el futuro se decidiera retirar los registros históricos o revocarlos
antes de su vencimiento, sería una acción clase D separada, con respaldo
verificado y autorización expresa; no forma parte de este cambio.

## 8. Riesgos y siguiente paso

- **Riesgo del cambio:** bajo; solo afecta clasificación/avisos y etiquetas del
  panel y umbrales de scripts de lectura. El despliegue recrea el contenedor
  del panel con respaldo e imagen de rollback.
- **Riesgo si el despliegue se retrasa:** el panel seguirá mostrando el umbral
  anterior de 30 días y el monitor mantendrá el `WARN` de 30 días; los
  certificados nuevos de 30 días seguirán apareciendo como `expiring`. No hay
  impacto en la CA ni en la validez de los certificados.
- **Siguiente paso:** ejecutar la ventana de la sección 6 y registrar en este
  documento la fecha/hora UTC, el directorio de respaldo, la imagen de rollback,
  el resultado de `validar-app-admin.sh` y la salida de `monitor-salud.sh`.
