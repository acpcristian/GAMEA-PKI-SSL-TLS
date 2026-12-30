# 11. Respaldos y Monitoreo

- **Respaldo diario cifrado:** `BACKUP_PASSPHRASE="..." ./scripts/backup.sh` (AES-256 + SHA-256 en `/var/backups/gamea-pki/`).
- **Raíz offline:** `backup.sh` aborta si detecta `secrets/root_ca_key` en `/home/step`; la raíz se custodia aparte con `scripts/retirar-root-key.sh` (override de contingencia: `ALLOW_ROOT_KEY_IN_BACKUP=1`).
- **Copia externa semanal:** Sincronizar archivos `.tar.gz.gpg` y `.sha256` hacia almacenamiento externo institucional.
- **Monitoreo:** `./scripts/healthcheck.sh`, logs en Coolify (`docker logs gamea-step-ca`) y verificación periódica de expiración con `./scripts/verificar-certificados.sh`.
- **Authelia (desde 2026-12-13):** si `/root/gamea-pki/auth` existe, el mismo archivo cifrado incluye `configuration.yml`, `users.yml`, `.env`, `secrets/`, `db.sqlite3` (con `-wal`/`-shm` si existen) y `notifications.txt`. Copiar solo `db.sqlite3` sin el WAL pierde las transacciones pendientes (p. ej. el último TOTP enrolado); por eso se copian los tres archivos. La copia sigue siendo en caliente: para una consistencia total, detener `gamea-authelia` durante el respaldo (solo afecta `/auth`) y validar con `auth/scripts/prueba-restauracion.sh`.
- **Panel administrativo (script actualizado 2026-12-30; pendiente desplegar en host):** si existe el contenedor `gamea-pki-admin` (en ejecución o detenido), el archivo cifrado incluye `admin-data/` con el volumen `pki-admin-data` (`hosts-inventario.json`, `admin-requests.db` + `-wal`/`-shm`, `.csrf_key`, `audit.log`, `cert-meta.json` si existe) y `host-config/admin-db.pass` + `host-config/root_ca.crt` desde `/etc/gamea-pki/`. El respaldo falla si el panel está presente pero no se puede copiar `/data` o falta `admin-db.pass`, para evitar respaldos aparentemente completos. `admin-requests.db` también se copia en caliente: validar la integridad con `verificar-respaldo.sh` o, para consistencia total, detener el panel durante la ventana de respaldo. **No ejecutado aún en `srv-sslpanel`:** el cambio está en el repositorio y debe desplegarse/ejecutarse en ventana autorizada; el timer diario sigue usando la versión anterior hasta entonces.

## Custodia de secretos de respaldo

- La passphrase del respaldo (`BACKUP_PASSPHRASE`) y la de la raíz offline son **distintas** y no se guardan junto a los archivos `.gpg`.
- Custodiar cada passphrase en un gestor de secretos institucional o sobre sellado, con custodio y fecha registrados; nunca en el repositorio, el chat o el mismo medio que el respaldo.
- Verificar la copia externa con `sha256sum -c` o `Get-FileHash` antes de considerarla válida.
- Rotar una passphrase solo después de generar y verificar un respaldo nuevo; no re-cifrar el único respaldo existente.

## Estado de custodia (2026-12-10)

- **Raíz offline:** `root-ca-offline.tar.gz.gpg` (SHA-256 `C3B3ED34E25EA4BC25F19E07A39BE0F42113872DAB579486323CF6189DC8120E`) verificado (`certificado raiz coincide`) y trasladado a medio offline sellado. Se retiró `/root/gamea-root-ca-offline` del servidor.
- **Respaldo viejo destruido:** `gamea-stepca-20261209-040227.tar.gz.gpg` contenía `root_ca_key`; se eliminó del servidor y de `D:\respaldo` después de verificar la copia de la raíz.
- **Respaldos vigentes sin raíz:** `gamea-stepca-20261210-042113.tar.gz.gpg` y `gamea-stepca-20261210-043420.tar.gz.gpg` (este último con hash externo `ABAD3EB743E9D050E349C7E8669CE9A6111FA61193E0FDF6785478B2DEA489F0`).
- **Passphrases:** la de la raíz y la del respaldo están custodiadas por separado en gestor de secretos/sobre sellado; no se almacenan junto a los `.gpg`.

