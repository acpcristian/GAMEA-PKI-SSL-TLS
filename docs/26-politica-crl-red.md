# 26. Política de emisión, CRL, auditoría de red y red `coolify` sin IPv6

> Evidencia de los bloques 3.1, 3.2, 4.1 y 1.4 de
> `docs/24-plan-implementacion-fases-olas.md`, ejecutada el **2026-12-22**
> (UTC) en `srv-sslpanel` (`172.16.100.120`). Sin secretos, contraseñas,
> tokens ni IP pública de salida en el repositorio.

## 1. Bloque 3.1 — Política de emisión en PostgreSQL

### Hallazgo y corrección

`ca.json` contenía la política institucional esperada, pero la CA tiene
`authority.enableAdmin=true`. En step-ca `0.31.0`, con `enableAdmin=true`,
los provisioners, admins y la política se cargan desde PostgreSQL
(`authority_policies`), no desde `authority.policy` de `ca.json`.

Estado inicial verificado: `authority_policies` con **0 filas**. Por eso la
primera prueba de emisión externa (`example.com`) fue aceptada por la CA;
el certificado se revocó de inmediato y se corrigió la configuración.

La política activa se cargó con la CLI oficial y credenciales de `Admin JWK`
(sujeto `step`, password en `/home/step/secrets/password`; nunca se imprime):

```bash
ADMIN=(--admin-subject step --admin-provisioner "Admin JWK"
  --admin-password-file /home/step/secrets/password
  --ca-url https://ssl.ca.elalto.gob.bo:9000
  --root /home/step/certs/root_ca.crt)

docker exec "$CA" step ca policy authority x509 allow dns step "${ADMIN[@]}"
for d in "*.elalto.gob.bo" "elalto.gob.bo" "*.ca.elalto.gob.bo" "*.gamea.gob.bo" "gamea.gob.bo"; do
  docker exec "$CA" step ca policy authority x509 allow dns "$d" "${ADMIN[@]}"
done
docker exec "$CA" step ca policy authority x509 wildcards deny "${ADMIN[@]}"
docker exec "$CA" step ca policy authority view "${ADMIN[@]}"
```

`step` se incluye porque step-ca valida el sujeto admin `step` contra la
política; si se omite, la actualización falla por bloqueo de admin
(`AdminLockOut`).

### Evidencia de aceptación

- `authority_policies` con **1 fila**; política visible con
  `step ca policy authority view`.
- Emisión institucional permitida: `prueba-politica-20261222b.elalto.gob.bo`
  emitida con `clientes` y revocada; serial
  `194013926340083408559615344978479284439`.
- Dominio externo rechazado:
  `The request was forbidden by the certificate authority: dns name "example.com" not allowed`
  (sin archivo de certificado generado).
- SAN IP rechazado:
  `The request was forbidden by the certificate authority: ip name "10.0.0.1" not allowed`.
- Nombres comodín literales denegados (`wildcards deny`).
- Certificados de prueba iniciales revocados:
  - `example.com`, serial `123221118646456943164490566461135944513`.
  - `prueba-politica-20261222.elalto.gob.bo`, serial
    `239911656255929483789350778984898395094`.

### Decisiones y pendientes

- SAN IP permanecen denegados; si en el futuro se requieren, agregar solo
  subredes/IP autorizados en `allow.ip` con aprobación clase C.
- ACME interno permanece **deshabilitado**: no hay registro DNS público/NAT
  entrante confirmado ni credenciales DNS-01.
- `config/ca-policy-template.json` se actualizó con `step` y notas; es
  plantilla de referencia, no la fuente activa cuando `enableAdmin=true`.
- `scripts/aplicar-politica.sh` ahora detecta `enableAdmin=true`, avisa y se
  niega a modificar `ca.json` (salvo `FORCE_CA_JSON=1` para claims), para no
  simular una política que step-ca ignoraría.

## 2. Bloque 3.2 — CRL

### Configuración aplicada

Respaldo previo de `ca.json`:
`/var/backups/gamea-pki/ca.json.pre-crl-20261222T041613Z` (modo 600).
Se agregó el bloque `crl` y se reinició `gamea-step-ca` en ventana:

```json
"crl": {
  "enabled": true,
  "generateOnRevoke": true,
  "cacheDuration": "24h",
  "renewPeriod": "8h",
  "idpURL": "https://ssl.ca.elalto.gob.bo:9000/1.0/crl"
}
```

Verificación: `/health` volvió a `ok`; `/1.0/version` = `0.31.0`;
`GET https://ssl.ca.elalto.gob.bo:9000/1.0/crl` responde
`http=200`, `Content-Type: application/pkix-crl` (DER, no PEM).

### Evidencia de generación y revocación

