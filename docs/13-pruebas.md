# 13. Batería de Pruebas de Validación

> **Actualizado 2026-12-23.** Estado de las 17 pruebas de aceptación de
> `docs/14` §14.10 con la evidencia verificable disponible. Solo se marca
> **Cumplida** lo que tiene evidencia registrada; lo demás indica exactamente
> qué falta y qué bloqueo lo impide (`docs/20`, `docs/24`, `docs/27`).

## 1. Matriz de las 17 pruebas

| # | Prueba | Criterio de aceptación | Estado | Evidencia / siguiente paso |
|---|---|---|---|---|
| 1 | DNS interno | `ssl.ca.elalto.gob.bo` → `172.16.100.120` desde el DNS interno `172.16.100.2` | **Cumplida** | Resolución verificada el 2026-12-22 (`docs/26` §3); `docs/02`. |
| 2 | DNS público | Delegación y registros públicos esperados; NXDOMAIN para el nombre interno de la CA | **Parcial / bloqueada** | Lectura 2026-12-22: NS públicos `elalto.gob.bo` → `ns1.elalto.gob.bo`, `gamea.gob.bo` → `ns.gamea.gob.bo`; `ssl.ca.elalto.gob.bo` da NXDOMAIN en `1.1.1.1` (`docs/26` §3). Falta confirmación del administrador de red (`docs/27` #3). |
| 3 | HTTPS del panel/portal | Portal y `/admin` responden por HTTPS con certificado interno válido y `/admin` exige sesión | **Cumplida** | Portal HTTPS con certificado interno y renovación (`docs/15`); `/auth` y `/admin` detrás de Authelia (`docs/16`, `docs/25`); cortes de verificación en `docs/17`. |
| 4 | Emisión pública | Cert Warden emite y renueva con DNS-01 contra Let's Encrypt Staging | **Pendiente / bloqueada** | No implementado; depende de 4.1 (NAT/IP pública, NS y mecanismo DNS-01) (`docs/24` 4.2, `docs/27` #3). |
| 5 | Emisión interna | `step ca certificate` emite certificados válidos y la política rechaza dominios externos/SAN IP | **Cumplida** | Política activa en PostgreSQL y pruebas de emisión/rechazo/revocación 2026-12-22 (`docs/26` §1, `docs/05`). |
| 6 | Renovación de certificados | Renovación automática con validación y rollback | **Parcial** | Linux: `linux/test/test-renovar.sh` `PASS=33 FAIL=0` en Git Bash y `srv-sslpanel`, integración contra CA real con `nginx`/`systemctl` simulados (`docs/08`, `docs/20` §3). Windows: scripts corregidos y parser 5.1 `PASS`, sin prueba real. Falta host Linux de staging (5.2) y Windows Server/IIS (5.1). |
| 7 | Detección de vencimiento | Monitor con umbrales, deduplicación e historial | **Cumplida (local)** | `gamea-pki-monitor.service` automático cada 6 h con `history.log`/`state.tsv`, deduplicación y reintento de avisos pendientes en `notify-pending.log` (`docs/21`, `docs/20`). Aviso entregado pendiente de SMTP (#8). |
| 8 | Correo | Entrega verificada en el buzón institucional; solo entonces activar `NOTIFY_CMD` | **Pendiente / bloqueada** | `notificar-smtp.py --test`: `ERROR SMTP: timed out`; `25/465/587` sin respuesta desde `srv-sslpanel` (`docs/20` §1 #6). Falta relay/egreso confirmado por Redes (`docs/27` #2). |
| 9 | Telegram | Entrega verificada por Telegram (o decisión expresa de no usarlo) | **Pendiente / decisión** | Decisión 2026-12-17: SMTP institucional como primer canal; recuperación manual conservada (`docs/20` §1 #6). Sin credenciales ni bot configurados. |
| 10 | Distribución Linux | Certificado instalado y servicio sano con scripts `linux/` | **Parcial** | `instalar-ca.sh`, `solicitar-certificado.sh`, `renovar-certificado.sh`, `instalar-renovacion.sh` y unidades systemd preparados y probados en aislado (`docs/06`, `docs/08`). Falta despliegue en host Linux de staging con Nginx/Apache y systemd reales (5.2). |
| 11 | Distribución Windows | Certificado instalado en store y binding IIS operando con cadena confiable | **Parcial / bloqueada** | Scripts `windows/*.ps1` corregidos y validados con parser Windows PowerShell 5.1 `PASS` (`docs/07`). Falta ejecución real en Windows Server/IIS; acceso a SIREGAR `172.16.0.41:9000/3389` sin respuesta (`docs/27` #1). |
| 12 | Recarga Nginx/Apache | `nginx -t` / `apachectl configtest` + reload y health tras renovar | **Parcial** | Validación y rollback simulados en `linux/test/test-renovar.sh` (`PASS=33 FAIL=0`); falta recarga real en staging (5.2). |
| 13 | IIS | Binding actualizado, sitio sano y artefactos temporales eliminados | **Pendiente / bloqueada** | `windows/renovar-certificado.ps1` con `-SkipIis` y limpieza garantizada; sin prueba real en Windows Server (`docs/07`, `docs/27` #1). |
| 14 | Validación | Clave-certificado, SAN, cadena y fechas comprobados antes de instalar | **Parcial** | `linux/renovar-certificado.sh` valida PEM/SAN/clave/cadena/fechas y rota con respaldo (`docs/08`); pruebas aisladas PASS. Windows pendiente de prueba real (5.1). |
| 15 | Restauración | CA operativa desde respaldo con RPO/RTO documentados | **Cumplida (aislada)** | `scripts/simulacro-dr.sh` 2026-12-23: `RTO=16s`, `RPO=80001s`, `provisioners=2`, `authority_policies=1`, emisión verificada; Authelia B2a/B2b/B2c/B3 PASS (`docs/11`). Falta réplica externa institucional fuera de `D:\respaldo`. El respaldo del estado del panel (`pki-admin-data`) está implementado en el repositorio (2026-12-30) y pendiente de ejecutar/verificar en host. |
| 16 | Auditoría | Registro de acceso y trazabilidad de emisión/renovación/distribución | **Parcial** | `/admin` registra `user/name/email/groups/ip` en `/data/audit.log` con rotación y exportación CSV/JSON (`docs/25`); PostgreSQL conserva `x509_certs` y `revoked_x509_certs`. La emisión, renovación y distribución desde clientes no queda en un log central de auditoría. |
| 17 | Puertos mínimos | Solo puertos necesarios expuestos, con firewall y logging | **Parcial** | Firewall IPv4/IPv6 y `CA_CIDRS` depurados (`docs/26` §4); `9000` con logging; `root_ca_key` ausente. Falta confirmación de NAT/IP pública y revisión externa (`docs/27` #3). |

## 2. Evidencias recientes (2026-12-23 a 2026-12-29; CI 2026-12-30)

- Renovación Linux: `linux/test/test-renovar.sh` `PASS=33 FAIL=0` en Git Bash y `srv-sslpanel`; integración contra CA real con certificado temporal, `nginx`/`systemctl` simulados y certificados de prueba revocados (`docs/08`).
- DR cronometrado aislado CA+DB: `scripts/simulacro-dr.sh` con `RTO=16s`, `RPO=80001s` (~22h13m21s); restauración Authelia B2a/B2b/B2c/B3 PASS (`docs/11`).
- Rotación aislada de intermedia: `scripts/lab-rotacion-intermedia.sh` `PASS=8 FAIL=0` con raíz sintética (`docs/19` §2.1).
- Panel `/admin`: pruebas aisladas `auth/app-admin/tests/` sin red, PostgreSQL ni CA real; el 2026-12-23 se ejecutaron `14 passed, 1 skipped` (la prueba que invoca `openssl` se omite si no está en el `PATH`). Cubren huella DER, revocados, estado `degraded`, alertas y auditoría rotada/exportación (`docs/25` §4).
- Windows (validación estática): parser Windows PowerShell 5.1 `PASS` en `windows/instalar-ca.ps1`, `windows/solicitar-certificado.ps1` y `windows/renovar-certificado.ps1`; corregido en `renovar-certificado.ps1` el orden de flags de `step ca renew` y endurecidas precondiciones/limpieza (`docs/07`, `docs/08`). Falta prueba real en Windows Server + IIS (bloque 5.1).
- Sintaxis de scripts: `bash -n` sin errores en `auth/scripts/*.sh`, `scripts/*.sh` y `linux/*.sh`; `python -m py_compile` OK en `scripts/notificar-smtp.py` y `auth/app-admin/app.py` (2026-12-23, estación de trabajo).
- Revalidación 2026-12-29: bloques externos siguen vigentes (SIREGAR `9000/443/3389` y SMTP `25/465/587` sin conexión desde `srv-sslpanel`; desde la estación SIREGAR solo TCP `80`, SMTP `25/443`; `ssl.ca.elalto.gob.bo` NXDOMAIN en `1.1.1.1`). `step-ca` sigue en `v0.31.0` estable; la copia externa `D:\respaldo` más reciente es `20261224-044618` (hash verificado) porque el respaldo diario nuevo está en directorio `root`-only. No hubo prueba real en Windows Server/IIS ni host Linux de staging (`docs/20`, `docs/27`). Regresión local: `auth/app-admin` 24 tests OK (1 skip por `openssl` ausente), `linux/test/test-renovar.sh` `PASS=33 FAIL=0`, `bash -n` OK y parser PS 5.1 `PASS`; corregido el aislamiento de importación en `tests/test_admin_v3.py` para que la suite combinada pase.

- **Desarrollo 2026-12-30:** agregado `.github/workflows/ci.yml` (pruebas del panel con `pytest`, `py_compile`, `bash -n`, `linux/test/test-renovar.sh`, `scripts/test/test-exportar-respaldo.sh` y parser Windows PowerShell 5.1 en `windows/*.ps1`) y el helper `scripts/exportar-respaldo.sh` para la copia verificada del respaldo. Validación local: `pytest` `23 passed, 1 skipped`; `test-renovar.sh` `PASS=33 FAIL=0`; `test-exportar-respaldo.sh` `PASS=12 FAIL=0`; `bash -n` OK; parser PS 5.1 `PASS` en los tres scripts. El workflow se ejecutó en GitHub Actions el 2026-12-30T02:34Z sobre el commit `d37a2d7` (run `52663883598`): jobs `Pruebas Linux y scripts` y `Parser Windows PowerShell 5.1` con conclusión `success`.
- **Respaldo del panel (2026-12-30, repositorio):** `scripts/backup.sh` y `scripts/verificar-respaldo.sh` ampliados para incluir/validar `admin-data/` (`pki-admin-data`) y `host-config/{admin-db.pass,root_ca.crt}`; nueva prueba aislada `scripts/test/test-backup.sh` `PASS=19 FAIL=0`, añadida a CI y verificada en GitHub Actions: run `52670339919` sobre el commit `3fc7f60`, conclusión `success` (2026-12-30T03:22Z). **Pendiente de ventana:** desplegar en `srv-sslpanel` y verificar un respaldo real; no se modificó producción durante este desarrollo.

## 3. Bloqueos externos

Las pruebas 2, 4, 8, 9, 11, 13 y la parte real de 6, 10, 12 y 14 dependen de
confirmaciones o accesos de Redes/Windows o de una ventana de staging. El
detalle de las solicitudes y los comandos de verificación está en
`docs/27-checklist-red-pendientes.md`.
