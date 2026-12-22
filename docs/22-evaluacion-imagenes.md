# 22. Evaluación de imágenes de contenedores

> Fecha de evaluación inicial: 2026-12-18 (UTC).
> Clasificación: evaluación **A**; la ventana de actualización del portal y
> PostgreSQL fue clase **C** y se ejecutó el 2026-12-18 (§7). La evaluación
> inicial no modificó imágenes ni compose.
> Actualización 2026-12-21: el escáner nativo de Coolify completó los tres
> escaneos y se fijaron los digests pendientes en el repositorio (§8). La
> ventana de `step-ca` queda planificada en §9, sin ejecutar.

## 1. Método

- Coolify MCP confirmó el 2026-12-18 que el scanner del servidor quedó en
  estado `ready` (`scanner_built_at=2026-12-17T06:19:49+00:00`) y que la app
  `gamea-step-ca` seguía en `not_checked`. El escaneo nativo de Coolify no se
  disparó sin un redeploy.
- Para evitar reiniciar producción se ejecutó un análisis manual offline con
  **Grype 0.121.0**, usando las imágenes `anchore/grype` y
  `anchore/syft` ya presentes en el host y la base de vulnerabilidades del
  propio scanner (`coolify-grype-db`, schema `v6.1.11`, compilada el
  `2026-12-17T06:19:49Z`) montada en solo lectura.
- Los contenedores de escaneo se ejecutaron con `--network none` y fueron
  retirados al terminar; no se expusieron secretos ni se modificó la base de
  datos del scanner.
- Se escanearon las 11 imágenes únicas de los contenedores en ejecución
  (incluye CA, portal, panel admin, Authelia, PostgreSQL, Redis, Coolify,
  Traefik, Sentinel y BusyBox).
- Los conteos son de **IDs únicos de vulnerabilidad por imagen**; un mismo
  CVE puede aparecer en varias imágenes y en varios paquetes. El resultado es
  una instantánea de la base del 2026-12-17, no un análisis de explotabilidad
  ni de configuración.

## 2. Resumen por imagen

| Imagen | Base | Críticas | Altas | Medias | Bajas | Otras | Corregibles C / H / M |
|---|---|---:|---:|---:|---:|---:|---|
| `gamea-step-ca:af2b9434899a38816a2b7d3b2f68e4c88e6f9b34` | Alpine | 28 | 119 | 68 | 8 | 2 | 28 / 114 / 57 |
| `gamea-pki-portal:af2b9434899a38816a2b7d3b2f68e4c88e6f9b34` | Alpine | 22 | 100 | 79 | 16 | 1 | 12 / 73 / 61 |
| `gamea-pki-admin:local` | Debian 12 slim | 4 | 40 | 96 | 19 | 47 | 0 / 6 / 23 |
| `postgres:16-alpine` | Alpine | 0 | 5 | 4 | 0 | 0 | 0 / 4 / 4 |
| `postgres:15-alpine` (Coolify DB) | Alpine | 0 | 2 | 0 | 0 | 0 | 0 / 1 / 0 |
| `redis:7-alpine` (Coolify) | Alpine | 1 | 12 | 6 | 2 | 0 | 1 / 12 / 3 |
| `authelia/authelia:4.39.28` | Ubuntu | 0 | 16 | 27 | 2 | 0 | 0 / 13 / 17 |
| `coollabsio/coolify:4.7.12` | Alpine | 0 | 4 | 10 | 2 | 0 | 0 / 4 / 3 |
| `coollabsio/sentinel:1.1.10` | Alpine | 0 | 12 | 6 | 0 | 0 | 0 / 12 / 3 |
| `traefik:v3.8` | Alpine | 1 | 16 | 7 | 1 | 0 | 1 / 16 / 4 |
| `busybox:musl` (error pages) | BusyBox | 0 | 3 | 0 | 0 | 0 | 0 / 0 / 0 |

«Otras» agrupa `Negligible` y `Unknown`.

## 3. Hallazgos principales