- CRL inicial: `Last Update: Dec 22 04:16:16 2026 GMT`,
  `Next Update: Dec 23 04:16:16 2026 GMT`, `X509v3 CRL Number: 0`,
  `X509v3 Issuing Distribution Point: critical` con
  `URI:https://ssl.ca.elalto.gob.bo:9000/1.0/crl`.
- Certificado de prueba `prueba-crl-20261222b.elalto.gob.bo`:
  serial hexadecimal `5549B163C8067E35005C79DBCB82EB57` (decimal
  `113367015204383678386607795464875207511`), emitido y revocado con
  `step ca revoke --cert/--key`.
- Tras la revocación, la CRL se regeneró automáticamente:
  `Last Update: Dec 22 04:16:56 2026 GMT`; contiene el serial
  `5549B163C8067E35005C79DBCB82EB57` y los seriales de las pruebas previas
  (`E10EF43B0F04997B83DBF51FD83D35ED` y
  `B47D4DE53BE72A1A4767B3711D9E7BD6`, entre otros).
- Prueba anterior `prueba-crl-20261222...`: serial
  `299153944794678273990456868685645428205` (`E10EF43B0F04997B83DBF51FD83D35ED`),
  revocado; la CRL se regeneró a las `04:16:43Z`.

### Limitación verificada de step-ca 0.31.0

`openssl verify -crl_check -CRLfile crl.pem` falla con
`error 44 at 0 depth lookup: different CRL scope`. Causa: step-ca `0.31.0`
incluye la extensión **crítica** Issuing Distribution Point en la CRL, pero
**no emite `crlDistributionPoints` en los certificados hoja** (revisado el
código de `authority/tls.go` de `v0.31.0`; no hay plantilla X.509 para
agregarlo). No es una falla de la revocación: el serial revocado sí está en
la CRL y el endpoint funciona.

Consecuencia: la CRL sirve para consulta/verificación por serial y para
clientes que validen la CRL explícitamente, pero la validación automática
`openssl verify -crl_check` de los certificados actuales no puede cerrarse
solo con esta configuración. Para cumplir el criterio completo de
`crlDistributionPoints` haría falta:

1. soporte upstream/plantilla X.509 que agregue `crlDistributionPoints` en
   los certificados hoja, o
2. un CA/plantilla personalizada, y
3. reemisión gradual de certificados existentes en una ventana aprobada.

Hasta entonces el bloque 3.2 se considera **parcial**: CRL activa,
regeneración en revocación y endpoint verificados; `crlDistributionPoints`
en hojas pendiente por limitación de la versión.

## 3. Bloque 4.1 — Auditoría de red pública, NAT y DNS (solo lectura)

### Evidencia del servidor y estación de administración

- Servidor `srv-sslpanel`: `ens160` `172.16.100.120/26`; gateway
  `172.16.100.65` responde ping; ruta IPv4 por `172.16.100.65`.
- DNS interno `172.16.100.2` resuelve `ssl.ca.elalto.gob.bo` →
  `172.16.100.120`.
- Resolver público `1.1.1.1`: `ssl.ca.elalto.gob.bo` **no existe**
  (`NXDOMAIN`). El registro público del nombre interno no está publicado.
- NS públicos observados: `elalto.gob.bo` → `ns1.elalto.gob.bo`;
  `gamea.gob.bo` → `ns.gamea.gob.bo`. Esto contradice la suposición
  documental de Cloudflare para `elalto.gob.bo`; no se editó la
  documentación canónica sin confirmación del operador.
- La estación de administración (`172.16.230.5/26`) alcanza
  `ssl.ca.elalto.gob.bo` en `80/443/9000`; al estar en red interna, esto
  **no** demuestra NAT público entrante.
- Prueba desde `srv-sslpanel` hacia SIREGAR `172.16.0.41:9000` (timeout 5 s):
  **sin respuesta TCP**; la ruta sale por gateway `172.16.100.65` (`src
  172.16.100.120`). Confirmar firewall/segmento con el administrador de red;
  bloquea la prueba real de Windows/IIS (5.1) y el inventario (5.3).
- Salida a Internet/NAT observada desde el servidor mediante servicio de
  consulta de IP; la IP pública de salida **no se registra en el
  repositorio**. NAT entrante / IP pública institucional: **pendiente de
  confirmación** con el administrador de red.
- IPv6 del host: `ens160` solo link-local, sin ruta global; la red Docker
  `coolify` tenía ULA `fd5a:6e25:5339::/64` antes del bloque 1.4 (ver §4).
- `ufw status`: inactivo; el control efectivo es `iptables`/`DOCKER-USER`
  (`GAMEA-PKI` y `GAMEA-PKI6`; ver `docs/10-seguridad.md`).
- Puertos TCP en escucha en el host: `22, 80, 443, 8000, 8080, 9000, 6001,
  6002`; la exposición real depende de NAT/firewall y no se modificó.

### Decisión

