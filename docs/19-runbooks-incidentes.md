# 19. Runbooks de incidentes

> Procedimientos operativos basados en la evidencia y los scripts del repositorio.
> Ningún runbook autoriza por sí mismo cambios de clase C/D: si el procedimiento
> toca producción, se requiere ventana, respaldo verificado, autorización expresa
> y registro de evidencia (comando, salida, fecha, responsable).
>
> Referencias: `docs/10-seguridad.md`, `docs/11-respaldos.md`,
> `docs/12-recuperacion.md`, `docs/15-https-portal.md`,
> `docs/16-auth-mfa.md`, `docs/17-pruebas-authelia.md` y
> `docs/18-ventana-kernel.md`. Estado de pendientes: `docs/20-pendientes.md`.

## 1. CA caída o `unhealthy`

**Síntoma:** `https://ssl.ca.elalto.gob.bo:9000/health` no responde `{"status":"ok"}`,
`gamea-step-ca` reinicia o el portal devuelve error en `/health`.

1. **Solo lectura:** estado de contenedores y logs recientes (sin volcar secretos):
   ```bash
   docker ps -a --filter 'name=gamea-step-ca' --filter 'name=gamea-step-db'
   docker logs --tail=100 "$(docker ps -a --filter 'name=gamea-step-ca' --format '{{.Names}}' | head -n1)"
   docker exec "$(docker ps --filter 'name=gamea-step-db' --format '{{.Names}}' | head -n1)" \
     pg_isready -U stepca -d stepca
   ```
2. Confirmar que el fallo no es del host: `df -h /var/lib/docker`, `free -m`,
   `systemctl status docker`, `timedatectl`.
3. Si el contenedor de la CA está detenido y la base está sana, reiniciar la app
   desde Coolify (ventana) y validar `/health`, `/roots.pem` y el portal.
4. Si PostgreSQL está corrupto o el volumen no arranca, pasar al runbook de
   restauración (§4). **No** reinicializar el volumen ni borrar `step_ca_data`.
5. Registrar inicio, acciones, hora de recuperación y validación. Si se usó
   break-glass, anotar motivo y responsable.

**Criterio de cierre:** `:9000/health` = `ok`, `:9000/version` = `0.31.0`
(desde 2026-12-22), portal `/`, `/roots.pem`, `/health` = `200`, `/1.0/health` = `404`, y emisión de
prueba verificada por CLI en ventana si el incidente tocó la base.

## 2. Sospecha de compromiso de clave privada

### 2.1 Clave de la CA intermedia (`intermediate_ca_key`) o del provisioner

1. **Contener sin destruir evidencia:** aislar el acceso administrativo, revisar
   logs de la CA y de Coolify, no copiar claves a chat/correo.
2. **Provisioners:** rotar la contraseña/clave del provisioner afectado según
   `docs/05-provisioners.md` y revocar sus emisiones si corresponde. El
   provisioner `clientes` y `Admin JWK` están separados (ver `docs/14` §14.12.D).
3. **Intermedia comprometida:** el procedimiento de revocación/reemisión desde
   la **CA raíz offline** es clase D. Requiere:
   - respaldo actual y cadena de custodia de la copia offline;
   - autorización expresa y ventana;
   - generación de nueva intermedia firmada por la raíz;
   - publicación de la nueva cadena y reemisión controlada de certificados
     internos (los ya emitidos deben evaluarse según política institucional).
   **Simulacro aislado (2026-12-23):** `bash scripts/lab-rotacion-intermedia.sh`
   genera una raíz sintética, una intermedia vieja y una nueva, emite hojas y
   valida cadenas y frontera de rotación (`PASS=8 FAIL=0`) sin tocar producción.
   No sustituye la ejecución real con la raíz offline (clase D).
4. Documentar cronología, alcance y decisiones. No ejecutar `retirar-root-key.sh`
   ni tocar la custodia offline sin autorización.

### 2.2 Clave raíz offline

