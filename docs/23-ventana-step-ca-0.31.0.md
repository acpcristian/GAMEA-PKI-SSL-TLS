# 23. Ventana `step-ca` 0.30.2 → 0.31.0 y rotación de secretos

> **Estado: preparada, NO ejecutada.** Clase **C**. Autorización del operador
> 2026-12-21 para preparar y ejecutar la ventana, la rotación y la verificación
> de la clave SSH temporal. Requiere acceso SSH temporal, respaldo verificado y
> ventana anunciada. No se toca `ca.json`, la política, la CRL ni los
> certificados ya emitidos.

## 1. Alcance

| # | Acción | Clase | Estado |
|---|---|---|---|
| 1 | Actualizar la CA a `step-ca 0.31.0` + `apk upgrade` | C | Preparada (rama `ventana/step-ca-0.31.0`) |
| 2 | Rotar la passphrase del provisioner JWK de clientes | C | Procedimiento listo (§7) |
| 3 | Confirmar el retiro de la clave SSH temporal de `root` | A/B | Procedimiento listo (§8) |

Decisiones ya tomadas:

- La candidata vive en la rama **`ventana/step-ca-0.31.0`** (commit `af2d0fb`),
  **no** en `main`. `main` conserva `0.30.2@sha256:a2b178…` para que ningún
  redeploy accidental suba una versión no probada.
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

Escaneo offline con la base del scanner de Coolify (mismo método de
`docs/22` §1; localizar el volumen con `docker volume ls | grep -i grype` y
ajustar el nombre si difiere):

```bash
VOL=$(docker volume ls --format '{{.Name}}' | grep -i grype | head -n1)
echo "VOL=${VOL}"
docker run --rm --network none \
  -e GRYPE_DB_CACHE_DIR=/var/lib/grype \
  -v "${VOL}":/var/lib/grype:ro \
  anchore/grype:0.121.0 gamea-step-ca:candidata-0.31.0
```

Criterios de aceptación:

- 0 críticas con corrección disponible.
- Sin regresión de altas corregibles frente a §8.1 (47 altas, 11 críticas en
  la base `0.30.2`).
- Si `apk upgrade` no resuelve `brotli-libs` a `1.2.1-r0` (o superior), **no
  desplegar**: revisar el índice de Alpine del momento y registrar el hallazgo.

Volver a `main` en el clon antes de cualquier otra operación:

```bash
git checkout main
```

## 5. Despliegue

El despliegue se hace desde `main`, porque es la rama que Coolify sigue:

```bash
cd /root/gamea-pki
git checkout main
git merge --ff-only ventana/step-ca-0.31.0
git push origin main
```

Después, un único despliegue controlado (UI de Coolify o MCP). Registrar UUID y
horas UTC. No se cambia ningún otro archivo en el mismo despliegue.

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

2. Generar la passphrase nueva dentro del contenedor (nunca se imprime):

   ```bash
   docker exec "$CA" sh -c 'umask 077; head -c 48 /dev/urandom | base64 | tr -d "\n" > /home/step/secrets/'"${PROV}"'-password.new'
   ```

3. Re-cifrar la clave del provisioner con la passphrase nueva:

   ```bash
   docker exec -it "$CA" step ca provisioner update "${PROV}" \
     --password-file /home/step/secrets/${PROV}-password.new \
     --admin-subject step --admin-provisioner "Admin JWK" \
     --admin-password-file /home/step/secrets/password \
     --ca-url https://ssl.ca.elalto.gob.bo:9000 \
     --root /home/step/certs/root_ca.crt
   ```

   Si la CLI rechaza `--admin-password-file`, repetir con la variante ya
   documentada en `docs/05` (nota de §Separación de provisioners) y registrar
   la salida redactada. **No** continuar si el comando falla.

4. Sustituir el archivo de passphrase de forma atómica:

   ```bash
   docker exec "$CA" sh -c '
     set -e
     cd /home/step/secrets
     install -m 600 '"${PROV}"'-password.new '"${PROV}"'-password.tmp
     mv '"${PROV}"'-password.tmp '"${PROV}"'-password
     rm -f '"${PROV}"'-password.new
   '
   docker exec "$CA" ls -l /home/step/secrets/${PROV}-password
   ```

5. Validar emisión con la passphrase nueva (repetir el bloque de emisión de §6).
   Si falla, revertir con el archivo de §7.2.1 y volver a ejecutar el `update`
   con la passphrase anterior.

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

## 11. Plantilla de evidencia

| Campo | Valor |
|---|---|
| Inicio / fin (UTC) | |
| Responsable | |
| Respaldo usado (archivo + SHA-256) | |
| Restore-test (`provisioners`) | |
| Commit desplegado | |
| UUID de despliegue | |
| `/version` antes / después | `0.30.2` / |
| Grype candidata (C/H/M) | |
| Grype desplegada (C/H/M) | |
| Escaneo nativo (estado) | |
| Emisión de prueba (serial) | |
| Revocación de prueba (OK/FAIL) | |
| Rotación de passphrase (OK/FAIL) | |
| Huella SSH retirada | |
| Incidencias / rollback | |