### 3.1 `gamea-step-ca` (crítico)

- **28 vulnerabilidades críticas únicas, todas con versión corregida
  disponible**; **114/119 altas** también corregibles.
- Afectan principal, pero no exclusivamente, a paquetes del sistema Alpine
  (`curl`/`libcurl`, `openssl`/`libssl`, `brotli`, `zlib`) y a módulos Go
  compilados dentro de la imagen (`golang.org/x/crypto`, `golang.org/x/net`,
  `pgx`, `stdlib`).
- Ejemplos de críticas: `CVE-2026-10536` (curl), `CVE-2026-31789` y
  `CVE-2026-34182` (OpenSSL), `CVE-2026-4738` (zlib),
  `GHSA-89gr-r52h-f8rx` (`golang.org/x/crypto`).
- La imagen se construye desde `smallstep/step-ca:0.30.2`. Un `apk upgrade`
  por sí solo no corrige los módulos Go embebidos; se debe evaluar una
  versión upstream actualizada o reconstruir el binario con dependencias
  corregidas, conservando `ca.json`, volumen y provisión actuales.
- Es la imagen de mayor prioridad junto con el portal, aunque el puerto de la
  CA está restringido por firewall.

### 3.2 `gamea-pki-portal` (crítico)

- **22 únicas críticas (12 corregibles) y 100 altas (73 corregibles)**.
- La mayoría proviene de la base `nginx:1.27-alpine`: OpenSSL
  `3.3.3-r0`, `curl` `8.12.1-r1`, `libxml2`, `zlib`, `brotli`, entre otros.
  Ejemplos: `CVE-2025-15467`, `CVE-2025-9230`, `CVE-2026-8924` y
  `CVE-2026-4738`.
- `nginx:1.27-alpine` es una rama antigua para la fecha de evaluación; se
  recomienda pasar a una rama soportada de nginx, reconstruir el portal y
  fijar el digest de la base.
- El portal es la cara pública del servicio; esta actualización debe
  priorizarse en ventana con prueba de HTTP/HTTPS y rollback.

### 3.3 `gamea-pki-admin` (crítico sin corrección disponible)

- 4 críticas únicas, todas **sin versión corregida** en la base:
  - `CVE-2025-7458` (`libsqlite3-0`, `wont-fix`);
  - `CVE-2026-151128` y `CVE-2026-151129` (`perl-base`, `not-fixed`);
  - `CVE-2026-5450` (`libc6`/`libc-bin`, `wont-fix`).
- Además hay 40 altas, con 6 corregibles, y 96 medias, con 23 corregibles.
- La base está fijada por digest a `python:3.12-slim-bookworm`; reconstruir con
  un digest actualizado puede resolver las altas/medias de Debian, pero no
  las cuatro críticas marcadas sin fix. Evaluar si `perl-base`, `sqlite3` y
  `libc` son necesarios en la imagen final o si conviene una base más
  mínima/hardened en una ventana posterior.
- El panel está detrás de Authelia; el riesgo está acotado por ese control,
  pero no eliminado.

### 3.4 Plataforma Coolify y proxies

- `redis:7-alpine` y `traefik:v3.8` comparten `CVE-2026-4738` (zlib) crítica
  y corregible; también tienen altas corregibles (12 y 16 respectivamente).
- `postgres:16-alpine`: 5 altas (4 corregibles), principalmente `krb5-libs` y
  `busybox`; `postgres:15-alpine` (DB de Coolify): 2 altas (1 corregible).
- `authelia/authelia:4.39.28`: sin críticas, 16 altas (13 corregibles),
  mayormente Go `stdlib`/dependencias; 27 medias (17 corregibles).
- `coollabsio/coolify:4.7.12`: 4 altas y 10 medias, la mayoría corregibles;
  `coollabsio/sentinel:1.1.10`: 12 altas corregibles.
- `busybox:musl`: 3 altas sin fix reportado; solo se usa en páginas de error
  del proxy.

## 4. Plan propuesto (sin ejecutar en esta evaluación)