La `root_ca_key` **no** debe estar en el servidor ni en los respaldos operativos
(`scripts/backup.sh` aborta si la detecta; `scripts/verificar-respaldo.sh` la
rechaza). Si aparece en un respaldo o en el host, tratarlo como incidente de
custodia: aislar el respaldo, no borrarlo sin autorización, verificar la copia
offline sellada y activar el procedimiento de recuperación con el custodio
institucional.

### 2.3 Revocación y CRL

La CRL está habilitada desde el 2026-12-22 (`/1.0/crl`, DER
`application/pkix-crl`, regeneración al revocar; ver `docs/26` §2). Para
revocar un certificado:

- con la clave del certificado: `step ca revoke --cert <crt> --key <key>`;
- por serial: generar token con `step ca token --revoke <serial> ...` y
  ejecutar `step ca revoke --token ... <serial>` (no usar `--provisioner` en
  `revoke`);
- verificar que el serial aparezca en la CRL y registrar motivo/fecha UTC.
- **Limitación conocida:** step-ca `0.31.0` no emite `crlDistributionPoints`
  en hojas; `openssl verify -crl_check` puede fallar con `error 44 different
  CRL scope` aunque el serial esté revocado. No confundir con una revocación
  fallida.

## 3. Vencimiento masivo o renovación fallida

1. **Detectar alcance:** listar certificados afectados y fechas con
   `scripts/verificar-certificados.sh` (archivo o `host:puerto`) y revisar
   `journalctl -u gamea-pki-portal-tls.service` / `systemctl --failed`.
2. **Portal TLS:** el timer `gamea-pki-portal-tls.timer` renueva cuando faltan
   ≤15 días usando el provisioner `clientes` (`docs/15-https-portal.md` §7).
   Prueba controlada en ventana:
   ```bash
   sudo systemctl start gamea-pki-portal-tls.service
   journalctl -u gamea-pki-portal-tls.service -n 50 --no-pager
   ```
   Si hay que forzar: `sudo bash ./scripts/renovar-certificado-portal.sh --force`
   (respalda el par anterior y revierte si falla la verificación).
3. **Certificado TLS propio de la CA:** vigencia fija de 24 h con renovación
   automática a 2/3 de la vida (comportamiento de `step-ca 0.30.2`). Verificar
   `:9000` con `openssl s_client`; no intentar ampliarlo con `claims`. Si no
   renueva, revisar logs/reinicio controlado de la CA en ventana.
4. **Emisiones internas:** con `clientes` operativo, reemitir por CLI los
   certificados necesarios y validar SAN, cadena y fechas antes de instalar en
   los hosts (`linux/` y `windows/`).
5. Si el provisioner `clientes` está deshabilitado o su contraseña no coincide,
   corregir por CLI en ventana; no recrear el volumen.

## 4. Restauración de la CA desde respaldo

Procedimiento base en `docs/12-recuperacion.md`; verificación previa en
`docs/11-respaldos.md`.

1. **Elegir respaldo verificado** (más reciente que no contenga `root_ca_key`),
   validar `.sha256` y ejecutar:
   ```bash
   BACKUP_PASSPHRASE_FILE=/root/.config/gamea-pki/backup.pass \
     ./scripts/verificar-respaldo.sh /var/backups/gamea-pki/<archivo>.tar.gz.gpg --restore-test
   ```
   `--restore-test` restaura el dump en un PostgreSQL 16 temporal aislado y
   cuenta provisioners; no toca la CA.
   **Simulacro cronometrado aislado:** `sudo bash scripts/simulacro-dr.sh`
   descifra el último respaldo en `/dev/shm`, restaura PostgreSQL y `/home/step`
   en una red Docker interna, arranca `step-ca` temporal con
   `/usr/local/bin/ca-entrypoint.sh`, valida health y una emisión, y reporta
   RTO/RPO limpiando todo al salir. Evidencia 2026-12-23: `RTO=16s`,
   `RPO=80001s` (~22h13m21s); ver `docs/11`.
