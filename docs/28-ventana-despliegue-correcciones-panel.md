# 28. Ventana: correcciones del panel y del portal

> **Estado: preparado el 2026-12-23, NO ejecutado.** Clase **C**: requiere
> ventana y autorización expresa. Cierra el pendiente 9 de `docs/20` §1.
> Los comandos no se han probado en el servidor; el preflight (§3) confirma los
> supuestos antes de cambiar nada.

## 1. Alcance

| Componente | Cambio | Cómo se despliega |
|---|---|---|
| Portal | Comandos correctos para verificar la huella de la raíz | Redeploy de `gamea-step-ca` en Coolify |
| Panel `/admin` | Huella del certificado, revocados, causa de `degraded`, auditoría rotada y nuevo diseño del dashboard | `auth/scripts/desplegar-app-admin.sh --apply` |

Detalle de las correcciones: `docs/25` §4. No cambian `ca.json`, la política, la
CRL, el compose de la CA, los volúmenes ni los certificados emitidos.

**Impacto principal.** El portal comparte aplicación con la CA y PostgreSQL: el
redeploy puede reiniciar los tres, y durante ese lapso no se puede emitir,
renovar ni revocar. En la ventana del 2026-12-22 el despliegue completo tardó
unos 2 minutos (`docs/23` §5). Los servicios que ya usan certificados emitidos
no dependen de ese reinicio. Al desplegar el panel, `/admin` se corta un momento.

**Orden:** primero el portal (con la CA y la base) y después el panel, para que
el panel se valide contra la red y la base definitivas.

**Se pueden separar.** El panel es un compose propio que se despliega en el host,
no desde Coolify: publicarlo no reconstruye ni reinicia la CA, PostgreSQL ni el
portal. Para sacar solo el dashboard: §3.1, §3.2, §4, §5.2, §6 y, si falla, §7.1.
El portal puede esperar a otra ventana.

## 2. Autorización

| Dato | Valor |
|---|---|
| Fecha y hora (UTC) | _por definir_ |
| Autoriza | _por definir_ |
| Ejecuta | _por definir_ |
| Commit de `main` a desplegar | _por definir (§4)_ |

Reservar 60 minutos. Evitar los trabajos programados: respaldo 03:30,
certificado del portal 04:15 y monitor 00/06/12/18:20 (hora del servidor;
confirmar con `systemctl list-timers 'gamea-pki-*'`).

## 3. Preflight

Todo en `srv-sslpanel`, como `root`, en **una misma sesión** (se reutilizan las
variables). Solo el respaldo escribe en disco.

### 3.1 Estado inicial

```bash
cd /root/gamea-pki
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
EVID="/var/backups/gamea-pki/ventana-panel-${STAMP}"
install -d -m 700 "$EVID"
CA=$(docker ps --filter 'name=gamea-step-ca' --format '{{.Names}}' | head -n1)
DB=$(docker ps --filter 'name=gamea-step-db' --format '{{.Names}}' | head -n1)
PORTAL=$(docker ps --filter 'name=gamea-pki-portal' --format '{{.Names}}' | head -n1)
PREV=$(git rev-parse HEAD)
echo "CA=$CA DB=$DB PORTAL=$PORTAL PREV=$PREV" | tee "$EVID/inicio.txt"

git status --short --branch
systemctl --failed
systemctl list-timers 'gamea-pki-*' --no-pager
df -h /var/lib/docker

docker inspect -f '{{.Name}} {{.Image}} {{.State.StartedAt}}' \
  "$CA" "$DB" "$PORTAL" gamea-pki-admin | tee "$EVID/imagenes-antes.txt"
curl -sS --cacert /etc/gamea-pki/root_ca.crt https://ssl.ca.elalto.gob.bo:9000/health; echo
curl -sS --cacert /etc/gamea-pki/root_ca.crt https://ssl.ca.elalto.gob.bo:9000/version; echo
docker exec "$CA" step ca provisioner list | grep '"name"' | tee "$EVID/provisioners-antes.txt"
docker exec "$CA" test ! -e /home/step/secrets/root_ca_key && echo 'root_ca_key ausente'
bash auth/scripts/validar-app-admin.sh | tee "$EVID/validacion-antes.txt"
```

**Continuar solo si:** las tres variables tienen valor, el clon está en `main` sin
archivos versionados modificados, `/health` da `ok`, la versión es `0.31.0`, los
provisioners son `Admin JWK` y `clientes`, y la validación termina en `FAIL=0`.

### 3.2 Respaldo verificado

```bash
systemctl start gamea-pki-backup.service
systemctl show gamea-pki-backup.service -p Result -p ExecMainStatus
ARCH=$(ls -t /var/backups/gamea-pki/gamea-stepca-*.tar.gz.gpg | head -n1)
ls -l "$ARCH"
sha256sum -c "${ARCH}.sha256"
BACKUP_PASSPHRASE_FILE=/root/.config/gamea-pki/backup.pass \
  bash scripts/verificar-respaldo.sh "$ARCH" --restore-test
```