1. **Ventana de actualización de imágenes** (clase C, con respaldo y prueba
   de rollback):
   - reconstruir `gamea-pki-portal` con una base nginx soportada y fijar
     digest;
   - evaluar actualización upstream de `smallstep/step-ca` o rebuild con
     versiones corregidas; probar `/health`, emisión y acceso a datos antes de
     reemplazar;
   - actualizar `postgres:16-alpine`, `authelia`, `redis`, `traefik` y
     Coolify/Sentinel con etiquetas vigentes y digest fijado; validar
     compatibilidad de Coolify antes.
2. Para `gamea-pki-admin`, actualizar el digest base y evaluar una base más
   mínima; no prometer corrección de las 4 críticas sin fix.
3. Reejecutar Grype sobre las imágenes nuevas y comparar conteos; solo
   entonces cambiar tags flotantes a digests en `docker-compose.yml` y
   archivos equivalentes.
4. No tocar `ca.json`, política, CRL ni certificados en esta evaluación.
5. Después de un redeploy controlado, verificar si Coolify completa el
   escaneo nativo de la app; el escaneo manual queda como evidencia de
   referencia.

## 5. Evidencia

- Coolify MCP: `scanner_state=ready`, app `status=running:healthy`,
  `security.status=not_checked`.
- Grype `0.121.0`; DB `v6.1.11`, `Built: 2026-12-17T06:19:49Z`, estado
  `valid`; escaneo offline de las 11 imágenes en ejecución.
- La clave SSH temporal de `root` se usó para la ventana y se retiró al cierre; no se dejó acceso adicional.

## 6. Actualizaciones upstream verificadas (Docker Hub, 2026-12-18)

Consulta de solo lectura a Docker Hub; no se descargaron ni desplegaron
imágenes. Los digests son los publicados para los tags indicados al momento
de la consulta.

| Imagen actual | Tag/digest disponible | Observación |
|---|---|---|
| `nginx:1.27-alpine` (portal) | `nginx:1.30.9-alpine` · `sha256:83cc137be6094da4a311e2882a048eb15d463ff06250f4c05dd611d27468bdce` | Rama más nueva; reconstruir portal y probar HTTPS/HTTP |
| `smallstep/step-ca:0.30.2` | `smallstep/step-ca:0.31.0` · `sha256:6ff9152b060fda4002b866be24f483d2ec306e73ddcf5be7a6b0dea0c4da296a` | Release nueva del 2026-12-16; revisar notas y probar CA antes de reemplazar |
| `postgres:16-alpine` | `postgres:16-alpine` · `sha256:e7642ac3e515e24afb33f63eb6a21f3326e4c0ae6110129f5ef206ee48502c93` | Digest más reciente al 2026-12-17; actualizar y fijar |
| `traefik:v3.8` | `traefik:v3.8` · `sha256:1701c98c915dcfb1e7b38d2aac9b0ac9e0383c7f6fbc5a41bea5a8b5bef183ec` (o `v3.8.3`) | Actualización disponible; coordinar con Coolify |
| `busybox:musl` | `busybox:musl` · `sha256:d08c8fa1bd2ff48a2e28bab531d5076edf66eed42730a526557206210ebe529c` | Solo páginas de error del proxy; baja prioridad |
| `coollabsio/sentinel:1.1.10` | `coollabsio/sentinel:1.2.7` · `sha256:3bd3759041c608b9c9c827762e013e0a024d4b7ee74a24d54c51b26a61aaf9b0` | Verificar compatibilidad/gestión desde Coolify antes de cambiar |
| `postgres:15-alpine` | Mismo digest que el local | Sin actualización upstream observada; reportar a Coolify |
| `redis:7-alpine` | Mismo digest que el local | Sin actualización upstream observada; el CVE crítico de zlib sigue pendiente |
| `authelia/authelia:4.39.28` | Mismo digest que el local | Sin tag más nuevo observado; no hay remediación upstream inmediata para las altas Go |
| `coollabsio/coolify:4.7.12` | Mismo digest que el local | Ya es la versión observada más reciente |
| `python:3.12-slim-bookworm` | Mismo digest que el local | La base fijada ya coincide con el digest vigente; las 4 críticas de Debian siguen sin fix |