2. **Ventana y respaldo del estado actual** antes de reemplazar volúmenes
   (`step_ca_data`, `step_db_data`). El procedimiento completo de reemplazo de
   volúmenes es clase D: requiere autorización expresa, consola de rescate y
   rollback al estado previo.
3. Restaurar `/home/step` y la base desde el respaldo verificado, arrancar
   `gamea-step-db` y `gamea-step-ca`, y validar `:9000/health`, `/version`,
   `/1.0/provisioners` (con autenticación CLI si aplica) y una emisión de
   prueba en ventana.
4. Confirmar que `/home/step/secrets/root_ca_key` **no** existe tras restaurar.
5. Authelia se restaura aparte con `auth/scripts/prueba-restauracion.sh` y,
   si hace falta reemplazo real, siguiendo `auth/README.md` §6/§7.
6. Si el respaldo incluye `admin-data/` (panel v3), validar el archivo con
   `scripts/verificar-respaldo.sh` antes de restaurar el volumen
   `pki-admin-data` y `/etc/gamea-pki/{admin-db.pass,root_ca.crt}`; el panel
   debe arrancar `healthy`, `/admin/` exigir Authelia y conservar solicitudes,
   hosts y auditoría (`docs/11`, `docs/30`).

## 5. Fallo de `/auth` o del panel `/admin`

- **Portal y CA no dependen de Authelia.** Si `/auth/` devuelve `502/503/504`,
  comprobar `docker ps`/`docker logs gamea-authelia`; el portal y `:9000` deben
  seguir en `200`.
- **Break-glass** (probado en A15): detener Authelia no afecta al portal ni a la
  CA; retirar temporalmente el middleware del router admin es clase C y debe
  registrarse. Volver a arrancar/reponer en cuanto se diagnostique.
- **Panel `/admin`:** validar en host con `sudo bash auth/scripts/validar-app-admin.sh`
  (solo lectura). Si falla el contenedor, revisar `docker logs gamea-pki-admin` y
  `readyz`; rollback con `sudo bash auth/scripts/desplegar-app-admin.sh --remove`
  (el volumen de auditoría se conserva).
- **Secretos o `users.yml`:** no editar en caliente con el mount actual; usar el
  procedimiento de recreación controlada de `docs/17-pruebas-authelia.md` §8.1.
- **TOTP rechazado:** verificar `timedatectl` (`NTPSynchronized=yes`) y que la
  app use el secreto vigente. La recuperación de dispositivo perdido es
  `authelia storage user totp delete <usuario>` seguida de
  `auth/scripts/enrolar-totp.sh <usuario> --force`, con autorización y sin pegar
  el URI en chat/logs.

## 6. Disco lleno o fallo de respaldo

1. Revisar `df -h`, tamaño de `/var/backups/gamea-pki` y logs de Docker.
2. No borrar respaldos generales ni la raíz offline. La limpieza de restos
   `authelia-*` / `apply-*.log` es clase D y usa
   `auth/scripts/limpiar-restos.sh` (dry-run por defecto; `--apply` acepta
   archivos `authelia-*`/`apply-*.log` y directorios `authelia-*` con rutas
   explícitas y `CONFIRM_CLEANUP=YES`).
3. Si falla `gamea-pki-backup.service`: revisar `journalctl -u gamea-pki-backup.service`,
   passphrase en `/root/.config/gamea-pki/backup.pass` (sin imprimirla) y
   ejecutar `scripts/verificar-respaldo.sh` sobre el último archivo.
4. Copia externa semanal: sincronizar `.tar.gz.gpg` y `.sha256` a almacenamiento
   institucional y verificar hash. Sin copia externa verificada no hay DR.

## 7. Registro posterior al incidente

Añadir al documento correspondiente (o a `docs/13-pruebas.md` si es prueba):

```text
Fecha (UTC):
Responsable:
Incidente:
Impacto (CA/portal/auth/panel):
Detección:
Acciones y comandos:
Evidencia redactada (sin secretos):
Tiempo de recuperación:
Rollback usado (si aplica):
Acciones preventivas y responsable:
```