Sin registro DNS público para `ssl.ca.elalto.gob.bo` y sin NAT entrante
confirmado, ACME HTTP-01 no es viable y DNS-01 requiere token/API o
delegación `CNAME` que aún no existe. Se mantiene ACME interno deshabilitado.
El mecanismo DNS-01 y el NAT entrante quedan como puerta pendiente para
4.2 (`acme-dns` + Cert Warden).

## 4. Bloque 1.4 — Red `coolify` sin IPv6

### Respaldo y cambio

- Respaldo de red/contenedores y `upgrade.sh`:
  - `/var/backups/gamea-pki/network-coolify-20261222T041851Z`
  - `/var/backups/gamea-pki/network-coolify-20261222T041952Z`
- Red original: id `33a97b35e2dc…`, `EnableIPv6=true`, subredes
  `10.0.1.0/24` y `fd5a:6e25:5339::/64`, 8 contenedores conectados.
- `/data/coolify/source/upgrade.sh` línea 62 pasó de
  `docker network create --attachable --ipv6 coolify` a
  `docker network create --attachable coolify` (respaldo
  `upgrade.sh.pre` en el directorio de respaldo).
- Primer intento: el script de reenganche tenía un error de sintaxis
  (`docker network connect` duplicado); el rollback restauró la red con
  IPv6 y se reconectaron los 8 contenedores con sus IPv4 y alias. Sin
  impacto permanente; servicios verificados.
- Segundo intento exitoso: red nueva id
  `64e1f1effa7cb8a11287b968e32b44ca306b524ff850815c6de9b5906e886bdb`,
  `EnableIPv6=false`, `Driver=bridge`, `Attachable=true`, único IPAM
  `10.0.1.0/24` gateway `10.0.1.1`.
- Puente `br-64e1f1effa7c`: solo IPv6 link-local; sin ruta `fd5a` en
  `ip -6 route`.

### Contenedores reconectados (IPv4 y alias preservados)

| Contenedor | IPv4 | Alias adicionales |
|---|---|---|
| `coolify-proxy-error-pages` | `10.0.1.2` | — |
| `coolify-db` | `10.0.1.3` | `postgres` |
| `coolify-redis` | `10.0.1.4` | `redis` |
| `gamea-pki-admin` | `10.0.1.5` | `pki-admin` |
| `coolify-sentinel` | `10.0.1.6` | — |
| `gamea-authelia` | `10.0.1.7` | — |
| `coolify-proxy` | `10.0.1.8` | `traefik` |
| `coolify` | `10.0.1.9` | `coolify-realtime` |

### Validación

- Los 8 contenedores quedaron `Up`/`healthy`; portal `/` `200`,
  `/auth/` `200`, `/admin/` `302`, CA `:9000/health` `200`.
- `auth/scripts/validar-app-admin.sh` tras la recreación:
  **`OK=30 WARN=0 FAIL=0`**; `readyz` interno `200`;
  `/admin/api/system/health` y `/admin/api/inventory` `200` (con cabeceras
  `Remote-*` de prueba).
- El panel reporta inventario `32` certificados (`15` vencidos, `10` por
  vencer, `7` revocados, `0` errores de parseo) y salud `degraded` por los
  certificados históricos/de prueba vencidos; los checks de infraestructura
  (`ca_health`, `ca_version`, `postgres`, `portal_https`, `traefik`)
  responden.
- La decisión sobre repositorio privado / Deploy Key o GitHub App sigue
  pendiente (no forma parte de este cambio).

### Reversión

Restaurar `upgrade.sh` desde `upgrade.sh.pre` y recrear la red con IPv6
usando el respaldo `network-coolify.json` (subredes `10.0.1.0/24` y
`fd5a:6e25:5339::/64`, gateway IPv4 `10.0.1.1`), reconectando los
contenedores con sus IPv4/IPv6 y alias. Es una operación clase C: requiere
ventana y autorización. El control IPv6 `gamea-pki-firewall6.service` se
mantiene activo como defensa en profundidad.

## 5. Cierre y pendientes externos

Cerrados con evidencia: 1.1 (validación de passphrase; falta distribución
presencial), 1.4 (red sin IPv6), 2.2 (panel v2 de solo lectura y regresión),
3.1 (política activa en PostgreSQL) y la parte de CRL de 3.2.

Pendientes que requieren decisión/credenciales externas:

- 1.2: credenciales SMTP institucionales verificadas.
- 1.3: `step-ca 0.31.1` estable aún no publicada.
- 2.1/2.3: lista nominal, TOTP presencial y aprobación expresa para escritura.
- 3.2: `crlDistributionPoints` en certificados hoja (limitación step-ca 0.31.0).
- 4.1/4.2: confirmación de IP pública/NAT entrante y mecanismo DNS-01.
- 5.1/5.2/5.3: acceso a Windows Server real y host Linux de staging.
- 6.1/6.2/6.3: almacenamiento externo/DR, batería de 17 pruebas y capacitación.