Notas de ejecución:

- `portal/Dockerfile` y `ca/Dockerfile` podrían fijar tag + digest una vez
  probados; `docker-compose.yml` podría fijar `postgres:16-alpine` por digest
  en la misma ventana.
- No se modificaron los Dockerfiles ni el compose en esta evaluación.
- La ventana de actualización sigue siendo clase **C** y requiere respaldo
  fresco, prueba de emisión/HTTPS, escaneo posterior y rollback.
- Al haberse retirado la clave temporal de `root`, el agente no tiene acceso
  SSH para ejecutar el rebuild/redeploy; el operador debe habilitar una clave
  temporal o ejecutar los comandos de la ventana.

## 7. Ventana ejecutada 2026-12-18 (portal y PostgreSQL)

Autorización del operador: continuar con la mejor opción, con respaldo previo y
sin tocar `ca.json`, política, CRL ni certificados. La actualización de
`step-ca` se mantuvo fuera de esta ventana.

### 7.1 Respaldo y preflight

- `systemctl start gamea-pki-backup.service` (13:35:25–13:35:28Z) generó
  `gamea-stepca-20261218-133525.tar.gz.gpg` (59 802 B).
- Verificación: `sha256sum -c` OK; `scripts/verificar-respaldo.sh --restore-test`
  OK (`provisioners=2`); advertencia esperada por ausencia de `db.sqlite3-wal`.
- Copia externa en `D:\respaldo`; SHA-256 remoto/local
  `d95ffab7…1109125` coincide.
- Preflight: 0 unidades systemd fallidas; contenedores `gamea-*` sanos.

### 7.2 Portal

- `portal/Dockerfile`: base fijada a
  `nginx:1.30.9-alpine@sha256:83cc137be6094da4a311e2882a048eb15d463ff06250f4c05dd611d27468bdce`
  (commit `01568ff`).
- Prueba previa en host (imagen candidata, puerto local 18080): `/` 200 y
  `/1.0/` 404. Grype sobre la candidata: 1 crítica, 3 altas, 1 media (crítica y
  altas corregibles; crítica `CVE-2026-4738`).
- Desplegado por Coolify MCP `lar0lyz1eekr76gzdprx59vy` (13:38:47–13:40:29Z).
  Coolify registró un segundo despliegue del mismo commit
  `uuub4jbjs31aj8copdkvxrhx` (13:41:17–13:42:10Z; `is_mcp=false`): revisar si
  se repite y deshabilitar auto-deploy si corresponde.
- Contenedores finales: `...-20261218T134132` (portal, CA, PostgreSQL).

### 7.3 PostgreSQL

- `docker-compose.yml` usa `postgres:16-alpine` sin digest; el redeploy recreó
  el contenedor con el digest vigente
  `sha256:e7642ac3e515e24afb33f63eb6a21f3326e4c0ae6110129f5ef206ee48502c93`.
- Grype posterior: 0 críticas, 2 altas (`CVE-2026-38753`, `CVE-2026-38755`;
  1 con fix), frente a 5 altas de la instantánea inicial.
- Pendiente: fijar el digest en `docker-compose.yml` para evitar cambios
  automáticos en futuros redeploys.

### 7.4 Validación posterior (2026-12-18T13:53:51Z)

- `systemctl --failed`: 0 unidades.
- `gamea-pki-portal`, `gamea-step-ca`, `gamea-step-db`, `gamea-pki-admin` y
  `gamea-authelia`: todos `healthy`.
- Portal: HTTP 200, HTTPS 200, `/1.0/` 404, `roots.pem` 200.
- CA: `/health` 200 `{"status":"ok"}`; `/admin/` 302; `root_ca_key` ausente;
  `intermediate_ca_key` presente; PostgreSQL `pg_isready` acepta conexiones.