## Programación diaria (systemd)

El repositorio incluye `linux/systemd/gamea-pki-backup.service` y `linux/systemd/gamea-pki-backup.timer`. Instalación en el servidor:

```bash
sudo install -d -m 700 /root/.config/gamea-pki
sudo install -m 600 /dev/null /root/.config/gamea-pki/backup.pass
sudo editor /root/.config/gamea-pki/backup.pass   # pegar la passphrase sin dejarla en el historial
sudo install -m 644 linux/systemd/gamea-pki-backup.service /etc/systemd/system/
sudo install -m 644 linux/systemd/gamea-pki-backup.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now gamea-pki-backup.timer
systemctl list-timers gamea-pki-backup.timer
```

- El servicio corre como root porque necesita `docker` y escribir en `/var/backups/gamea-pki`.
- La passphrase queda en `/root/.config/gamea-pki/backup.pass` (600). Es un compromiso de automatización: si el host se compromete, la passphrase también. Custodiarla también fuera del servidor.
- La copia externa semanal sigue siendo manual o con otro timer; el respaldo local no es DR por sí solo.
- Probar una ejecución con `sudo systemctl start gamea-pki-backup.service` y verificar el `.sha256` generado.

## Verificación de respaldo

`scripts/verificar-respaldo.sh` descifra el respaldo en `/dev/shm` (RAM), valida que no contenga `root_ca_key`, comprueba `step/config/ca.json`, `step/secrets/password`, `step/secrets/intermediate_ca_key` y `stepca.dump`, inspecciona `crl.enabled`, `crl.generateOnRevoke`, `crl.idpURL` y `authority.enableAdmin` de `ca.json`, y ejecuta `pg_restore -l`.

```bash
BACKUP_PASSPHRASE_FILE=/root/.config/gamea-pki/backup.pass \
  ./scripts/verificar-respaldo.sh /var/backups/gamea-pki/gamea-stepca-20261210-043420.tar.gz.gpg
```

Prueba de restauración real en un PostgreSQL 16 temporal (no toca la CA):

```bash
BACKUP_PASSPHRASE_FILE=/root/.config/gamea-pki/backup.pass \
  ./scripts/verificar-respaldo.sh /var/backups/gamea-pki/gamea-stepca-20261210-043420.tar.gz.gpg --restore-test
```

El modo `--restore-test` crea un contenedor `postgres:16-alpine` efímero, restaura el dump y cuenta los provisioners y las filas de `authority_policies` (política de emisión almacenada en PostgreSQL). No usa el puerto de la CA ni el volumen de producción.

Para el estado de Authelia (desde 2026-12-13) la prueba equivalente es `auth/scripts/prueba-restauracion.sh`, que arranca una copia aislada sin red ni puertos, valida el descifrado de la base (`storage encryption check --verbose`), la supervivencia del TOTP y la política `two_factor`, y repite con una clave distinta como control negativo:

```bash
cd /root/gamea-pki/auth
sudo bash scripts/prueba-restauracion.sh          # desde el último respaldo cifrado
sudo bash scripts/prueba-restauracion.sh --from-live   # desde el contenedor en marcha
```

Ambas pruebas son de solo lectura sobre producción: no detienen servicios ni modifican volúmenes.

Si el respaldo contiene `admin-data/` (panel administrativo), `verificar-respaldo.sh`
comprueba además la presencia de los archivos de estado, la integridad de
`admin-requests.db` con `PRAGMA integrity_check` (tabla `cert_requests`) y que
`host-config/admin-db.pass` exista y no esté vacío. Los respaldos anteriores sin
panel siguen siendo válidos y no exigen esas rutas.

## Evidencia de desarrollo (2026-12-30, pendiente host)

- `scripts/backup.sh` y `scripts/verificar-respaldo.sh` actualizados en el
  repositorio para incluir y validar `pki-admin-data` y
  `/etc/gamea-pki/{admin-db.pass,root_ca.crt}`.
