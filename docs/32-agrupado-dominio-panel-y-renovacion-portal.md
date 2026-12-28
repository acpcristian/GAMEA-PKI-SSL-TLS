# 32. Agrupado por dominio en el panel y renovación automática del portal (2026-12-27)

> **Estado: ejecutada y validada el 2026-12-27 (04:00–04:28 UTC).**
> Clase **C** autorizada por el operador («realizar todos los pasos en base a lo
> veas más conveniente, cuidando que no se rompa el sistema»): agrupación
> visual por dominio en el panel y verificación de la renovación programada del
> certificado TLS del portal. No se modificaron PostgreSQL, la CRL ni la CA; no
> se revocaron certificados.
> Commit del panel: `886dd7c` (`feat(panel): agrupar certificados por dominio en
> resumen e inventario`).
> **Confirmación visual:** 2026-12-28, operador con sesión 2FA real en
> `/admin/`: el dominio aparece agrupado en una sola fila.
> Evidencia de despliegue: `/var/backups/gamea-pki/app-admin-20261227T040025Z/`.

---

## 1. Objetivo y estado previo

1. **Panel:** el inventario y las alertas mostraban una fila por cada emisión
   del mismo dominio. Para `ssl.ca.elalto.gob.bo` había tres filas repetidas
   (tres emisiones históricas del mismo CN). Se pidió mostrar **una sola fila
   por dominio**, conservando las emisiones vigentes en un detalle desplegable.
2. **Portal:** el certificado activo de `ssl.ca.elalto.gob.bo` era el serial
   `298036346518290325296776895091163522316` (`E037B661A6A1CEE72B0E16F59F4BE50C`),
   emitido el 2026-12-12 y con vencimiento el **2027-01-11T03:13:35Z**. Al
   iniciar la ventana restaban menos de 15 días, por lo que el timer diario
   `gamea-pki-portal-tls.timer` debía renovarlo en su siguiente disparo
   (`2026-12-27T04:26:29Z`).
3. **Certificados antiguos:** evaluar si los certificados productivos anteriores
   debían revocarse antes de su vencimiento natural.

Auditoría de solo lectura previa (`2026-12-27T03:58:12Z`):

- Repositorio remoto `/root/gamea-pki` limpio en `40ea42f`, con los no
  rastreados `scripts/__pycache__/` y `ssh-backup/` preservados.
- `gamea-pki-portal-tls.timer` habilitado y activo; siguiente disparo
  `2026-12-27T04:26:29Z`; último disparo (2026-12-26) `success` sin renovación.
- Certificado servido por Traefik idéntico al de disco, SAN
  `DNS:ssl.ca.elalto.gob.bo`.
- Todos los contenedores `gamea-*` sanos; CA `:9000/health` `200`; portal
  `/`, `/health`, `/roots.pem` `200`; `/admin/` sin sesión `302`.

## 2. Certificados productivos y decisión de no revocar

Estado de los tres registros productivos existentes al iniciar la ventana
(todos `revoked=false`, `status=expiring`):

| Serial decimal | Serial hex | Emitido | Vence | Provisioner | Uso observado |
|---|---|---|---|---|---|
| `160937101315554223837032482569128717912` | `79135BB6D6C4D1A5A507E3ADD3A32E58` | 2026-12-09T04:19:46Z | 2027-01-08T04:20:46Z | `Admin JWK` | No encontrado en los directorios de certificados revisados (`/data/coolify/proxy/certs`, `/root/gamea-pki/tls`, `/etc/gamea-pki`, `/etc/ssl/certs`, `/usr/local/share/ca-certificates`) |
| `92614342482106927854897553409677746732` | `45ACDFA0C0091A2436B822A29DC0622C` | 2026-12-10T17:46:58Z | 2027-01-09T17:47:58Z | `clientes` | Copia no servida por Traefik en `/root/gamea-pki/tls/portal.crt` y respaldo `/root/gamea-pki/tls/backup/ssl.ca.elalto.gob.bo.crt.20261212T031335Z` |
| `298036346518290325296776895091163522316` | `E037B661A6A1CEE72B0E16F59F4BE50C` | 2026-12-12T03:12:35Z | 2027-01-11T03:13:35Z | `clientes` | Certificado activo en `/data/coolify/proxy/certs/` hasta la renovación del 2026-12-27 |

**Decisión: no revocar los certificados antiguos.** Motivos:

- No existe incidente de seguridad ni evidencia de uso no autorizado; los
  certificados son válidos y vencen de forma natural entre el 8 y el 11 de
  enero de 2027.
- La revocación modifica la CRL y el estado de la CA (clase D), requiere
  respaldo y autorización separados, y podría invalidar copias de respaldo o
  copias de trabajo conservadas para rollback (por ejemplo, el par anterior en
  `/root/gamea-pki/tls/backup/`).
- El panel seguirá mostrando las emisiones bajo un único dominio; al vencer
  pasarán a `expired` sin intervención destructiva.