- Grype portal posterior: 1 crítica (`CVE-2026-4738`), 3 altas (corregibles),
  1 media. No se reescaneó la CA: conserva base `0.30.2` y el resultado inicial
  de §3.1.

### 7.5 Rollback y pendientes

- Rollback del portal/stack: redeploy del commit anterior `af2b943` (deploy
  `qaptj5vtc7izjgcoshjkxho5`) o rollback de Coolify; si hubiera afectación de
  datos, restaurar `gamea-stepca-20261218-133525.tar.gz.gpg` con el
  procedimiento de `docs/11`.
- Pendientes: (a) evaluar `smallstep/step-ca:0.31.0` en ventana separada con
  prueba de emisión y rollback; (b) fijar digests de PostgreSQL y CA; (c)
  revisar el segundo despliegue automático; (d) rotar la contraseña de
  `certificado`; (e) retirar la clave SSH temporal de `root` al cierre de la
  ventana.

## 8. Verificación de estado 2026-12-21 (solo lectura, clase A)

Consulta por Coolify MCP desde la estación del operador; no se reinició nada ni
se modificó configuración de la plataforma. Los únicos cambios de esta ronda
son de repositorio (digests, ver §8.4).

### 8.1 Escaneo nativo de Coolify: completado

El pendiente «escáner nativo sigue `not_checked`» queda cerrado. Coolify
ejecutó el escaneo de las tres imágenes del stack:

| Imagen | Escaneada (UTC) | Estado | Resultado |
|---|---|---|---|
| `…_gamea-pki-portal:01568ffe…` | 2026-12-21T02:14:09Z | `ok` | sin hallazgos reportados |
| `…_gamea-step-ca:01568ffe…` | 2026-12-21T02:16:36Z | `update_available` | 58 problemas: 11 críticas, 47 altas, 0 medias; 1 marcada como explotada (`exploited_count=1`, `any_exploited=false`) |
| `postgres:16-alpine` | 2026-12-21T02:18:59Z | `ok` | sin hallazgos reportados |

Notas:

- El estado `ok` del portal **no contradice** el Grype manual de §7.4 (1
  crítica `CVE-2026-4738`): son motores, bases y criterios distintos. Se
  conserva el resultado manual como referencia y el nativo como señal de
  plataforma.
- La CA sigue siendo el recurso con mayor deuda técnica. Las acciones que
  propone el escáner son de dos tipos:
  - paquetes Alpine: `brotli-libs 1.2.0-r0 → 1.2.1-r0`, `libcrypto3`/`libssl3`
    `3.5.5-r0 → 3.5.8-r0`, `curl`/`libcurl` `8.17.0-r1 → 8.23.0-r0`;
  - módulos Go embebidos: `stdlib 1.26.1 → 1.26.9+`, `golang.org/x/crypto
    v0.49.0 → 0.52.0+`, `golang.org/x/net v0.52.0 → 0.60.0+`,
    `google.golang.org/grpc → 1.83.1+`, `pgx/v5 v5.8.0 → 5.9.0+`,
    `klauspost/compress → 1.20.2+`, `go-jose/v3 → 3.0.5+`, `go-jose/v4 →
    4.1.6+`, `go-chi/chi/v5 → 5.3.0+`.
- `CVE-2026-111497` (brotli, `brotli-libs`) figura como KEV con EPSS 0.99999.
  Está corregida en `1.2.1-r0`, por lo que **un `apk upgrade` en la imagen de la
  CA la resuelve**; los módulos Go requieren una base upstream más nueva o un
  rebuild del binario.

### 8.2 Deriva de versiones de plataforma (tags flotantes)

Sin ventana documentada, la plataforma avanzó sola:

| Componente | `docs/14`/§7 (2026-12-18) | Observado 2026-12-21 |
|---|---|---|
| Coolify | `4.7.12` | `4.7.13` |
| Traefik (detectado) | `3.8.1` | `3.8.3` |
| Docker Engine | `29.10.1` | `29.10.1` (sin cambio) |
| Docker Compose | `5.8.1` | `5.8.1` (sin cambio) |

