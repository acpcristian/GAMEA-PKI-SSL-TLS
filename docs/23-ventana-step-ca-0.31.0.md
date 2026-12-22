# 23. Ventana `step-ca` 0.30.2 → 0.31.0 y rotación de secretos

> **Estado: ejecutada el 2026-12-22 (02:12–02:31 UTC).** Clase **C**.
> Autorización del operador 2026-12-21 y excepción expresa para desplegar con
> 5 críticas residuales de módulos Go del binario upstream. Resultado: CA en
> `0.31.0` (commit `ea2107a`, deploy `pddsn5rcm…`), passphrase de `clientes`
> rotada, clave SSH temporal retirada. Evidencia en §11. No se tocó `ca.json`,
> la política, la CRL ni los certificados ya emitidos.

## 1. Alcance

| # | Acción | Clase | Estado |
|---|---|---|---|
| 1 | Actualizar la CA a `step-ca 0.31.0` + `apk upgrade` | C | **Hecho** (`ea2107a`, deploy `pddsn5rcm…`, `/version` `0.31.0`) |
| 2 | Rotar la passphrase del provisioner JWK de clientes | C | **Hecho** 02:29Z (misma clave re-cifrada; passphrase anterior rechazada) |
| 3 | Confirmar el retiro de la clave SSH temporal de `root` | A/B | **Hecho** 02:30Z (solo queda la clave `coolify`) |

Decisiones tomadas:

- La candidata se preparó en la rama `ventana/step-ca-0.31.0` (commit
  `af2d0fb`) y llegó a `main` por cherry-pick (`ea2107a`), porque la rama había
  partido de `5c21a48` antes del commit de docs `1b1a381`. Así `main` mantuvo
  `0.30.2` hasta que la candidata estuvo construida y escaneada.
- **Excepción aprobada por el operador:** el criterio «0 críticas corregibles»
  no se cumple con la última estable upstream (`0.31.1-rc1` sigue siendo
  prerelease). Quedan **5 críticas** en módulos Go embebidos (`stdlib go1.26.2`,
  `x/crypto v0.49.0`, `x/net v0.52.0`), 0 en paquetes del SO. La candidata baja
  de 61→5 críticas y 297→34 altas (Grype, misma base) y elimina el KEV
  `CVE-2026-111497` (brotli).
- La candidata cambia solo la base y añade `apk upgrade --no-cache`; no cambia
  `ca-entrypoint.sh`, el compose, volúmenes ni variables.
- Motivo de la actualización (`docs/22` §8.1): 58 hallazgos nativos en la
  imagen de la CA (11 críticas, 47 altas), incluido el KEV `CVE-2026-111497`
  (brotli). `apk upgrade` corrige los paquetes Alpine; `0.31.0` corrige los
  módulos Go embebidos (`stdlib`, `x/crypto`, `x/net`, `pgx`, `go-jose`…).
- Notas de release 0.31.0 revisadas: sin cambios de configuración obligatorios
  para una CA existente; el nuevo default ECDSA P-384 aplica solo a CAs nuevas;
  requiere Go ≥ 1.26; el propio release corrige `go-jose` a 4.1.6.

## 2. Preparación ya hecha

- Rama `ventana/step-ca-0.31.0` empujada a `origin`:
  ```dockerfile
  FROM smallstep/step-ca:0.31.0@sha256:6ff9152b060fda4002b866be24f483d2ec306e73ddcf5be7a6b0dea0c4da296a
  USER root
  RUN apk upgrade --no-cache
  COPY ca-entrypoint.sh /usr/local/bin/ca-entrypoint.sh
  RUN chmod 755 /entrypoint.sh /usr/local/bin/ca-entrypoint.sh
  USER step
  ```
- `main` con digests fijados (`c7b7e9d`): `postgres:16-alpine@sha256:e764…` y
  `smallstep/step-ca:0.30.2@sha256:a2b178…`.
- Este runbook y las referencias en `docs/20` y `docs/22` §9.

## 3. Preflight (obligatorio, solo lectura salvo el respaldo)

Ejecutar como `root` en `srv-sslpanel`. Definir primero:

```bash
CA=$(docker ps --filter 'publish=9000' --format '{{.Names}}' | head -n1)
echo "CA=${CA}"
date -u
```

```bash
# 3.1 Host y contenedores
systemctl --failed
df -h /var/lib/docker
free -m
docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}' | grep -E 'gamea|traefik|coolify'

# 3.2 CA funcional antes del cambio
curl -sS https://ssl.ca.elalto.gob.bo:9000/health; echo
curl -sS https://ssl.ca.elalto.gob.bo:9000/version; echo
docker exec "$CA" step ca provisioner list
docker exec "$CA" step ca provisioner update --help   # verificar flags de la CLI

# 3.3 Portal
curl -sS -o /dev/null -w 'HTTP %{http_code}\n' http://ssl.ca.elalto.gob.bo/
curl -sS -o /dev/null -w 'HTTPS %{http_code}\n' https://ssl.ca.elalto.gob.bo/

# 3.4 Custodia
docker exec "$CA" test ! -e /home/step/secrets/root_ca_key && echo 'root_ca_key ausente'
```

Respaldo fresco y verificado (no continuar sin esto):

```bash
systemctl start gamea-pki-backup.service
journalctl -u gamea-pki-backup.service -n 20 --no-pager
ls -lt /var/backups/gamea-pki/ | head -n 5

ARCH=$(ls -t /var/backups/gamea-pki/gamea-stepca-*.tar.gz.gpg | head -n1)
cd /var/backups/gamea-pki && sha256sum -c "${ARCH}.sha256"
cd /root/gamea-pki && ./scripts/verificar-respaldo.sh "${ARCH}" --restore-test
```

Criterio: `sha256sum -c` OK, restore-test con `provisioners=2`, y copia a
`D:\respaldo` con hash coincidente (mismo procedimiento de `docs/11`).

## 4. Construcción y escaneo de la candidata

Antes de tocar producción, construir y escanear la imagen candidata en el host:

```bash
cd /root/gamea-pki
git fetch origin
git checkout ventana/step-ca-0.31.0
git log --oneline -1

docker build -t gamea-step-ca:candidata-0.31.0 ./ca
docker image inspect gamea-step-ca:candidata-0.31.0 --format '{{.Id}} {{.Created}}'
```

Escaneo offline con la base del scanner de Coolify (imagen
`anchore/grype:<none>` id `621d56d1d681`, volumen
`coolify-grype-db` montado en `/db` en solo lectura, red deshabilitada y
socket de Docker en solo lectura):

```bash
docker run --rm --network none \
  -e GRYPE_DB_CACHE_DIR=/db -e GRYPE_DB_AUTO_UPDATE=false \
  -e GRYPE_CHECK_FOR_APP_UPDATE=false \
  -v coolify-grype-db:/db:ro \
  -v /var/run/docker.sock:/var/run/docker.sock:ro \
  621d56d1d681 -o json gamea-step-ca:candidata-0.31.0
```

Criterios de aceptación y resultado real (base Grype 2026-12-21):

- Criterio: 0 críticas con corrección disponible. **No se cumplió:** quedaron
  5 críticas en módulos Go embebidos del binario upstream (`stdlib go1.26.2`,
  `x/crypto v0.49.0`, `x/net v0.52.0`), 0 en paquetes del SO. El operador
  aprobó la excepción para desplegar.
- Sin regresión frente a la producción `0.30.2` con la misma base: 61 C / 297
  H / 136 M / 17 B → **5 C / 34 H / 12 M / 1 B**.
- `apk upgrade` resolvió `brotli-libs 1.2.1-r0`, `curl 8.24.0-r0`,
  `libcrypto3/libssl3 3.5.10-r0`, `zlib 1.4-r0` y el KEV `CVE-2026-111497`.

Volver a `main` en el clon antes de cualquier otra operación:

```bash
git checkout main
```

## 5. Despliegue