- Prueba aislada nueva `scripts/test/test-backup.sh` (docker/gpg simulados, sin
  root ni respaldos reales): `PASS=19 FAIL=0` en estación de trabajo; cubre
  respaldo con panel, rechazo sin secreto, compatibilidad con respaldo legado y
  rechazo de SQLite corrupta. También se añadió al workflow de CI; ejecución
  `52670339919` del 2026-12-30T03:22Z sobre `3fc7f60`: `success`.
- **Pendiente:** desplegar el script actualizado en `srv-sslpanel`, ejecutar el
  respaldo diario o uno manual autorizado y verificar el archivo resultante con
  `verificar-respaldo.sh`; hasta entonces la copia externa vigente sigue siendo
  `gamea-stepca-20261224-044618.tar.gz.gpg` (ver `docs/20` §1).

## Evidencia de verificación (2026-12-18)

- Respaldo verificado: `gamea-stepca-20261218-033651.tar.gz.gpg`; `sha256sum -c` → `OK`.
- `scripts/verificar-respaldo.sh --restore-test`: descifrado y contenido esperado OK, `pg_restore -l` (96 líneas), restauración temporal completada, `provisioners=2`.
- `auth/scripts/prueba-restauracion.sh`: B2a (arranque), B2b (descifrado), B2c (TOTP de `cponce` y política `two_factor`) y B3 (control negativo) → PASS; `gamea-authelia` en producción quedó `running`.
- Advertencia observada: el respaldo no incluía `db.sqlite3-wal`; el TOTP de `cponce` sobrevivió a la restauración. Para consistencia total, la copia en caliente puede complementarse con una ventana que detenga `gamea-authelia` durante el respaldo (no aplicado en esta prueba).
- Copia externa realizada el 2026-12-18 en `D:\respaldo` de la estación de trabajo: `gamea-stepca-20261218-033651.tar.gz.gpg` y su `.sha256`; `Get-FileHash -Algorithm SHA256` coincidió con el hash remoto (`4320aba67968c55d092bfcca1ff57e3176eba2091db7aa0aa2b078c68a41961e`) → `COPIA EXTERNA OK`. Si la política exige copia fuera de sitio/instalación, replicar estos archivos al medio institucional correspondiente.

## Evidencia de verificación (2026-12-22, posterior a política y CRL)

- Respaldo generado con `BACKUP_PASSPHRASE_FILE=/root/.config/gamea-pki/backup.pass bash scripts/backup.sh`: `gamea-stepca-20261222-043622.tar.gz.gpg` (2026-12-22T04:36:22Z), posterior a la política en PostgreSQL y a la habilitación de CRL.
- `sha256sum -c gamea-stepca-20261222-043622.tar.gz.gpg.sha256` → `OK`.
- `scripts/verificar-respaldo.sh --restore-test` (script mejorado en `678ecd9`): contenido esperado y sin `root_ca_key`; `ca.json crl.enabled=true crl.generateOnRevoke=true crl.idpURL=https://ssl.ca.elalto.gob.bo:9000/1.0/crl authority.enableAdmin=true`; `pg_restore -l` (100 líneas); restauración temporal completada con `provisioners=2` y `authority_policies=1`.
- Advertencia observada: Authelia incluido sin `db.sqlite3-wal` (copia en caliente); no bloqueó la restauración y el TOTP ya fue validado en el simulacro del 2026-12-18. Para consistencia total de sesiones/TOTP recientes, considerar detener `gamea-authelia` durante una ventana de respaldo.
- Copia externa realizada en `D:\respaldo` de la estación de trabajo: `gamea-stepca-20261222-043622.tar.gz.gpg` y su `.sha256`; `Get-FileHash -Algorithm SHA256` local `959A913D2F4DCB797B0D9DF84CFA3D437D35C9BBE3AB03BC57AB6F80884C0A05` coincide con el remoto (`959a913d2f4dcb797b0d9df84cfa3d437d35c9bbe3ab03bc57ab6f80884c0a05`) → `COPIA EXTERNA OK`.
- El respaldo `gamea-stepca-20261222-040126.tar.gz.gpg` (también copiado a `D:\respaldo`, SHA-256 `A91D35BE…8A56F3`) es anterior a política/CRL; usar `20261222-043622` como respaldo vigente. La réplica al almacenamiento institucional fuera de sitio sigue pendiente (`docs/20`, bloque 6.1).

## Evidencia de verificación (2026-12-24)