Esto confirma el riesgo de los tags flotantes (`traefik:v3.8`, imágenes de
Coolify/Sentinel): la plataforma se actualizó sin cambio en el repositorio ni
ventana registrada. Refuerza la decisión de fijar digests en lo que sí
controlamos (portal, CA, PostgreSQL) y de tratar Traefik/Coolify como cambios
gestionados por la plataforma, documentando cada deriva observada.

### 8.3 Segundo despliegue `uuub4…`: explicado y sin repetición

- `2026-12-18T13:41:13Z` — evento `ui.application.updated`, campo modificado
  `docker_compose`, navegador del operador (Chrome, IP de la estación).
- `2026-12-18T13:41:17Z` — `ui.application.deployed` → despliegue
  `uuub4jbjs31aj8copdkvxrhx` (`is_webhook=false`, `is_api=false`,
  `is_mcp=false`).
- No fue auto-deploy por git ni webhook: fue una **edición del compose desde la
  interfaz de Coolify** seguida del redeploy que la propia UI dispara al
  guardar.
- Entre el 2026-12-18T13:41Z y el 2026-12-21T12:32Z no hubo despliegues
  nuevos (el historial sigue con 33 despliegues y el último es `uuub4…`), por
  lo que **no hay auto-deploy en bucle** y no procede deshabilitar nada.
- Riesgo derivado: el compose guardado en Coolify pudo quedar distinto del
  `docker-compose.yml` del repositorio. Debe verificarse antes del próximo
  despliegue (ver §8.5).

### 8.4 Digests fijados en el repositorio (clase B)

| Archivo | Antes | Después |
|---|---|---|
| `docker-compose.yml` | `postgres:16-alpine` | `postgres:16-alpine@sha256:e7642ac3e515e24afb33f63eb6a21f3326e4c0ae6110129f5ef206ee48502c93` |
| `ca/Dockerfile` | `smallstep/step-ca:0.30.2` | `smallstep/step-ca:0.30.2@sha256:a2b17872915c193259b75a5474c398326f41bd199f0842093e52cf4182bc8270` |

Ambos digests son los vigentes en Docker Hub al 2026-12-21 y coinciden con lo
ya desplegado (PostgreSQL recreado el 2026-12-18 con `e764…`; el tag `0.30.2`
no se republicó desde 2026-03-23). El cambio no altera la imagen en ejecución:
solo evita que un futuro redeploy arrastre otra versión sin decisión. Reversión:
quitar el sufijo `@sha256:…` de la línea correspondiente.

### 8.5 Upstream re-verificado (Docker Hub, 2026-12-21)

| Imagen | Tag | Digest | Observación |
|---|---|---|---|
| `smallstep/step-ca` | `0.31.0` | `sha256:6ff9152b060fda4002b866be24f483d2ec306e73ddcf5be7a6b0dea0c4da296a` | Sigue siendo la última **estable**; `0.31.1-rc1` solo existe como prerelease |
| `postgres` | `16-alpine` | `sha256:e7642ac3…` | Sin cambio desde el 2026-12-17 |
| `nginx` | `1.30.9-alpine` | `sha256:83cc137b…` | Sin cambio; el portal ya está fijado a este digest |

Pendientes que permanecen abiertos (al 2026-12-21):

1. Verificar que el `docker_compose` guardado en Coolify sea idéntico al del
   repositorio (clase A, requiere `read:sensitive` o revisión en la UI).
2. Ventana de `step-ca` 0.30.2 → 0.31.0 (§9).
3. Rotar la contraseña del provisioner `certificado` (clase C, en host).
4. Confirmar en host el retiro de la clave SSH temporal de `root` usada el
   2026-12-18 (§7.5 la deja como pendiente y §5 la da por retirada; falta
   evidencia única).

### 8.6 Cierre de pendientes de §8.5 (2026-12-22)