**Continuar solo si:** el archivo es de esta ventana, la suma es correcta y la
restauración informa `provisioners=2` y `authority_policies=1`. Copiarlo a
`D:\respaldo` y comparar el hash (`docs/11`).

### 3.3 Conservar las imágenes actuales

El `Dockerfile` de la CA ejecuta `apk upgrade`, así que una reconstrucción puede
traer paquetes distintos aunque el código no cambie. Estas etiquetas conservan
las imágenes exactas de hoy:

```bash
docker tag "$(docker inspect -f '{{.Image}}' "$CA")" "gamea-step-ca:pre-${STAMP}"
docker tag "$(docker inspect -f '{{.Image}}' "$PORTAL")" "gamea-pki-portal:pre-${STAMP}"
docker images --format '{{.Repository}}:{{.Tag}} {{.ID}}' | grep -- "pre-${STAMP}"
```

## 4. Integrar en `main`

Desde la estación de trabajo, mediante un pull request de
`fix/panel-huella-revocados-auditoria` hacia `main`. Antes de integrar:

- comprobar que no hay otros commits pendientes de desplegar que toquen `ca/`,
  `portal/` o `docker-compose.yml`;
- comprobar en Coolify, en `gamea-step-ca`, que integrar en `main` no dispara un
  despliegue automático (reiniciaría la CA): **Auto Deploy** en la configuración
  avanzada, la rama vigilada en el origen Git y el historial de despliegues. Si
  está activo, desactivarlo o integrar solo dentro de la ventana.
  Consulta del 2026-12-23: **Auto Deploy activado**, rama `main`, commit `HEAD`;
  el historial (38 despliegues) solo ofrece los orígenes manual, API y MCP, ninguno
  de webhook. El mismo día, con autorización, se cambió a **Manual deployments
  only** sin redesplegar. Comprobar que sigue así antes de integrar; para volver
  atrás, elegir «Deploy on push (webhooks)» en la misma pantalla.

Anotar en §2 el commit resultante. Después, en el servidor:

```bash
git fetch origin
git log --oneline "${PREV}..origin/main"
git diff --stat "$PREV" origin/main -- ca portal docker-compose.yml
```

**Continuar solo si** el `diff` muestra únicamente `portal/index.html`.

```bash
git pull --ff-only
git log --oneline -1
```

## 5. Ejecución

### 5.1 Portal

1. En Coolify, abrir la aplicación `gamea-step-ca` y confirmar que no hay otro
   despliegue en curso.
2. Pulsar **Redeploy** una sola vez. No editar el compose en la interfaz:
   guardarlo lanza otro despliegue (`docs/22`).
3. Esperar a que termine, confirmar que usó el commit de §2 y anotar su UUID.

```bash
CA=$(docker ps --filter 'name=gamea-step-ca' --format '{{.Names}}' | head -n1)
DB=$(docker ps --filter 'name=gamea-step-db' --format '{{.Names}}' | head -n1)
PORTAL=$(docker ps --filter 'name=gamea-pki-portal' --format '{{.Names}}' | head -n1)
docker ps --format 'table {{.Names}}\t{{.Status}}' | grep gamea
docker inspect -f '{{.Name}} {{.Image}} {{.State.StartedAt}}' \
  "$CA" "$DB" "$PORTAL" | tee "$EVID/imagenes-despues.txt"

curl -sS --cacert /etc/gamea-pki/root_ca.crt https://ssl.ca.elalto.gob.bo:9000/health; echo
curl -sS --cacert /etc/gamea-pki/root_ca.crt https://ssl.ca.elalto.gob.bo:9000/version; echo
docker exec "$DB" pg_isready -U stepca -d stepca
docker exec "$CA" step ca provisioner list | grep '"name"' | diff "$EVID/provisioners-antes.txt" - && echo 'provisioners sin cambios'
curl -sS -o /dev/null -w 'CRL %{http_code}\n' --cacert /etc/gamea-pki/root_ca.crt https://ssl.ca.elalto.gob.bo:9000/1.0/crl
curl -sS http://ssl.ca.elalto.gob.bo/ | grep -c 'step certificate fingerprint'
```

**Continuar solo si:** los contenedores están `healthy`, `/health` da `ok`, la
versión sigue en `0.31.0`, los provisioners no cambiaron, la CRL responde `200` y
el último comando devuelve `1` o más. Si algo falla, ir a §7.

Si el identificador de imagen de la CA cambió respecto de `imagenes-antes.txt`,
ejecutar también la emisión y revocación de prueba de `docs/23` §6.

### 5.2 Panel

```bash
bash auth/scripts/desplegar-app-admin.sh
```

**Continuar solo si** termina en `Preflight OK`, sin `[FAIL]` ni conflictos de
router. Luego:

```bash
CONFIRM_DEPLOY=YES bash auth/scripts/desplegar-app-admin.sh --apply | tee "$EVID/panel-apply.txt"
```

El script guarda la auditoría, etiqueta la imagen anterior para el rollback
(anotar `gamea-pki-admin:rollback-…`), construye, despliega y comprueba que
`/admin` exige sesión. Si `/admin` queda mal protegido, **retira el panel** y no
repone el anterior: en ese caso, §7.1.

## 6. Validación

```bash
bash auth/scripts/validar-app-admin.sh | tee "$EVID/validacion-despues.txt"

# Las dos huellas deben ser idénticas
docker exec "$CA" step certificate fingerprint /home/step/certs/root_ca.crt
curl -fsSL http://ssl.ca.elalto.gob.bo/roots.pem | openssl x509 -outform DER | sha256sum

# Revocados registrados en la base
docker exec "$DB" psql -U stepca -d stepca -Atc 'SELECT count(*) FROM revoked_x509_certs;'

systemctl start gamea-pki-monitor.service
journalctl -u gamea-pki-monitor.service -n 30 --no-pager
```

En el navegador, con sesión 2FA, en `https://ssl.ca.elalto.gob.bo/admin/`:

| # | Comprobación | Resultado esperado |
|---|---|---|
| 1 | Huella SHA-256 de la raíz | Igual a la de `step certificate fingerprint` |
| 2 | Estado general | `operativo` aunque haya vencidos históricos; si es `degradado`, muestra la causa |
| 3 | Revocados del inventario | Coinciden con el conteo de la base; si no, explicar la diferencia antes de cerrar |
| 4 | Auditoría | Conserva las entradas previas y la exportación funciona |
| 5 | Certificados por vencer | Anotar servidor y responsable de cada uno, o si es de prueba |
| 6 | Dashboard nuevo | Las cinco secciones cargan, sin errores de CSP en la consola del navegador |

La ventana se cierra con `FAIL=0` en la validación y en el monitor, y las seis
comprobaciones cumplidas.

## 7. Reversión

Criterio de aborto: `/health` distinto de `ok` 5 minutos después del despliegue,
cambio inesperado en los provisioners, `/admin` accesible sin sesión o cualquier
`FAIL` nuevo en la validación.

### 7.1 Panel

No toca la CA. Usar la etiqueta anotada en §5.2:

```bash
ROLLBACK_TAG='gamea-pki-admin:rollback-<STAMP>'
docker tag "$ROLLBACK_TAG" gamea-pki-admin:local
docker compose -f /root/gamea-pki/auth/app-admin/docker-compose.yml up -d --no-build --force-recreate
bash auth/scripts/validar-app-admin.sh
```

Sirve también si el script retiró el contenedor. La imagen anterior ignora la
variable nueva `AUDIT_BACKUPS`, por lo que no hace falta revertir el compose. El
volumen de auditoría se conserva.

Si `/admin` responde **sin pedir sesión**, retirarlo de inmediato y no reponerlo
hasta conocer la causa:

```bash
docker compose -f /root/gamea-pki/auth/app-admin/docker-compose.yml down
```

### 7.2 Portal

Si la CA está sana y solo falla la página, no hace falta un rollback urgente.
Para volver atrás: revertir en `main` el cambio de `portal/index.html` mediante
otro pull request y repetir **un** redeploy. Implica otro posible reinicio de la CA.

### 7.3 CA o PostgreSQL

1. Reunir evidencia antes de actuar:

   ```bash
   docker logs --tail 100 "$CA"
   docker logs --tail 100 "$DB"
   ```

2. Seguir `docs/19`. No borrar volúmenes ni relanzar despliegues en cadena.
3. Si la causa es la imagen reconstruida, revertir el commit **no** basta: el
   `apk upgrade` traería los mismos paquetes. La copia exacta es
   `gamea-step-ca:pre-<STAMP>` (§3.3); ponerla en servicio cambia la forma de
   despliegue y exige autorización propia.
4. Restaurar el respaldo de §3.2 solo si hay daño de datos: clase **D**, con
   autorización expresa.

## 8. Después de la ventana

1. Completar la evidencia de abajo, sin cookies, códigos TOTP ni contraseñas.
2. Cerrar el pendiente 9 de `docs/20` y actualizar `docs/25` §4.
3. Conservar las etiquetas `pre-…` y `rollback-…` hasta confirmar estabilidad;
   su retiro posterior requiere autorización.

| Evidencia | Valor |
|---|---|
| Inicio / fin (UTC) | |
| Commit anterior / desplegado | |
| Respaldo y SHA-256 | |
| UUID del despliegue | |
| ¿Cambió la imagen de la CA? | |
| Etiqueta de rollback del panel | |
| `validar-app-admin.sh` antes / después | |
| Huellas coincidentes | |
| Incidencias o rollback | |
