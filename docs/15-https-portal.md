# 15. HTTPS del portal

## Contexto

- `ssl.ca.elalto.gob.bo` **no existe en DNS público** (`NXDOMAIN` desde `1.1.1.1`). El portal es interno.
- Let's Encrypt HTTP-01 no es viable: no hay registro público ni exposición a Internet.
- Alternativa futura: DNS-01 con Cloudflare si se dispone de un token API para `elalto.gob.bo`.
- Decisión inicial: emitir un certificado **interno** con step-ca para `ssl.ca.elalto.gob.bo` y terminarlo en Traefik mediante **Custom SSL Certificates** de Coolify.

> El certificado debe ser **DNS-only**: SAN `ssl.ca.elalto.gob.bo`, sin SAN de IP. El bootstrap de la raíz sigue siendo HTTP con verificación de huella SHA-256.

## Requisitos

- Provisioner `clientes` (JWK) habilitado.
- Password del provisioner en `/home/step/secrets/clientes-password` dentro del contenedor de la CA.
- Traefik de Coolify con acceso a `/data/coolify/proxy/certs` y configuración dinámica.
- El router HTTPS se define con labels Docker en el compose: requiere redeploy de la app. El certificado se recarga sin reiniciar el proxy. Verificar que la CA no se reinicie o que vuelva healthy.

## 1. Emisión manual (staging)

```bash
CA=$(docker ps --filter 'name=gamea-step-ca' --format '{{.Names}}' | head -n1)
echo "$CA"

docker exec "$CA" step ca certificate ssl.ca.elalto.gob.bo /tmp/portal.crt /tmp/portal.key \
  --ca-url https://ssl.ca.elalto.gob.bo:9000 \
  --root /home/step/certs/root_ca.crt \
  --provisioner clientes \
  --password-file /home/step/secrets/clientes-password
```

El `--ca-url` resuelve a `127.0.0.1` dentro del contenedor por `extra_hosts`; no sale a la red.

## 2. Verificar SAN, cadena y vigencia

```bash
docker exec "$CA" step certificate inspect /tmp/portal.crt --short
docker exec "$CA" sh -c "grep -c 'BEGIN CERTIFICATE' /tmp/portal.crt"
docker exec "$CA" step certificate inspect /tmp/portal.crt --format json \
  | grep -A4 '"subjectAltName"'
```

Esperado:
- SAN únicamente `ssl.ca.elalto.gob.bo`.
- Sin `IP Address`.
- Cadena de 2 certificados (hoja + intermedio). Si solo hay 1:
  ```bash
  docker exec "$CA" sh -c \
    'cat /home/step/certs/intermediate_ca.crt >> /tmp/portal.crt'
  ```

## 3. Instalar en Traefik

```bash
sudo install -d -m 700 /data/coolify/proxy/certs
sudo install -d -m 700 /root/gamea-pki/tls

docker cp "$CA:/tmp/portal.crt" /root/gamea-pki/tls/portal.crt
docker cp "$CA:/tmp/portal.key" /root/gamea-pki/tls/portal.key
sudo chmod 600 /root/gamea-pki/tls/portal.key

sudo install -m 644 /root/gamea-pki/tls/portal.crt \
  /data/coolify/proxy/certs/ssl.ca.elalto.gob.bo.crt
sudo install -m 600 /root/gamea-pki/tls/portal.key \
  /data/coolify/proxy/certs/ssl.ca.elalto.gob.bo.key

docker exec "$CA" rm -f /tmp/portal.crt /tmp/portal.key
```

## 4. Router HTTPS (labels Docker) y certificado

El **certificado** se carga desde la configuración dinámica de Traefik; el **router** se define en `docker-compose.yml` con labels del proveedor Docker.

Motivo: el router manual por nombre (`service: http://gamea-pki-portal:80`) presentaba el certificado correcto pero devolvía **503 "Site not available"**: el servicio file provider no tenía backend porque Traefik no resolvía el nombre de Compose. El proveedor Docker ya sirve el router HTTP usando la IP del contenedor, por lo que es la vía estable.

`config/traefik-custom-certificates.yaml` contiene **solo** el certificado:

```yaml
tls:
  certificates:
    - certFile: /traefik/certs/ssl.ca.elalto.gob.bo.crt
      keyFile: /traefik/certs/ssl.ca.elalto.gob.bo.key
```

Labels en el servicio `gamea-pki-portal` (ya versionados en `docker-compose.yml`):

```yaml
labels:
  - "traefik.enable=true"
  - "traefik.http.routers.portal-https-docker.rule=Host(`ssl.ca.elalto.gob.bo`)"
  - "traefik.http.routers.portal-https-docker.entrypoints=https"
  - "traefik.http.routers.portal-https-docker.priority=200"
  - "traefik.http.routers.portal-https-docker.tls=true"
  - "traefik.http.routers.portal-https-docker.service=portal-https-docker"
  - "traefik.http.services.portal-https-docker.loadbalancer.server.port=80"
```

