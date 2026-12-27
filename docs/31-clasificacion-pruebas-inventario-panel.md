# 31. Clasificación de certificados de prueba/diagnóstico en el panel (opción A)

> **Estado: ejecutada y validada el 2026-12-27 (03:42–03:43 UTC).**
> Clase **C** autorizada expresamente por el operador mediante la opción A:
> clasificar los certificados históricos de prueba/diagnóstico y excluirlos de
> alertas, resumen e inventario visible, sin modificar PostgreSQL, la CRL ni la
> CA, con pruebas automatizadas, despliegue controlado y rollback de imagen.
> Commit desplegado: `198f085` (`feat(panel): clasificar y excluir certificados
> de prueba/diagnostico`).
> Evidencia de la ventana: `/var/backups/gamea-pki/app-admin-20261227T034203Z/`.

## 1. Contexto y auditoría previa

La lista «Certificados que requieren atención» que aparecía tras el acceso 2FA
provenía de registros reales de PostgreSQL, no de datos inventados por el panel.
La auditoría de solo lectura previa a esta ventana encontró:

- `36` certificados en `x509_certs` / `x509_certs_data`, `11` en
  `revoked_x509_certs`, `0` errores de parseo.
- `3` registros del nombre productivo `ssl.ca.elalto.gob.bo` (todos `expiring`).
- `33` registros históricos de prueba/diagnóstico (`step`, `test-*`,
  `prueba-*`, `example.com`), repartidos entre vencidos, por vencer y revocados.
- Ausencia de `/data/cert-meta.json` en el volumen `pki-admin-data`; el volumen
  solo contenía `/data/audit.log`.

Del grupo productivo, el certificado vigente del portal coincide con el serial
`298036346518290325296776895091163522316`, con vencimiento
`2027-01-11T03:13:35Z`. Los otros dos registros son emisiones anteriores del
mismo nombre. Ninguno de los 33 registros históricos se elimina, revoca ni
modifica en esta opción.

## 2. Implementación (sin cambios en PostgreSQL, CRL ni CA)

| Elemento | Cambio |
|---|---|
| Catálogo auditado | `auth/app-admin/cert-meta.default.json`, incluido en la imagen como `/app/cert-meta.default.json`, con los 33 seriales históricos y `"classification": "test"` |
| Override local | Si existe `/data/cert-meta.json` (`INVENTORY_META_FILE`), se fusiona por clave y campo sobre el catálogo incluido; permite metadatos institucionales y clasificaciones futuras sin reconstruir la imagen |
| Clasificación | `_inventory_classification()` reconoce `classification` igual a `test`, `prueba`, `diagnostic` o `diagnostico`, o `test: true`; cualquier otro valor o ausencia de metadato queda como `production`. Cada ítem expone `classification` (`production` o `test`) |
| Resumen y alertas | `_inventory_summary()` y `_inventory_alerts()` solo cuentan certificados `production`; `excluded_test` informa cuántos registros `test` se omitieron |
| Inventario visible | `/admin/api/inventory` devuelve por defecto `classification=production`; acepta `classification=production|test|all` y rechaza valores inválidos con `400`. `summary` sigue siendo el resumen productivo |
| Hosts | El enriquecimiento de certificados en `/admin/api/hosts` omite los ítems `test` |
| Interfaz | El panel indica en Resumen e Inventario que los registros de prueba/diagnóstico están excluidos; el mensaje de inventario muestra el conteo `excluded_test` |
| Imagen | `Dockerfile` copia `cert-meta.default.json` a `/app/`; el contenedor conserva usuario `appuser`, rootfs de solo lectura, sin puertos publicados y con las mismas redes/secretos |

La consulta de auditoría `GET /admin/api/inventory?classification=test` permite
inspeccionar los 33 registros sin habilitar escritura. La base PostgreSQL, la
CRL, los certificados y el volumen `pki-admin-data` no se modificaron; no se
creó `/data/cert-meta.json`.

## 3. Pruebas locales

Se agregaron pruebas en `auth/app-admin/tests/test_app.py` para el catálogo por
defecto, la fusión del override local, la clasificación explícita y la exclusión
de alertas, resumen e inventario, incluyendo `classification=test|all` y el
rechazo `400`.

- `tests.test_app`: `Ran 19 tests ... OK (skipped=1)` (`1` prueba omite
  `openssl` por no estar en el `PATH` local).
- `tests.test_admin_v3`: `Ran 4 tests ... OK`.
- `python -m unittest discover -s tests -v` en el mismo proceso conserva un
  fallo de aislamiento **preexistente** de `test_admin_v3` (`23` pruebas, `3`
  fallos, `1` omitida; `write_enabled` leído antes de que su `setUpClass`
  cargue `ENABLE_WRITE_ACTIONS=true` cuando `test_app` importó `app` primero).
  Se verificó en un worktree limpio del commit previo `e910c82`: `19` pruebas,
  los mismos `3` fallos (`test_csrf_and_origin_guards`,
  `test_hosts_inventory_crud`,
  `test_request_lifecycle_rbac_and_separation_of_duties`), `1` omitida. No se
  modificó `test_admin_v3.py` ni la lógica de producción por este asunto.

## 4. Despliegue controlado y validación