No se modificó la base de datos, la CRL ni la CA para esta decisión.

## 3. Cambio del panel: una fila por dominio

Commit `886dd7c`; cambios únicamente en la interfaz web y sus pruebas:

- `auth/app-admin/templates/dashboard.html`:
  - `groupByDomain()` agrupa por `cn` (o primer SAN si faltara) conservando el
    orden de urgencia de la API; calcula estado agregado (prioridad
    `expired` > `revoked` > `expiring` > `active`), vencimiento más próximo y
    provisioners únicos.
  - `emissionLabel()` genera etiquetas como `3 emisiones vigentes` o
    `2 emisiones` según el estado agregado.
  - **Resumen:** la tabla «Certificados que requieren atención» muestra **una
    fila por dominio** con el vencimiento más próximo y la etiqueta de
    emisiones; se conserva la barra de avance para el estado `expiring`.
  - **Inventario:** un dominio con varias emisiones muestra una fila resumen y
    el botón `Ver N emisiones`, que despliega `group-detail` con una entrada
    `<details>` por emisión (serial, vencimiento, estado y detalle técnico
    completo: SAN, serial hexadecimal, huella SHA-256, emisor, fechas,
    provisioner, metadatos). Las emisiones individuales mantienen el botón
    `Ver detalle` original.
  - Todo el contenido sigue renderizándose con nodos de texto (`textContent`),
    sin HTML dinámico, `innerHTML`, estilos en línea ni manejadores en línea;
    compatible con la CSP con nonce.
- `auth/app-admin/tests/test_app.py`: la prueba del dashboard verifica la
  presencia de `groupByDomain`, `renderInventoryGroup`, `group-detail` y
  `emisiones`.
- **Contrato de API sin cambios:** `/api/inventory` sigue devolviendo una
  entrada por emisión; el agrupado es visual y reversible sin migración de
  datos. La paginación de la API puede dividir emisiones en páginas distintas;
  el agrupado opera sobre los elementos de la página cargada (hoy los 4
  registros caben en una página).

## 4. Pruebas previas al despliegue

- `python -m unittest tests.test_app`: `Ran 19 tests`, `OK (skipped=1)`.
- Extracción del script del dashboard y `node --check`: `NODE_CHECK_RC=0`.
- Prueba Node de las funciones puras `groupByDomain`/`emissionLabel` con tres
  emisiones del mismo dominio: `JS_GROUPING_OK groups=1 items=3
  label=3 emisiones vigentes min_days=12`.
- `git diff --check` sin errores.

## 5. Despliegue y validación del panel

Ventana del **2026-12-27T04:00:21–04:01:19Z** sobre `/root/gamea-pki`:

- Avance por fast-forward de `40ea42f` a `886dd7c`; no rastreados preservados.
- Preflight: `PREFLIGHT_RC=0` (12 comprobaciones OK).
- Aplicación: `CONFIRM_DEPLOY=YES bash auth/scripts/desplegar-app-admin.sh
  --apply` → `APPLY_RC=0`.
- Respaldo de la app previa:
  `/var/backups/gamea-pki/app-admin-20261227T040025Z/`.
- Imagen de rollback:
  `gamea-pki-admin:rollback-20261227T040031Z`.
- Imagen desplegada:
  `sha256:3eaeebe0626b5c895b93756c727083bb7f1754a29afba116f5cb165de6e3d3ec`;
  `gamea-pki-admin` en ejecución y `healthy`.
- Externo sin sesión: `/admin/` `302` (Authelia), `/adminX` `200` (portal).
- `auth/scripts/validar-app-admin.sh`: `OK=30 WARN=0 FAIL=0`;
  `Remote-*` en auditoría evidenciado.
- Comprobación interna en `/admin/api/system/health` y
  `/admin/api/inventory`: salud `ok`, `degraded_by=[]`; API con 3 emisiones
  productivas antes de la renovación, `excluded_test=33`, 33 registros `test`
  en clasificación de auditoría; `/data/audit.log` preservado.
- Plantilla desplegada con `function groupByDomain` (`1`),
  `function renderInventoryGroup` (`1`) y `group-detail` (`5`).

## 6. Renovación automática del portal

El timer se ejecutó según su programación, sin forzar el script:

- Inicio: `2026-12-27T04:26:43Z`; mensaje «Certificado por vencer o renovación
  forzada; renovando».
- Emisión con provisioner `clientes` contra la CA `https://ssl.ca.elalto.gob.bo:9000`.
- Fin: `2026-12-27T04:26:49Z`; `Result=success`, `ExecMainStatus=0`,
  `ActiveState=inactive/dead`.
- **Nuevo certificado activo:** serial decimal
  `333184618387471913170103077260119473888`, hex
  `FAA905FAAB73C8FAE936D9F961DF7EE0`; `notBefore=2026-12-27T04:25:46Z`,
  `notAfter=2027-01-26T04:26:46Z`, SAN `DNS:ssl.ca.elalto.gob.bo`; huella
  SHA-256 `FC:C5:FF:EA:7F:46:36:79:AF:A5:78:34:AB:EE:03:7F:55:82:ED:09:91:27:E7:CE:6F:56:2C:8E:11:6B:A3:C3`.