- `tls=true` sin `certresolver`: usa el certificado interno cargado por el file provider.
- `priority=200` lo hace prevalecer sobre el router manual antiguo (`priority=100`) mientras se retira.
- El proveedor Docker resuelve el backend por IP del contenedor; no depende de DNS de Compose.

> Entrypoint correcto en esta instancia: **`https`** (`--entrypoints.https.address=:443`). No usar `websecure`: Traefik lo descarta con `EntryPoint doesn't exist` y el router no se aplica.

### Despliegue

El cambio de labels requiere **redeploy de la aplicación** (no basta recargar el YAML dinámico). Hacerlo en ventana:

1. Confirmar respaldo reciente de la CA (`systemctl list-timers gamea-pki-backup.timer`, `/var/backups/gamea-pki`).
2. Merge controlado a `main` y deploy de `gamea-step-ca` en Coolify.
3. Verificar que la CA siga `healthy`; si Coolify recrea el stack completo, la CA se reinicia y vuelve sola.
4. Validar HTTPS (paso 6) y, solo entonces, instalar el YAML sin el router antiguo:

```bash
cd /root/gamea-pki
git pull --ff-only
sudo install -m 644 config/traefik-custom-certificates.yaml \
  /data/coolify/proxy/dynamic/custom-certificates.yaml
```

El router `portal-https` antiguo queda eliminado; el router `portal-https-docker` sigue. Traefik vigila el directorio y recarga sin reiniciar.

## 5. Dominio en Coolify (HTTP para bootstrap)

En esta etapa **no** se cambia el dominio de Coolify a HTTPS: el portal necesita `http://ssl.ca.elalto.gob.bo/roots.pem` para el bootstrap con verificación de huella. El router HTTPS lo define el label Docker `portal-https-docker` (paso 4); `custom-certificates.yaml` solo carga el certificado.

- Mantener `http://ssl.ca.elalto.gob.bo` y `http://panelssl.172.16.100.120.sslip.io` como están.
- No hace falta tocar el Certificate Resolver: el router HTTPS no usa resolver ACME.
- El router `portal-https-docker` atiende `https://ssl.ca.elalto.gob.bo` y usa la IP del contenedor del portal.

Cuando todos los clientes tengan la raíz instalada, se puede migrar el dominio a HTTPS en Coolify (con resolver None y Redirect HTTP to HTTPS OFF) y retirar el router manual.

## 6. Validación

Desde un equipo con la raíz GAMEA instalada:

```bash
# HTTPS con el certificado interno
curl -sS -I https://ssl.ca.elalto.gob.bo/
curl -sS https://ssl.ca.elalto.gob.bo/health

# Bootstrap HTTP sin redirect (debe seguir respondiendo 200)
curl -sS -I http://ssl.ca.elalto.gob.bo/
```

Si no hay raíz instalada, usar `-k` solo para diagnóstico:

```bash
curl -k -s -o /dev/null -w '%{http_code}\n' https://ssl.ca.elalto.gob.bo/
curl -k -s -o /dev/null -w '%{http_code}\n' https://ssl.ca.elalto.gob.bo/roots.pem
curl -k -s -o /dev/null -w '%{http_code}\n' https://ssl.ca.elalto.gob.bo:9000/health
```

Esperado: `200` en los tres. Un `503` con la página **"Site not available"** de Coolify significa que Traefik presentó el certificado pero el servicio del router no tiene backend; revisar que el label `portal-https-docker` esté aplicado y que el portal esté healthy.

Si el HTTP devuelve 301/308, el redirect quedó activo: desactivarlo para no romper `/roots.pem`.

Inspección TLS:

```bash
openssl s_client -connect 172.16.100.120:443 \
  -servername ssl.ca.elalto.gob.bo </dev/null 2>/dev/null \
  | openssl x509 -noout -fingerprint -sha256 -dates -ext subjectAltName
```

Esperado: SAN `DNS:ssl.ca.elalto.gob.bo`, emisor intermedio GAMEA, sin IP.

## 7. Renovación automática

El certificado del provisioner `clientes` tiene vigencia máxima de 720 h (30 días). El script `scripts/renovar-certificado-portal.sh`:

1. Sale sin cambios si al certificado actual le quedan más de **15 días** (chequeo diario).
2. Reemite con `step ca certificate` usando el provisioner `clientes`.
3. Verifica SAN solo DNS, cadena contra la raíz, coincidencia clave/certificado y vigencia.
4. Respalda el par anterior en `/root/gamea-pki/tls/backup/` (5 pares).
5. Instala `.crt`/`.key` de forma atómica y hace `touch` del YAML dinámico.
6. Verifica que Traefik sirva el certificado nuevo (huella SHA-256 y cadena) con `openssl s_client`.
7. Si la verificación falla, restaura el par anterior y sale con error.