Hecho real: como la rama había partido de `5c21a48` y `main` ya tenía el commit
de docs `1b1a381`, el cambio se aplicó con
`git cherry-pick af2d0fb` → `ea2107a` y `git push origin main`. Después se
actualizó el clon `/root/gamea-pki` (`git checkout main && git pull --ff-only`)
y se lanzó **un** despliegue controlado por Coolify MCP (`deploy`, UUID
`pddsn5rcmk4h2qe6pgjtmexq`, 02:21:25–02:23:28Z, commit
`ea2107aff3120d0bbfb1b3b16e4fea9a50c4e6a4`). No se cambió ningún otro archivo
en ese despliegue.

## 6. Validación posterior (obligatoria)

```bash
CA=$(docker ps --filter 'publish=9000' --format '{{.Names}}' | head -n1)

curl -sS https://ssl.ca.elalto.gob.bo:9000/health; echo          # {"status":"ok"}
curl -sS https://ssl.ca.elalto.gob.bo:9000/version; echo         # "0.31.0"
docker exec "$CA" step ca provisioner list                        # Admin JWK + clientes

# Emisión descartable (15 min) con el provisioner de clientes
docker exec "$CA" step ca certificate prueba-ventana.elalto.gob.bo \
  /tmp/ventana.crt /tmp/ventana.key \
  --provisioner clientes --password-file /home/step/secrets/clientes-password \
  --ca-url https://ssl.ca.elalto.gob.bo:9000 \
  --root /home/step/certs/root_ca.crt --not-after 15m
docker exec "$CA" step certificate inspect /tmp/ventana.crt --short

# Revocación del certificado de prueba (mTLS con el propio par)
docker exec "$CA" step ca revoke \
  --cert /tmp/ventana.crt --key /tmp/ventana.key \
  --ca-url https://ssl.ca.elalto.gob.bo:9000 \
  --root /home/step/certs/root_ca.crt
docker exec "$CA" rm -f /tmp/ventana.crt /tmp/ventana.key

# Base de datos, portal y custodia
docker exec "$(docker ps --filter 'name=gamea-step-db' --format '{{.Names}}' | head -n1)" \
  pg_isready -U stepca -d stepca
curl -sS -o /dev/null -w 'HTTP %{http_code}\n' http://ssl.ca.elalto.gob.bo/
curl -sS -o /dev/null -w 'HTTPS %{http_code}\n' https://ssl.ca.elalto.gob.bo/
docker exec "$CA" test ! -e /home/step/secrets/root_ca_key && echo 'root_ca_key ausente'
docker exec "$CA" test -s /home/step/secrets/intermediate_ca_key && echo 'intermediate_ca_key presente'

# Monitor
systemctl start gamea-pki-monitor.service
journalctl -u gamea-pki-monitor.service -n 30 --no-pager   # exigir FAIL=0
```

Reejecutar el escaneo de la candidata ya desplegada (§4) y, tras el redeploy,
comprobar el escaneo nativo en Coolify (`get_vulnerabilities`).

## 7. Rotación de la passphrase del provisioner de clientes

### 7.1 Identificar el objeto correcto (paso 0)

El pendiente de `docs/22` §7.5 menciona «la contraseña de `certificado`», pero
la documentación (`docs/05`) y el restore-test registran **dos** provisioners:
`Admin JWK` y `clientes`. **No existe un provisioner `certificado`.** Antes de
rotar nada, confirmar el nombre real:

```bash
docker exec "$CA" step ca provisioner list
```

- Si el nombre es `clientes`, seguir §7.2.
- Si aparece otro nombre (p. ej. `certificado`), sustituirlo en `PROV` y
  detenerse a revisar su uso antes de continuar.
- Si el operador se refería a otra credencial (cuenta local, PFX de un host,
  contraseña de la base), **no** aplicar este procedimiento: es otro objeto.

```bash
PROV=clientes
```

### 7.2 Rotación

1. Respaldo del archivo actual (solo root) para poder revertir:

   ```bash
   install -d -m 700 /root/gamea-pki/secrets-backup
   docker cp "$CA":/home/step/secrets/${PROV}-password \
     /root/gamea-pki/secrets-backup/${PROV}-password.$(date -u +%Y%m%dT%H%M%SZ)
   chmod 600 /root/gamea-pki/secrets-backup/${PROV}-password.*
   ```