1. Repositorio local y remoto `/root/gamea-pki` actualizados a `198f085`
   mediante avance rápido desde `e910c82`. Los no rastreados previos del
   servidor (`scripts/__pycache__/`, `ssh-backup/`) se preservaron sin tocar.
2. Preflight `sudo bash auth/scripts/desplegar-app-admin.sh --preflight`:
   `12` comprobaciones `[ OK ]`, `PREFLIGHT_RC=0`, sin `[FAIL]` (Docker,
   secreto PostgreSQL `0640 root:10001`, red PKI, middleware Authelia con
   `Remote-*`, CA en ejecución, raíz pública, `coolify-proxy`,
   `gamea-authelia`, compose y routers).
3. Aplicación `CONFIRM_DEPLOY=YES bash auth/scripts/desplegar-app-admin.sh --apply`:
   `APPLY_RC=0`; respaldo previo en
   `/var/backups/gamea-pki/app-admin-20261227T034203Z/`; imagen previa
   etiquetada para rollback como
   `gamea-pki-admin:rollback-20261227T034209Z`; imagen nueva
   `sha256:c8c9097f4b4d2eff466d5026f4354ca1135c410dea0f8016dac9377060ce4322`;
   contenedor `gamea-pki-admin` `Up (healthy)`; `readyz` interno
   `200 {"ca":"ok","status":"ready","upstream_status":200}`; `/admin/` sin
   sesión `302`; `/adminX` `200`.
4. `sudo bash auth/scripts/validar-app-admin.sh`: **`OK=30 WARN=0 FAIL=0`**,
   `VALIDATE_RC=0`; regresión portal `/`, `/roots.pem`, `/health`, `/pki-test`,
   `/auth/` `200`; CA `:9000/health {"status":"ok"}` y versión `0.31.0`.
5. Comprobaciones internas de solo lectura dentro del contenedor (cabeceras
   `Remote-*` simuladas para verificación, sin cookies ni TOTP):
   - `/app/cert-meta.default.json`: `33` entradas, todas `classification=test`,
     serial productivo `298036346518290325296776895091163522316` ausente.
   - `/admin/api/system/health`: `200`, `status=ok`, resumen
     `{"active":0,"expired":0,"expiring":3,"parse_errors":0,"revoked":0,"total":3}`,
     `3` alertas, todas con CN `ssl.ca.elalto.gob.bo`, `excluded_test=33`.
   - `/admin/api/inventory`: `200`, `total=3`, `classification=production`,
     `excluded_test=33`, CN `ssl.ca.elalto.gob.bo`; sin registros de prueba en
     el inventario visible.
   - `/admin/api/inventory?classification=test`: `200`, `total=33`,
     `classification=test`, `summary.total=3`, ítems con `classification=test`.
   - `/admin/api/inventory?classification=all`: `200`, `total=36`.
   - `/admin/api/inventory?classification=invalida`: `400`.
   - Dashboard `/admin/`: `200`, textos de exclusión de prueba/diagnóstico
     presentes.
   - Volumen `/data`: conserva `audit.log`; no se creó ni modificó
     `/data/cert-meta.json`.

## 5. Riesgos y límites

- La clasificación es explícita: un certificado de prueba futuro debe quedar
  marcado en `/data/cert-meta.json` (o en el catálogo auditado) para excluirse;
  por defecto un registro sin metadato se considera `production`. No deben
  emitirse pruebas nuevas contra la CA de producción.
- Los 33 registros históricos siguen en PostgreSQL y en la CRL; esta opción no
  autoriza su eliminación, revocación ni modificación. Cualquier limpieza
  posterior es clase D y requiere autorización, respaldo verificado y plan de
  reversión independientes.
- La consulta `classification=test` existe para auditoría de solo lectura; no
  cambia la postura de escritura del panel (`405` fuera de los endpoints
  habilitados) ni agrega credenciales de CA.
- El certificado productivo del portal vence el `2027-01-11T03:13:35Z`; la
  vigilancia de renovación sigue siendo un pendiente operativo aparte.

## 6. Reversión

La reversión de esta ventana es por imagen; el volumen `pki-admin-data` se
conserva y no requiere restauración porque no se modificó:

```bash
sudo docker tag gamea-pki-admin:rollback-20261227T034209Z gamea-pki-admin:local
sudo docker compose -f /root/gamea-pki/auth/app-admin/docker-compose.yml up -d --force-recreate
```

La imagen de rollback corresponde a `c126d9dba010` (panel v3 previo a la
clasificación). El compose no cambió; si se necesitara el respaldo del archivo,
está en `/var/backups/gamea-pki/app-admin-20261227T034203Z/docker-compose.yml.pre`.
Tras revertir, el panel volvería a mostrar los 36 registros en el inventario y
las alertas históricas, sin alterar PostgreSQL ni la CA.

## 7. Evidencia y referencias

- Logs de la ventana: `/var/backups/gamea-pki/app-admin-20261227T034203Z/`
  (`preflight-option-a.log`, `apply-option-a.log`, `validate-option-a.log`,
  `pre-state.txt`, `rollback-image-tag.txt`, `docker-compose.yml.pre`).
- Commits: `198f085` (implementación y README) y el commit de documentación
  posterior.
- Documentos relacionados: `docs/25-panel-v2-readonly.md`,
  `docs/30-ventana-solicitudes-hosts-panel.md`, `auth/app-admin/README.md`.