No reinicia la CA ni el proxy.

### Instalación del timer

La vía recomendada es la ventana P0, que instala el timer junto con el firewall y genera rollback:

```bash
cd /root/gamea-pki
git pull --ff-only
sudo bash ./scripts/preflight-ventana-p0.sh
sudo bash ./scripts/ventana-p0.sh --apply
```

Instalación manual equivalente (solo si no se usa la ventana P0):

```bash
cd /root/gamea-pki
git pull --ff-only
sudo install -m 644 linux/systemd/gamea-pki-portal-tls.service /etc/systemd/system/
sudo install -m 644 linux/systemd/gamea-pki-portal-tls.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now gamea-pki-portal-tls.timer
systemctl list-timers gamea-pki-portal-tls.timer
```

### Prueba

Sin cambios (el certificado actual tiene >15 días):

```bash
sudo systemctl start gamea-pki-portal-tls.service
journalctl -u gamea-pki-portal-tls.service -n 30 --no-pager
```

Prueba real de emisión/instalación/verificación (reemplaza el certificado; los clientes ya confían en la raíz, no requiere acción):

```bash
sudo bash ./scripts/renovar-certificado-portal.sh --force
```

El timer corre a diario a las 04:15 (con hasta 15 min de dispersión). La renovación efectiva ocurre cuando faltan ≤15 días; con vigencia de 30 días hay margen para reintentos.

> **Renovación real ejecutada y validada el 2026-12-27:** el timer disparó el servicio a las 04:26:43 UTC y terminó con `Result=success` a las 04:26:49 UTC. El nuevo certificado activo es el serial `333184618387471913170103077260119473888` (`FAA905FAAB73C8FAE936D9F961DF7EE0`), `notBefore=2026-12-27T04:25:46Z`, `notAfter=2027-01-26T04:26:46Z`, SAN `DNS:ssl.ca.elalto.gob.bo`; disco y Traefik coinciden y la clave corresponde. El par anterior quedó en `/root/gamea-pki/tls/backup/ssl.ca.elalto.gob.bo.{crt,key}.20261227T042647Z`. Portal `/`, `/health`, `/roots.pem` y bootstrap HTTP `200`; CA `/health` `{"status":"ok"}`; contenedores sanos; siguiente disparo `2026-12-28T04:29:59Z`. Detalle en `docs/32`.

> **Umbral de aviso (repositorio, 2026-12-28):** el panel y los scripts
> operativos se alinearon a 15 días de aviso / 7 crítico (commit `fc468ae`),
> de modo que un certificado nuevo de 30 días queda `active` y solo pasa a
> `expiring` cuando se acerca la ventana de renovación de ≤15 días. Desplegado
> en `srv-sslpanel` el 2026-12-28 (13:30–13:32 UTC); ver `docs/33` §6.

### Rollback manual

Los respaldos están en `/root/gamea-pki/tls/backup/`:

```bash
sudo install -m 644 /root/gamea-pki/tls/backup/ssl.ca.elalto.gob.bo.crt.<STAMP> /data/coolify/proxy/certs/ssl.ca.elalto.gob.bo.crt
sudo install -m 600 /root/gamea-pki/tls/backup/ssl.ca.elalto.gob.bo.key.<STAMP> /data/coolify/proxy/certs/ssl.ca.elalto.gob.bo.key
sudo touch /data/coolify/proxy/dynamic/custom-certificates.yaml
```

> El fallo de la unidad queda en `systemctl --failed` y en journald. La alerta SMTP/Telegram se agrega en la fase de monitoreo; hasta entonces, revisar el timer y los logs.

## 8. Reversión

1. Revertir el commit de labels en `docker-compose.yml` y redesplegar la app; el portal sigue por HTTP.
2. El archivo `/data/coolify/proxy/dynamic/custom-certificates.yaml` puede quedarse solo con el certificado; no afecta al HTTP.
3. Si se migró el dominio a HTTPS en Coolify, volverlo a `http://ssl.ca.elalto.gob.bo`.
4. Si se elimina el certificado, retirar los archivos de `/data/coolify/proxy/certs/` y `/root/gamea-pki/tls/`.

El portal queda operativo por HTTP como antes.

## Riesgos

- La clave privada del portal queda en el host; permisos `600` y directorio `700`.
- La renovación automática depende de que el contenedor de la CA esté healthy y el provisioner `clientes` siga habilitado. Si falla, el certificado actual sigue vigente y el timer reintenta; revisar `systemctl --failed` y journald.
- El redeploy del stack puede reiniciar la CA si Coolify recrea todos los servicios. Hacerlo en ventana y verificar con `docker ps`.
- Los clientes deben instalar la raíz GAMEA para que el navegador confíe en el certificado; el portal HTTP con huella sigue siendo el bootstrap.
- No agregar SAN de IP ni exponer el portal a Internet.