2. Generar la passphrase nueva y preparar temporales dentro del contenedor
   (`/dev/shm`, nunca se imprime la passphrase):

   ```bash
   docker exec "$CA" sh -c '
     set -eu; umask 077; D=/dev/shm/clientes-rot
     rm -rf "$D"; mkdir -m 700 "$D"
     head -c 48 /dev/urandom | base64 | tr -d "\n" > "$D/new.pass"
   '
   ```

3. **Importante:** `provisioner update` con `--password-file` pero **sin**
   `--private-key` no re-cifra la clave (el CLI ignora la nueva contraseña y
   `encryptedKey` queda igual; verificado en el código de `step`). El
   procedimiento correcto conserva la clave y solo rota la passphrase:
   extraer el JWE actual, descifrarlo con la passphrase vigente en `/dev/shm` y
   volver a subirlo cifrado con la nueva:

   ```bash
   docker exec "$CA" sh -c '
     set -eu; umask 077; D=/dev/shm/clientes-rot
     step ca provisioner list \
       | jq -r ".[] | select(.name==\"clientes\") | .encryptedKey" > "$D/enc.jwe"
     step crypto jwe decrypt --password-file /home/step/secrets/clientes-password \
       < "$D/enc.jwe" > "$D/dec.jwk"
     # sanity: el kid descifrado debe coincidir con el público
     test "$(jq -r .kid "$D/dec.jwk")" = \
       "$(step ca provisioner list | jq -r ".[]|select(.name==\"clientes\")|.key.kid")"
   '

   timeout 40 docker exec "$CA" step ca provisioner update clientes \
     --private-key /dev/shm/clientes-rot/dec.jwk \
     --password-file /dev/shm/clientes-rot/new.pass \
     --admin-subject step --admin-provisioner "Admin JWK" \
     --admin-password-file /home/step/secrets/password \
     --ca-url https://ssl.ca.elalto.gob.bo:9000 \
     --root /home/step/certs/root_ca.crt
   ```

   Aunque el CLI muestre antes `No admin credentials found...`, en producción
   autenticó con el admin y el `PUT /admin/provisioners/clientes` respondió
   `200`. Verificar que el `encryptedKey` cambió y que descifra con la nueva
   passphrase manteniendo `kid` y clave pública:

   ```bash
   docker exec "$CA" sh -c '
     set -eu; D=/dev/shm/clientes-rot
     step ca provisioner list \
       | jq -r ".[]|select(.name==\"clientes\")|.encryptedKey" > "$D/enc.new"
     cmp -s "$D/enc.jwe" "$D/enc.new" && { echo "ERROR: sin cambio"; exit 1; }
     step crypto jwe decrypt --password-file "$D/new.pass" < "$D/enc.new" > "$D/dec.new.jwk"
     test "$(jq -r .kid "$D/dec.jwk")" = "$(jq -r .kid "$D/dec.new.jwk")"
     jq -S "del(.d)" "$D/dec.jwk" > "$D/pub1"
     jq -S "del(.d)" "$D/dec.new.jwk" > "$D/pub2"
     cmp "$D/pub1" "$D/pub2"
   '
   ```

4. Sustituir el archivo de passphrase de forma atómica y borrar los temporales:

   ```bash
   docker exec "$CA" sh -c '
     set -eu; umask 077; D=/dev/shm/clientes-rot
     cd /home/step/secrets
     install -m 600 "$D/new.pass" clientes-password.tmp
     mv clientes-password.tmp clientes-password
     for f in "$D"/*; do [ -f "$f" ] && { shred -u "$f" 2>/dev/null || rm -f "$f"; }; done
     rm -rf "$D"
   '
   docker exec "$CA" ls -l /home/step/secrets/clientes-password
   ```

5. Validar emisión con la passphrase nueva (bloque de §6) y confirmar que la
   anterior ya **no** descifra el `encryptedKey` actual. Si la emisión falla,
   revertir: descifrar el `encryptedKey` vigente con la passphrase nueva, volver
   a ejecutar `update` con `--private-key` y `--password-file` apuntando al
   respaldo de §7.2.1, y restaurar el archivo anterior.

