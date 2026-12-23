# 08. Automatización de Renovaciones

- **Vigencia recomendada inicial:** 30 días (`720h`), renovando al cumplir ~2/3 de su vida útil (día 20).
- **Linux (`systemd` timer):** ejecutar la renovación cada 12 horas mediante
  `linux/renovar-certificado.sh <fqdn> <nginx|apache2>` y las unidades
  `gamea-pki-renew@.service` / `gamea-pki-renew@.timer`.
- **Windows (`Task Scheduler`):** Ejecutar `windows/renovar-certificado.ps1 -Fqdn <fqdn>` diariamente (ver §6).
- **Coolify:** No sobrescribir certificados del proxy Traefik; usar volúmenes o hooks dedicados si un servicio requiere certificado interno de Smallstep.

## 1. Renovación Linux: comportamiento del script

`linux/renovar-certificado.sh <fqdn> [nginx|apache2]`:

1. Valida FQDN, servicio (`nginx` o `apache2`), existencia de certificado/clave
   y Root CA confiada.
2. Evita ejecuciones concurrentes con `flock` (`/run/lock/gamea-pki-renew-<fqdn>.lock`).
3. Respalda certificado y clave en un directorio temporal (`0600`/`0700`).
4. Ejecuta `step ca renew --force --expires-in <umbral>` (`--force` solo evita la
   pregunta de sobrescritura; el umbral sigue decidiendo si se renueva):
   - Por defecto el umbral es `auto` = **1/3 de la vigencia del certificado**
     (para 30 días renueva cuando quedan ≤ 10 días, día 20). Se puede fijar
     `EXPIRES_IN=240h` o forzar con `FORCE=1`.
   - Si el certificado aún no está por vencer, `step` no lo modifica y el script
     termina sin recargar el servicio.
5. Si el certificado cambió, normaliza permisos (`0644`/`0600`) y valida:
   - PEM legible y vigente (`openssl x509 -checkend 0`).
   - El certificado cubre el FQDN (`openssl x509 -checkhost`).
   - La clave privada corresponde al certificado (comparación de clave pública).
   - La cadena valida contra la Root CA (`openssl verify -CAfile ...`).
6. Valida la configuración del servicio **antes** de recargar:
   - `nginx -t` para `nginx`.
   - `apache2ctl configtest` (o `apachectl configtest`) para `apache2`.
7. Recarga con `systemctl reload <servicio>` solo si el servicio está activo.
8. Ante cualquier fallo posterior a la renovación (certificado inválido,
   configuración inválida o fallo de recarga), **restaura** el certificado y la
   clave previos y devuelve error.

Variables opcionales: `CA_URL`, `ROOT_CRT`, `CERT_DIR`, `EXPIRES_IN`,
`FORCE=1`, `DRY_RUN=1`, `LOCK_FILE`, `SKIP_LOCK=1` (solo pruebas).

## 2. Instalación del timer por FQDN

Dry-run (no modifica nada):

```bash
sudo ./linux/instalar-renovacion.sh --fqdn app.elalto.gob.bo --service nginx
```

Aplicar (requiere el certificado ya emitido; use `--allow-missing-cert` si se
instala antes de emitir):

```bash
sudo ./linux/instalar-renovacion.sh --fqdn app.elalto.gob.bo --service nginx --apply
```

El instalador:
- Copia `renovar-certificado.sh` a `/usr/local/sbin/gamea-pki-renovar.sh` (`0755`).
- Instala `gamea-pki-renew@.service` y `gamea-pki-renew@.timer` en
  `/etc/systemd/system/`.
- Crea `/etc/gamea-pki/renew/<fqdn>.env` (`0600`) con `FQDN`, `SERVICE`,
  `CA_URL`, `ROOT_CRT`, `CERT_DIR`, `EXPIRES_IN`.
- Respalda archivos previos en `/var/backups/gamea-pki/renovacion-<UTC>/`.
- Ejecuta `systemctl daemon-reload` y `systemctl enable --now gamea-pki-renew@<fqdn>.timer`
  (usar `--no-enable` para omitir la habilitación).

Timer: `OnCalendar=*-*-* 00,12:15:00`, `Persistent=true`,
`RandomizedDelaySec=30m`.

## 3. Validación y operación

```bash
# Prueba manual (una ejecución)
sudo systemctl start gamea-pki-renew@app.elalto.gob.bo.service

# Resultado y registro
systemctl status gamea-pki-renew@app.elalto.gob.bo.service
journalctl -u gamea-pki-renew@app.elalto.gob.bo.service -n 50 --no-pager

# Timers activos
systemctl list-timers 'gamea-pki-renew@*'

# Verificación del certificado servido
openssl x509 -in /etc/ssl/gamea/app.elalto.gob.bo.crt -noout -subject -issuer -dates -ext subjectAltName
```

Prueba aislada de regresión del script (sin tocar systemd, nginx/apache ni la
CA real; requiere bash y openssl):

