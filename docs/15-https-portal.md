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
- No requiere redeploy del portal: el router HTTPS se define en la configuración dinámica de Traefik. Verificar que la CA **no** se reinicie.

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

## 4. Configuración dinámica de Traefik

El archivo versionado es `config/traefik-custom-certificates.yaml`. Instalarlo como `/data/coolify/proxy/dynamic/custom-certificates.yaml`:

```bash
cd /root/gamea-pki
git pull
sudo install -m 644 config/traefik-custom-certificates.yaml \
  /data/coolify/proxy/dynamic/custom-certificates.yaml
```

Contenido: certificado + router HTTPS manual. El router HTTP de Coolify se mantiene para el bootstrap.

```yaml
tls:
  certificates:
    - certFile: /traefik/certs/ssl.ca.elalto.gob.bo.crt
      keyFile: /traefik/certs/ssl.ca.elalto.gob.bo.key

http:
  routers:
    portal-https:
      rule: "Host(`ssl.ca.elalto.gob.bo`)"
      entryPoints:
        - https
      priority: 100
      tls: {}
      service: portal-https

  services:
    portal-https:
      loadBalancer:
        servers:
          - url: "http://gamea-pki-portal:80"
```

El servicio `gamea-pki-portal` es el nombre de servicio de Docker Compose; Traefik lo resuelve por DNS interno. Si el servicio se renombra, actualizar la URL. Traefik vigila el directorio y recarga sin reiniciar.

> Entrypoint correcto en esta instancia: **`https`** (`--entrypoints.https.address=:443`). No usar `websecure`: Traefik lo descarta con `EntryPoint doesn't exist` y el router no se aplica.

## 5. Dominio en Coolify (HTTP para bootstrap)

En esta etapa **no** se cambia el dominio de Coolify a HTTPS: el portal necesita `http://ssl.ca.elalto.gob.bo/roots.pem` para el bootstrap con verificación de huella. El router HTTPS lo define `custom-certificates.yaml` (paso 4), no Coolify.

- Mantener `http://ssl.ca.elalto.gob.bo` y `http://panelssl.172.16.100.120.sslip.io` como están.
- No hace falta tocar el Certificate Resolver: el router manual no usa resolver ACME.
- El router HTTPS `portal-https` atiende `https://ssl.ca.elalto.gob.bo` y apunta a `gamea-pki-portal:80`.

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

### Rollback manual

Los respaldos están en `/root/gamea-pki/tls/backup/`:

```bash
sudo install -m 644 /root/gamea-pki/tls/backup/ssl.ca.elalto.gob.bo.crt.<STAMP> /data/coolify/proxy/certs/ssl.ca.elalto.gob.bo.crt
sudo install -m 600 /root/gamea-pki/tls/backup/ssl.ca.elalto.gob.bo.key.<STAMP> /data/coolify/proxy/certs/ssl.ca.elalto.gob.bo.key
sudo touch /data/coolify/proxy/dynamic/custom-certificates.yaml
```

> El fallo de la unidad queda en `systemctl --failed` y en journald. La alerta SMTP/Telegram se agrega en la fase de monitoreo; hasta entonces, revisar el timer y los logs.

## 8. Reversión

1. Retirar el bloque `http` de `custom-certificates.yaml` (o el archivo completo). El router HTTP de Coolify sigue sirviendo el portal.
2. No hace falta redeploy: Traefik recarga la configuración dinámica.
3. Si se migró el dominio a HTTPS en Coolify, volverlo a `http://ssl.ca.elalto.gob.bo`.
4. Eliminar los archivos de `/data/coolify/proxy/certs/` y `/root/gamea-pki/tls/`.

El portal queda operativo por HTTP como antes.

## Riesgos

- La clave privada del portal queda en el host; permisos `600` y directorio `700`.
- La renovación automática depende de que el contenedor de la CA esté healthy y el provisioner `clientes` siga habilitado. Si falla, el certificado actual sigue vigente y el timer reintenta; revisar `systemctl --failed` y journald.
- El redeploy del stack puede reiniciar la CA si Coolify recrea todos los servicios. Hacerlo en ventana y verificar con `docker ps`.
- Los clientes deben instalar la raíz GAMEA para que el navegador confíe en el certificado; el portal HTTP con huella sigue siendo el bootstrap.
- No agregar SAN de IP ni exponer el portal a Internet.