6. Distribución: la passphrase nueva se entrega por canal seguro a los
   operadores que emiten con `linux/solicitar-certificado.sh` o
   `windows/solicitar-certificado.ps1` (ambos piden provisioner y passphrase de
   forma interactiva). No se pega en el repositorio, el chat ni la
   documentación. El script de renovación del portal lee el archivo dentro del
   contenedor, por lo que no requiere cambios.

7. Comprobar que la renovación del portal sigue operativa sin forzar nada:

   ```bash
   systemctl start gamea-pki-portal-tls.service
   journalctl -u gamea-pki-portal-tls.service -n 30 --no-pager
   ```

   Si el certificado sigue vigente >15 días, el servicio termina sin renovar;
   eso es correcto. Solo con `--force` se reemite de verdad (y el script revierte
   si la validación falla).

## 8. Verificación y retiro de la clave SSH temporal de `root`

### 8.1 Verificación (solo lectura)

```bash
ls -l /root/.ssh/
awk '{print $1, $NF}' /root/.ssh/authorized_keys
ssh-keygen -lf /root/.ssh/authorized_keys
```

Contrastar huellas y comentarios con la clave temporal usada el 2026-12-18.
Registrar la lista de huellas (sin claves públicas completas si no hace falta).

### 8.2 Retiro (si la clave sigue presente)

1. Copia de seguridad y validación previa:

   ```bash
   install -d -m 700 /root/gamea-pki/ssh-backup
   cp -a /root/.ssh/authorized_keys \
     /root/gamea-pki/ssh-backup/authorized_keys.$(date -u +%Y%m%dT%H%M%SZ)
   chmod 600 /root/gamea-pki/ssh-backup/authorized_keys.*
   ```

2. Eliminar **solo** la línea de la clave temporal, identificándola por huella
   o comentario exacto (nunca borrar el archivo completo):

   ```bash
   # Ejemplo: eliminar por comentario exacto
   sed -i '/<comentario-exacto-de-la-clave-temporal>/d' /root/.ssh/authorized_keys
   ```

3. Validar la configuración y el acceso antes de cerrar la sesión:

   ```bash
   sshd -t && echo 'sshd OK'
   ssh-keygen -lf /root/.ssh/authorized_keys
   sshd -T | grep -E '^(permitrootlogin|pubkeyauthentication|passwordauthentication)'
   ```

4. Abrir una **nueva** sesión SSH con la clave legítima y confirmar acceso.
   Solo entonces cerrar la sesión antigua. Si no hay una segunda vía de acceso
   verificada, no retirar nada.

Criterio de cierre: la huella temporal ya no aparece, `sshd -t` OK y el acceso
legítimo funciona en una sesión nueva.

## 9. Rollback

| Escenario | Acción |
|---|---|
| La CA no arranca o `/health` falla | Revertir el merge en `main` (`git revert -m 1 <merge>` o `git reset` al commit anterior y push) y redesplegar; el volumen y la base no cambian |
| Emisión/revocación falla | Mismo rollback; si el fallo persiste con 0.30.2, restaurar el respaldo de la ventana (`docs/11`) |
| La rotación de passphrase falla | Re-ejecutar `provisioner update` con el archivo de `/root/gamea-pki/secrets-backup/` y restaurar el archivo de passphrase anterior |
| Se retiró la clave SSH equivocada | Restaurar `authorized_keys` desde `/root/gamea-pki/ssh-backup/` |

Criterio de aborto: cualquier `FAIL` en `/health`, versión, provisioners,
emisión, revocación, PostgreSQL o portal → rollback inmediato, sin continuar con
la rotación.

## 10. Después de la ventana (documentación)

Actualizar en el mismo día:

1. `docs/19` §1: el criterio de cierre dice `:9000/version` = `0.30.2`; pasa a
   `0.31.0`.
2. `README.md`: la mención a `step-ca:0.30.2` pasa a `0.31.0` (con digest).
3. `docs/22` §8 y §9: resultado real del escaneo posterior y cierre del plan.
4. `docs/20`: cerrar el pendiente de la ventana y el de la rotación; anotar la
   huella retirada (sin la clave).