```bash
bash linux/test/test-renovar.sh
# Resultado esperado: PASS=33 FAIL=0
```

## 4. Reversión

```bash
# Deshabilitar y retirar el timer del FQDN
sudo systemctl disable --now 'gamea-pki-renew@<fqdn>.timer'
sudo rm -f '/etc/systemd/system/gamea-pki-renew@<fqdn>.timer'
sudo systemctl daemon-reload

# Restaurar certificado/clave previos desde el respaldo del host
# (el respaldo temporal del script se elimina al terminar cada ejecución)
sudo install -m 0644 <crt-previo> /etc/ssl/gamea/<fqdn>.crt
sudo install -m 0600 <key-previo> /etc/ssl/gamea/<fqdn>.key
sudo nginx -t && sudo systemctl reload nginx   # o apache2ctl configtest / apache2
```

## 5. Estado de validación

- **Preparado y probado en aislamiento (2026-12-22/23):** `linux/test/test-renovar.sh`
  `PASS=33 FAIL=0` en Git Bash y en `srv-sslpanel` (Ubuntu 24.04, OpenSSL
  3.0.13), cubriendo renovación nginx/apache2, umbral automático, `FORCE=1`,
  certificado vigente sin recarga, SAN incorrecto, `nginx -t` fallido, fallo de
  `step` con escritura parcial, fallo de recarga y orden de opciones de
  `step ca renew`, con restauración verificada.
- **Defectos corregidos durante la validación (2026-12-23):** OpenSSL 3.0
  devuelve código 0 en `x509 -checkhost` aunque el nombre no coincida; ahora se
  valida el texto `does match certificate` en `renovar-certificado.sh` y
  `solicitar-certificado.sh`. Además, `step ca renew` real rechaza
  `--ca-url`/`--root` después de los argumentos posicionales; el script ahora
  pasa todas las opciones antes de `<crt> <key>`.
- **Prueba de integración contra la CA real (2026-12-23T02:47Z, sin tocar
  servicios de producción):** se emitió con `clientes` el certificado temporal
  `prueba-renovacion-20261223T024723Z.elalto.gob.bo`, se copió a un directorio
  temporal y se ejecutó `renovar-certificado.sh` con `FORCE=1` y `nginx`/
  `systemctl` simulados en `PATH`. Resultado: `rc=0`, serial
  `759DE764…` → `C81ECD61…`, cadena de 2 certificados, validación SAN/clave/
  cadena OK, `nginx -t` y `systemctl reload nginx` invocados; ambos
  certificados de prueba fueron revocados al finalizar y no quedaron restos.
- **Corregido 2026-12-23 (renovación por timer):** sin `FORCE=1` el script no
  pasaba `--force`, y `step` pide confirmación antes de sobrescribir el
  certificado; bajo `systemd`, sin terminal, la renovación habría fallado. La
  prueba contra la CA real no lo detectó porque usó `FORCE=1`. El simulador de
  `step` de `test-renovar.sh` ahora exige `--force`. Si un host ya tiene
  instalado `/usr/local/sbin/gamea-pki-renovar.sh`, hay que reinstalarlo.
- **Pendiente (5.2):** ejecutar la instalación y una renovación real en un host
  Linux de staging con Nginx/Apache y `systemd` reales, y registrar evidencia
  (fecha UTC, `journalctl`, `openssl x509`, recarga limpia y rollback probado).

## 6. Renovación Windows (preparada, pendiente de prueba real)

`windows/renovar-certificado.ps1 -Fqdn <fqdn>` renueva un par
`C:\PKI\certs\<fqdn>.crt`/`.key` existente, importa el PFX en
`Cert:\LocalMachine\My` y actualiza el binding HTTPS de IIS. Requiere PowerShell
5.1, `step` en `PATH`, Root CA local y consola elevada; `-SkipIis` omite IIS.

- **Corregido 2026-12-23:** `step ca renew` debe recibir `--force`, `--ca-url` y
  `--root` **antes** de `<crt> <key>`; la versión anterior los pasaba después y
  el CLI real los rechaza. Se añadieron precondiciones (`step`, Root CA,
  certificado/clave, administrador), RNG criptográfico para la contraseña del
  PFX, archivo temporal ASCII con limpieza garantizada, validación de binding
  existente y opción `-SkipIis`. También se reordenaron las opciones de `step`
  en `instalar-ca.ps1` y `solicitar-certificado.ps1`.
- **Validación estática:** parser de Windows PowerShell 5.1 (`5.1.26100.8115`)
  `PASS` en los tres scripts `windows/*.ps1`; `step ca renew` con opciones antes
  de posicionales validado contra la CA real en la prueba Linux del 2026-12-23.
- **Pendiente (5.1):** ejecutar emisión, renovación y Task Scheduler en un
  Windows Server + IIS reales; SIREGAR `172.16.0.41` no responde en `9000` ni
  `3389` desde la estación de trabajo ni desde `srv-sslpanel`.