- Respaldo diario automático: `gamea-stepca-20261224-034132.tar.gz.gpg`; timer `gamea-pki-backup.service` con `Result=success`, `ExecMainStatus=0` (2026-12-24T03:41:36Z).
- `sha256sum -c gamea-stepca-20261224-034132.tar.gz.gpg.sha256` → `OK`.
- `scripts/verificar-respaldo.sh --restore-test`: contenido esperado y sin `root_ca_key`; `crl.enabled=true`, `crl.generateOnRevoke=true`, `authority.enableAdmin=true`; `pg_restore -l` (100 líneas); restauración temporal `provisioners=2`, `authority_policies=1`. Advertencia esperada: Authelia sin `db.sqlite3-wal`.
- `auth/scripts/prueba-restauracion.sh` con el respaldo `20261224-034132`: B2a, B2b, B2c (TOTP de `cponce` y política `two_factor`) y B3 PASS; producción intacta (`gamea-authelia` en ejecución).
- Simulacro DR cronometrado con el mismo respaldo (`scripts/simulacro-dr.sh`, 2026-12-24T04:40:40Z–04:40:59Z): `RTO=18s`, `RPO=3546s` (~59m6s; respaldo de 2026-12-24T03:41:35Z), PostgreSQL restaurado (`provisioners=2`, `authority_policies=1`), CA temporal `healthy`, emisión `drill-20261224T044040Z.elalto.gob.bo` verificada; sin contenedores ni redes residuales; producción `health ok`, versión `0.31.0`.
- Copia externa en `D:\respaldo` de la estación de trabajo: archivo y `.sha256`; `Get-FileHash` SHA-256 `c15b5760b5bd8d3dfed25897368d16b66a3e87b2cc02ca190538009978942148` coincidente → `COPIA EXTERNA OK`.
- La réplica al almacenamiento institucional fuera de sitio sigue pendiente (`docs/20`, ola 6).
- **Respaldo pre-ventana clase C (2026-12-24T04:46:18Z):** `gamea-stepca-20261224-044618.tar.gz.gpg`; `sha256sum -c` OK; `verificar-respaldo.sh --restore-test` OK (`provisioners=2`, `authority_policies=1`, `crl.enabled=true`, `authority.enableAdmin=true`; advertencia esperada de `db.sqlite3-wal` ausente). Copiado a `D:\respaldo` con archivo `.sha256`; SHA-256 `e7ff35f4eb5d741cdb83418b69844e44b7b5f503650d364b0ff8fc591babe1bd` coincidente → `COPIA EXTERNA OK` (`docs/29`).

## Evidencia de simulacro DR cronometrado (2026-12-23)

- Script nuevo `scripts/simulacro-dr.sh` (clase B): descifra el respaldo en `/dev/shm`, restaura PostgreSQL y `/home/step` en una red Docker interna sin puertos publicados, arranca un `step-ca` temporal invocando explícitamente `/usr/local/bin/ca-entrypoint.sh` (la imagen base no lo usa por defecto), valida health y una emisión de prueba, mide RTO/RPO y limpia contenedores, red y temporales con `trap`.
- Ejecución 2026-12-23T02:49:46Z–02:50:02Z con `gamea-stepca-20261222-043622.tar.gz.gpg`: contenido esperado OK y sin `root_ca_key`; `provisioners=2`, `authority_policies=1`; CA temporal `healthy`; certificado `drill-20261223T024946Z.elalto.gob.bo` emitido y cadena verificada.
- **RTO=16s** (inicio → CA healthy + emisión verificada) y **RPO=80001s (~22h13m21s)** medido como edad del último respaldo al inicio (mtime `2026-12-22T04:36:25Z`).
- Sin contenedores, redes ni directorios temporales residuales; producción intacta.
- Authelia con el mismo respaldo (`auth/scripts/prueba-restauracion.sh`): B2a, B2b, B2c y B3 PASS; advertencia esperada por ausencia de `db.sqlite3-wal`; `gamea-authelia` de producción quedó `running`.
- Nota: el RTO mide solo CA + PostgreSQL + emisión en laboratorio aislado; no incluye aprovisionamiento de host, DNS, firewall, Traefik ni Authelia. La réplica al medio externo institucional sigue pendiente (bloque 6.1).