5. `docs/05`: si la rotación cambió el procedimiento, corregir la nota.
6. Borrar o archivar la rama `ventana/step-ca-0.31.0` una vez fusionada.

## 11. Evidencia (ventana ejecutada)

| Campo | Valor |
|---|---|
| Inicio / fin (UTC) | 2026-12-22 02:12–02:31 (despliegue 02:21:25–02:23:28) |
| Responsable | Operador `root` en `srv-sslpanel` con asistente vía clave SSH temporal autorizada |
| Respaldo pre-ventana | `/var/backups/gamea-pki/gamea-stepca-20261222-021233.tar.gz.gpg` (59083 B), SHA-256 `6c0adf9ef373a9c3a67b89f548a304fda0e23c8e1780fa0df09053a9bcbe3a5f`; copia en `D:\respaldo` con hash coincidente |
| Restore-test pre (`provisioners`) | `2` (OK; advertencia esperada de Authelia sin WAL) |
| Respaldo post-rotación | `/var/backups/gamea-pki/gamea-stepca-20261222-023015.tar.gz.gpg` (62842 B), SHA-256 `33609eed99308ba320e4ef3e3c158af553e768d244ccc27bf24e30177878c4f0`; restore-test `provisioners=2`; copia en `D:\respaldo` con hash coincidente |
| Commit desplegado | `ea2107aff3120d0bbfb1b3b16e4fea9a50c4e6a4` |
| UUID de despliegue | `pddsn5rcmk4h2qe6pgjtmexq` |
| `/version` antes / después | `0.30.2` / `0.31.0` |
| Grype producción 0.30.2 (misma base) | 61 C / 297 H / 136 M / 17 B (+6 unknown) |
| Grype candidata 0.31.0 | 5 C / 34 H / 12 M / 1 B, 0 unknown |
| Grype imagen desplegada | 5 C / 34 H / 12 M / 1 B (idéntico a la candidata) |
| Escaneo nativo (estado) | **Completado 2026-12-22:** portal `ok` (02:43:16Z), PostgreSQL `ok` (02:38:37Z), CA `update_available` (02:41:03Z; etiqueta `ea2107a`). Resumen app: **46 problemas (9 C / 37 H)**, 0 explotados, frente a 58 (11 C / 47 H) de `01568ff`; el detalle sigue siendo Go embebido (`x/crypto`, `x/net`, `stdlib`) |
| Emisión de prueba | `prueba-ventana.elalto.gob.bo` serial `34668560437534477071152698239768249587` → revocada; `prueba-ventana2.elalto.gob.bo` serial `160900076311503699355423769781420368387` → revocada |
| Revocación de prueba | OK en ambos casos (`step ca revoke --cert --key`) |
| Custodia / portal / BD | `root_ca_key` ausente; `intermediate_ca_key` presente; portal HTTP/HTTPS 200; `pg_isready` acepta; monitor `FAIL=0` (WARN=1) |
| Rotación de passphrase | OK: `update` con `--private-key` descifrado y `--password-file` nuevo; `kid X94eoeI47Dorxqluwg7I7s8Ujrt82qbxlgMWYEwftN8` y clave pública conservados; passphrase anterior rechazada; emisión/revocación OK; `gamea-pki-portal-tls.service` sin error (no-op por vigencia >15 días) |
| Huella SSH retirada | `SHA256:0+V1NcQThWcDtEmoAK9trrF/v21F4zathBkhBbyUgBY` (`gamea-pki-admin@ssl.ca`); conservada `coolify` `SHA256:tfZ3jL58ObAfJdfU6K/mEPV9QUJFEvJ5xPV0P38Llo0`; `sshd -t` OK; nuevo intento SSH con la clave retirada → `Permission denied` |
| Incidencias / rollback | Sin rollback. Excepción aprobada: 5 críticas residuales Go upstream. El primer restore-test falló por invocar el script sin `BACKUP_PASSPHRASE_FILE` (no era fallo del respaldo); repetido con `/root/.config/gamea-pki/backup.pass` → OK |