- **(2) Ventana `step-ca 0.31.0`: ejecutada** (`ea2107a`, deploy
  `pddsn5rcm…`); resultados en §9.5 y `docs/23` §11. El escaneo nativo
  posterior se completó el 2026-12-22 02:38–02:43Z (CA `update_available`,
  9 C / 37 H únicas; portal y PostgreSQL `ok`).
- **(3) Rotación de passphrase: ejecutada** sobre el provisioner real
  `clientes` (no existe `certificado`), conservando `kid` y clave pública;
  emisión y revocación validadas; la passphrase anterior ya no descifra.
- **(4) Clave SSH temporal: verificada y retirada.** Antes de la ventana solo
  estaba la clave de la plataforma `coolify` (`SHA256:tfZ3…`): la clave del
  2026-12-18 ya no estaba. Se añadió la clave de la ventana
  `gamea-pki-admin@ssl.ca` (`SHA256:0+V1…`) y se retiró al cierre; `sshd -t`
  OK y acceso posterior denegado.
- **(1) Paridad del `docker_compose` en Coolify:** sigue pendiente; no se
  ejecutó (paso 2 no autorizado / requiere `read:sensitive`).

## 9. Ventana `step-ca` 0.30.2 → 0.31.0 (clase C, **ejecutada 2026-12-22**)

Objetivo: reducir la deuda de la CA (58 hallazgos, 11 críticas, 1 KEV) sin
tocar `ca.json`, política, CRL ni certificados ya emitidos. Requiere
autorización expresa, respaldo verificado y acceso SSH temporal.

Runbook completo, comandos y plantilla de evidencia: **`docs/23`**. Estado:
**ejecutada 2026-12-22 02:12–02:31 UTC**; la candidata se preparó en la rama
`ventana/step-ca-0.31.0` (`af2d0fb`) y se aplicó a `main` por cherry-pick
(`ea2107a`, base `0.31.0@sha256:6ff915…` + `apk upgrade`). Evidencia completa
en `docs/23` §11.

### 9.1 Preflight (obligatorio)

1. Respaldo fresco: `systemctl start gamea-pki-backup.service`; verificar
   `sha256sum -c`, `scripts/verificar-respaldo.sh --restore-test` y copia a
   `D:\respaldo` con hash coincidente.
2. `systemctl --failed` sin unidades fallidas; contenedores `gamea-*` sanos.
3. Línea base funcional: `curl -sS https://ssl.ca.elalto.gob.bo:9000/health`;
   emisión de un certificado de prueba con el provisioner `clientes` y
   revocación del mismo; `step ca provisioner list` con `provisioners=2`.
4. Revisar las notas de release de `step-ca 0.31.0` (cambios de
   configuración/compatibilidad de base de datos).
5. Confirmar que `root_ca_key` sigue ausente.

### 9.2 Construcción de la imagen candidata

1. `ca/Dockerfile`: cambiar la base a
   `smallstep/step-ca:0.31.0@sha256:6ff9152b060fda4002b866be24f483d2ec306e73ddcf5be7a6b0dea0c4da296a`.
2. Añadir `RUN apk upgrade --no-cache` (bajo `USER root`) para incorporar
   `brotli-libs 1.2.1-r0`, `libssl3/libcrypto3 3.5.8-r0` y `curl 8.23.0-r0`.
   Los módulos Go dependen del binario upstream de 0.31.0: no se pueden
   parchear con `apk`.
3. Construir con etiqueta candidata (sin reemplazar la actual) y escanear con
   Grype offline antes de desplegar. Criterio de aceptación planificado: 0
   críticas corregibles con fix y sin regresión de altas. **Resultado real
   (2026-12-22):** no se alcanzó el 0 —quedan 5 críticas en módulos Go
   embebidos del binario upstream (`stdlib go1.26.2`, `x/crypto v0.49.0`,
   `x/net v0.52.0`), 0 en paquetes del SO—; el operador aprobó la excepción y el
   despliegue porque la candidata baja de 61→5 críticas y 297→34 altas y elimina
   el KEV `CVE-2026-111497`.
