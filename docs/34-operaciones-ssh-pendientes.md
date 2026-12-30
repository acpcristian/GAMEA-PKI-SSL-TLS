# 34. Operaciones pendientes por SSH en `srv-sslpanel`

> **Fecha:** 2026-12-30
> **Clase:** A (procedimiento y comandos; su ejecución en producción es clase C/D según corresponda).
> **Objetivo:** concentrar en un solo documento los comandos para ejecutar las operaciones pendientes desde un cliente SSH, sin guardar contraseñas, secretos ni tokens.

## 0. Reglas de manejo

- No escribir contraseñas en este documento, en el repositorio, en el chat ni en archivos de log.
- Preferir una cuenta temporal con clave SSH y `sudo` sin contraseña solo durante la ventana; retirarla al finalizar.
- No cambiar la visibilidad del repositorio antes de configurar y probar el origen Deploy Key/GitHub App en Coolify.
- No ejecutar cambios de red, DNS, Authelia o contenedores sin ventana, respaldo y reversión.
- Registrar fecha UTC, responsable, comandos ejecutados y salida redactada sin secretos.

## 1. Verificar el host y la cuenta temporal `certificado`

Ejecutar en `srv-sslpanel` como `root` (o con `sudo`):

```bash
hostname
hostname -I
date -u +%Y-%m-%dT%H:%M:%SZ
getent passwd certificado || echo 'AUSENTE: certificado'
```

Si la cuenta no existe, crearla temporalmente:

```bash
sudo useradd -m -s /bin/bash certificado
sudo usermod -aG sudo certificado
sudo install -d -m 700 -o certificado -g certificado /home/certificado/.ssh
sudo cp /home/cponce/.ssh/authorized_keys /home/certificado/.ssh/authorized_keys
sudo chown -R certificado:certificado /home/certificado/.ssh
sudo chmod 600 /home/certificado/.ssh/authorized_keys
```

Habilitar `sudo` sin contraseña solo para la ventana:

```bash
printf '%s\n' 'certificado ALL=(ALL) NOPASSWD: ALL' \
  | sudo tee /etc/sudoers.d/90-certificado-temp >/dev/null
sudo chmod 0440 /etc/sudoers.d/90-certificado-temp
sudo visudo -cf /etc/sudoers.d/90-certificado-temp
```

Verificar desde la estación de trabajo:

```powershell
ssh -i "$env:USERPROFILE\.ssh\gamea_pki_admin" -o IdentitiesOnly=yes `
  certificado@172.16.100.120 'hostname; id; sudo -n true && echo SUDO_NOPASSWD_OK'
```

Resultado esperado: `srv-sslpanel`, UID de `certificado`, `SUDO_NOPASSWD_OK`.
Si se necesita contraseña en lugar de clave, fijarla interactivamente con
`sudo passwd certificado`; nunca escribirla en este documento.

## 2. Exportar y copiar el respaldo más reciente a `D:\respaldo`

### 2.1 En `srv-sslpanel`

> El helper está en el repositorio desde el commit del 2026-12-30; si el
> checkout de `/root/gamea-pki` todavía no lo tiene, usar la alternativa manual.

Opción recomendada (valida SHA-256 antes y después de copiar; `--dry-run` permite una comprobación previa):

```bash
cd /root/gamea-pki
sudo bash scripts/exportar-respaldo.sh --dry-run --dest-dir /home/cponce/export-respaldo --owner cponce
sudo bash scripts/exportar-respaldo.sh --dest-dir /home/cponce/export-respaldo --owner cponce
```

Resultado esperado: `EXPORT_OK`, `backup=/home/cponce/export-respaldo/gamea-stepca-....tar.gz.gpg` y `sha256=...`.

Alternativa manual equivalente:

```bash
sudo install -d -m 700 -o cponce -g cponce /home/cponce/export-respaldo
LATEST=$(sudo bash -c 'ls -t /var/backups/gamea-pki/gamea-stepca-*.tar.gz.gpg | head -n1')
test -n "$LATEST" || { echo 'ERROR: no hay respaldos recientes'; exit 1; }
echo "$LATEST"
sudo install -m 600 -o cponce -g cponce "$LATEST" "$LATEST.sha256" /home/cponce/export-respaldo/
ls -l /home/cponce/export-respaldo/
```

### 2.2 En la estación Windows

```powershell
scp -i "$env:USERPROFILE\.ssh\gamea_pki_admin" -o IdentitiesOnly=yes `
  cponce@172.16.100.120:/home/cponce/export-respaldo/* D:\respaldo\
```

Verificar el hash del archivo más reciente:

```powershell
$f = Get-ChildItem 'D:\respaldo\gamea-stepca-*.tar.gz.gpg' |
  Sort-Object LastWriteTime -Descending | Select-Object -First 1
$f | Format-List Name,Length,LastWriteTime
$expected = ((Get-Content "$($f.FullName).sha256" -Raw).Trim() -split '\s+')[0].ToLowerInvariant()
$actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $f.FullName).Hash.ToLowerInvariant()
if ($expected -eq $actual) { 'HASH_OK' } else { 'HASH_MISMATCH' }
```

Solo continuar si aparece `HASH_OK`.

### 2.3 Limpiar la carpeta temporal del servidor

```powershell
ssh -i "$env:USERPROFILE\.ssh\gamea_pki_admin" -o IdentitiesOnly=yes `
  cponce@172.16.100.120 'test -d /home/cponce/export-respaldo && rm -rf -- /home/cponce/export-respaldo && echo cleanup_ok'
```

## 3. Configurar repositorio privado en Coolify (ventana UI)

La API de Coolify `4.7.13` no permite asignar `private_key_uuid` a la app
existente `gamea-step-ca` ni cambiar su origen público a Deploy Key mediante
`PATCH /api/v1/applications/{uuid}`. El procedimiento requiere la UI o una
ventana de migración:

1. En GitHub, generar/clave pública de una Deploy Key de solo lectura o crear
   una GitHub App con acceso solo al repositorio `acpcristian/GAMEA-PKI-SSL-TLS`.
2. En Coolify, crear la clave privada correspondiente y cambiar el origen de
   `gamea-step-ca` de GitHub público a Deploy Key/GitHub App.
3. Verificar que Coolify puede leer el repositorio y hacer un despliegue de
   prueba controlado.
4. Solo después, cambiar la visibilidad del repositorio a privado.
5. Rollback: restaurar el origen público y la visibilidad anterior si el
   despliegue de prueba falla.

No crear claves huérfanas ni dejar claves de deploy sin uso.

## 4. Verificación de bloqueos de red y solicitudes a Redes

Desde `srv-sslpanel`:

```bash
for hp in 172.16.0.41:9000 172.16.0.41:443 172.16.0.41:3389 \
          correo.gamea.gob.bo:25 correo.gamea.gob.bo:465 correo.gamea.gob.bo:587; do
  h=${hp%:*}; p=${hp#*:}
  if timeout 5 bash -c "exec 3<>/dev/tcp/$h/$p" 2>/dev/null; then
    echo "$hp open"
  else
    echo "$hp closed_or_timeout"
  fi
done
```

Las solicitudes y el mensaje listo para el administrador de red están en
`docs/27-checklist-red-pendientes.md` §2:
- Egreso SMTP desde `172.16.100.120` hacia `correo.gamea.gob.bo` (`25/465/587`)
  o relay interno alternativo.
- Acceso a SIREGAR `172.16.0.41` en `9000/443/3389` para prueba Windows/IIS.
- Confirmación de IP pública/NAT y mecanismo DNS-01 para ACME.

## 5. Operaciones Authelia pendientes de ventana

Antes de tocar `users.yml` o Authelia, respaldar y coordinar ventana:

```bash
cd /root/gamea-pki/auth
TS=$(date -u +%Y%m%dT%H%M%SZ)
sudo install -d -m 700 /var/backups/gamea-pki
sudo cp -a users.yml "/var/backups/gamea-pki/users.yml.pre-baja-${TS}"
sudo test -s "/var/backups/gamea-pki/users.yml.pre-baja-${TS}"
```

Para la prueba de baja de un usuario de prueba:
1. Retirar el bloque del usuario de prueba de `users.yml`.
2. Validar el YAML (`python3 -c 'import yaml; yaml.safe_load(open("users.yml"))'`).
3. Recrear el contenedor según `docs/17-pruebas-authelia.md` §8.1.
4. Revocar el TOTP del usuario con:
   ```bash
   docker compose -f docker-compose.authelia.yml exec -T gamea-authelia \
     authelia storage user totp delete <usuario> \
     --config /config/configuration.yml
   ```
5. Verificar rechazo de login y expiración/revocación de sesión desde navegador;
   documentar en `docs/17` §4.
6. Rollback: restaurar el respaldo de `users.yml` y recrear Authelia.

No ejecutar este bloque sin confirmación de que existe un usuario de prueba
nominal y una ventana autorizada.

## 6. Retirar la cuenta temporal al cerrar la ventana

Como `root` en `srv-sslpanel`:

```bash
sudo rm -f /etc/sudoers.d/90-certificado-temp
sudo userdel -f -r certificado
getent passwd certificado || echo 'certificado retirado'
```

Verificar además que no queden procesos, crontab ni archivos temporales del
usuario.

## 7. Evidencia a registrar

```text
Fecha UTC:
Responsable:
Host:
Operación:
Comandos ejecutados:
Salida redactada (sin contraseñas/tokens/claves):
Resultado:
Rollback aplicado:
Próximo paso:
```