- **Disco y Traefik coinciden:** `/data/coolify/proxy/certs/ssl.ca.elalto.gob.bo.crt`
  y el certificado servido por `openssl s_client` tienen el mismo serial,
  fechas y huella; la clave pública coincide con la privada instalada
  (`cert_key_pair_match=yes`).
- **Respaldos:** se creó el par anterior
  `ssl.ca.elalto.gob.bo.crt.20261227T042647Z` /
  `ssl.ca.elalto.gob.bo.key.20261227T042647Z` (serial `E037…B50C`); se
  conserva también el par del 2026-12-12 (serial `45AC…622C`). No se borró
  ningún respaldo.
- Próximo disparo del timer: **2026-12-28T04:29:59Z**; timer habilitado y
  activo.
- Validación HTTP: portal `/` `200`, `/health` `200`, `/roots.pem` `200`,
  bootstrap HTTP `/roots.pem` `200`, `/admin/` sin sesión `302`, `/adminX`
  `200`; CA `:9000/health` `{"status":"ok"}`.
- Contenedores: todos los `gamea-*` y de plataforma en ejecución/sanos.
- Panel tras la renovación (04:28:12Z): salud `ok`; inventario y alertas con
  **4 emisiones** del mismo CN (la nueva más las tres anteriores no revocadas),
  `excluded_test=33`, sin cambios en PostgreSQL/CRL/CA. La agrupación sigue
  mostrando un solo dominio y las cuatro emisiones quedan en el desplegable.

> Nota histórica: el certificado nuevo dura 30 días y el panel consideraba
> «por vencer» a partir de ≤30 días; por eso aparecía como `expiring` desde el
> primer día (quedaban ~29d 23h al consultarlo). Ese comportamiento no se
> modificó en esta ventana. El 2026-12-28 se revisó y ajustó en el repositorio
> a 15 días de aviso / 7 crítico (commit `fc468ae`; ver `docs/33`),
> desplegado en `srv-sslpanel` el 2026-12-28 (13:30–13:32 UTC).

## 7. Riesgos y reversión

- **Panel:** restaurar la imagen previa y recrear el contenedor:
  ```bash
  docker tag gamea-pki-admin:rollback-20261227T040031Z gamea-pki-admin:local
  docker compose -f /root/gamea-pki/auth/app-admin/docker-compose.yml up -d --force-recreate
  ```
  El cambio es solo de plantilla/pruebas y no altera datos.
- **Portal:** la renovación es atómica y el script restaura automáticamente el
  par anterior si la verificación de Traefik falla. Rollback manual, si se
  necesitara, usando el par
  `/root/gamea-pki/tls/backup/ssl.ca.elalto.gob.bo.{crt,key}.20261227T042647Z`
  instalado en `/data/coolify/proxy/certs/` y `touch` de
  `/data/coolify/proxy/dynamic/custom-certificates.yaml`; esto reintroduciría
  el certificado anterior (válido hasta 2027-01-11). No reiniciar la CA ni
  Traefik.
- **Certificados antiguos:** permanecen sin revocar; si en el futuro se decide
  revocarlos antes del vencimiento, será una ventana clase D con respaldo
  verificado, autorización expresa y revisión de CRL/backups.

## 8. Pendientes y siguiente paso

1. **Hecho 2026-12-28:** el operador confirmó visualmente con sesión 2FA real
   en `https://ssl.ca.elalto.gob.bo/admin/` que el dominio
   `ssl.ca.elalto.gob.bo` aparece agrupado en una sola fila y que el detalle
   desplegable conserva las emisiones.
2. **Desplegado 2026-12-28:** el umbral de «por vencer» se ajustó a 15 días
   de aviso / 7 crítico (commit `fc468ae`, documentación `210cc93`) y se
   desplegó en `srv-sslpanel` a las 13:30–13:42 UTC: `validar-app-admin.sh`
   `OK=30 WARN=0 FAIL=0`, contenedor con `EXPIRY_WARN_DAYS=15` y
   `EXPIRY_CRIT_DAYS=7`, monitor `--dry-run` `FAIL=0 WARN=0` y corrida real
   `Result=success`/`ExecMainStatus=0` con `state.tsv` en `:443 ok`
   (2026-12-28T13:42:27Z, sin `warn:30`). Evidencia en `docs/33` §6.
   **Confirmación visual 2FA del operador (2026-12-28):** `/admin/` confirmado
   con 2FA; comprobación visual de umbrales e inventario cerrada.
3. Dejar que las emisiones antiguas venzan naturalmente (8–11 de enero de 2027)
   y conservar los respaldos de renovación según la política de 5 pares.
4. Repetir la auditoría de solo lectura del timer tras la siguiente ejecución
   diaria y verificar que el certificado nuevo siga siendo servido por Traefik.