4. Comparar conteos contra §8.1 y registrar el resultado en este documento
   (§9.5).

### 9.3 Despliegue

1. Desplegar solo si 9.1 y 9.2 están en verde.
2. Validar: `/health` 200, `provisioner list` con 2 provisioners, emisión y
   revocación de un certificado de prueba, conexión a PostgreSQL
   (`pg_isready`), portal HTTP/HTTPS 200, `root_ca_key` ausente e
   `intermediate_ca_key` presente.
3. Ejecutar el monitor (`gamea-pki-monitor.service`) y exigir `FAIL=0`.
4. Reejecutar Grype y el escaneo nativo (redeploy controlado) y anotar ambos.

### 9.4 Reversión

- Revertir `ca/Dockerfile` al digest `0.30.2@a2b178…` y redesplegar el commit
  anterior; el volumen `step_ca_data` y la base PostgreSQL no cambian.
- Si hubiera afectación de datos: restaurar
  `gamea-stepca-20261218-133525.tar.gz.gpg` (o el respaldo fresco de la
  ventana) según `docs/11`.
- Criterio de aborto: cualquier `FAIL` en `/health`, emisión, revocación o
  conexión a la base → rollback inmediato.

### 9.5 Resultados de la ventana (2026-12-22)

- Respaldo: `gamea-stepca-20261222-021233.tar.gz.gpg` (SHA-256 `6c0adf9e…`),
  `sha256sum -c` OK, restore-test `provisioners=2`, copia en `D:\respaldo`
  coincidente; respaldo posterior a la rotación
  `gamea-stepca-20261222-023015.tar.gz.gpg` (SHA-256 `33609eed…`), también
  verificado y copiado.
- Despliegue `pddsn5rcmk4h2qe6pgjtmexq` desde `ea2107a` (fin 02:23:28Z).
  `/health` `ok`, `/version` `0.31.0`, `Admin JWK` (5m) y `clientes` (720h)
  presentes, `pg_isready` OK, portal HTTP/HTTPS 200, `root_ca_key` ausente,
  `intermediate_ca_key` presente, monitor `FAIL=0` (WARN=1).
- Emisión y revocación descartables: seriales `34668560437534477071152698239768249587`
  y `160900076311503699355423769781420368387` (ambos revocados).
- Grype (base 2026-12-21, misma para las tres imágenes):

| Imagen | C | H | M | B |
|---|---|---|---|---|
| Producción `0.30.2` (`01568ff`) | 61 | 297 | 136 | 17 (+6 unknown) |
| Candidata `0.31.0` | 5 | 34 | 12 | 1 |
| Desplegada `0.31.0` (`ea2107a`) | 5 | 34 | 12 | 1 |

- **Residuo aceptado:** las 5 críticas son `GHSA-89gr-r52h-f8rx`,
  `GHSA-f5wc-c3c7-36mc`, `GHSA-rm3j-f69w-wqmq` (`x/crypto`), y `GO-2026-6612`
  repetida en `x/net` y `stdlib`; todas corregibles solo recompilando el
  binario upstream. Seguimiento: actualizar a `0.31.1` estable cuando salga.
- **Escaneo nativo (completado 2026-12-22):** Coolify escaneó las tres imágenes nuevas: portal `ok` (02:43:16Z), PostgreSQL `ok` (02:38:37Z) y CA `update_available` (02:41:03Z). Resumen de la app: **46 problemas (9 C / 37 H), 0 explotados**, frente a 58 (11 C / 47 H) de `01568ff`. El detalle de hallazgos de la CA sigue siendo Go embebido (`x/crypto`, `x/net`, `stdlib`) con fix solo recompilando; el estado `update_available` persistirá hasta `0.31.1` estable. Nota: la API de detalle lista además hallazgos de portal/PostgreSQL pese a su estado `ok` (criterio/deduplicación del escáner); se registra el resumen oficial de la app.
