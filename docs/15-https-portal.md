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
- Ventana para redeploy del portal. Verificar que la CA **no** se reinicie.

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

En **Servers > localhost > Proxy > Dynamic Configurations > Add**, crear `custom-certificates.yaml`:

```yaml
tls:
  certificates:
    - certFile: /traefik/certs/ssl.ca.elalto.gob.bo.crt
      keyFile: /traefik/certs/ssl.ca.elalto.gob.bo.key
```

El archivo queda en `/data/coolify/proxy/dynamic/custom-certificates.yaml` y Traefik lo vigila.

## 5. Dominios en Coolify (HTTP + HTTPS)

En **Applications > gamea-step-ca > Domains**, para el servicio `gamea-pki-portal`:

- Cambiar el protocolo del dominio `ssl.ca.elalto.gob.bo` de HTTP a **HTTPS**.
- **Redirect HTTP to HTTPS: OFF** en esta etapa. Así se mantiene `http://ssl.ca.elalto.gob.bo/roots.pem` para el bootstrap con verificación de huella; si se activa, los clientes que aún no confían en la raíz fallan.
- `http://panelssl.172.16.100.120.sslip.io`: mantenerlo HTTP o retirarlo. El certificado solo cubre `ssl.ca.elalto.gob.bo`.
- **Advanced > Proxy > Certificate resolver: None** (usa el certificado custom, no ACME).
- Guardar y redeploy. Verificar que el contenedor de la CA conserve su uptime.

Cuando todos los clientes tengan la raíz instalada, se puede activar el redirect y agregar una excepción para `/roots.pem` (router HTTP de mayor prioridad o un dominio HTTP de bootstrap).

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

## 7. Renovación

El certificado del provisioner `clientes` tiene vigencia máxima de 720 h (30 días). Renovar cada **15 días**:

1. Reemitir con el mismo comando del paso 1.
2. Reemplazar `.crt` y `.key` en `/data/coolify/proxy/certs/` de forma atómica.
3. `touch` del YAML dinámico para forzar recarga de Traefik.
4. Verificar con `openssl s_client`.

Pendiente: unidad systemd `gamea-pki-portal-tls.timer` (reemisión + recarga + alerta).

## 8. Reversión

1. Retirar la entrada de `custom-certificates.yaml` (o el archivo completo).
2. Volver el dominio a `http://ssl.ca.elalto.gob.bo`.
3. Redeploy del portal.
4. Eliminar los archivos de `/data/coolify/proxy/certs/` y `/root/gamea-pki/tls/`.

El portal queda operativo por HTTP como antes.

## Riesgos

- La clave privada del portal queda en el host; permisos `600` y directorio `700`.
- El redeploy del stack puede reiniciar la CA si Coolify recrea todos los servicios. Hacerlo en ventana y verificar con `docker ps`.
- Los clientes deben instalar la raíz GAMEA para que el navegador confíe en el certificado; el portal HTTP con huella sigue siendo el bootstrap.
- No agregar SAN de IP ni exponer el portal a Internet.
