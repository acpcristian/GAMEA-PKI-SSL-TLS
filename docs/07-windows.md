# 07. Certificados en Windows Server e IIS

## 1. Instalar CA Raíz
```powershell
.\windows\instalar-ca.ps1 -Fingerprint "<FINGERPRINT_ROOT_CA>"
```

## 2. Emitir e Instalar en IIS
```powershell
.\windows\solicitar-certificado.ps1 -Fqdn "siregar.elalto.gob.bo" -IisSiteName "Default Web Site"
```

El script genera la clave localmente, importa el certificado en `Cert:\LocalMachine\My`, configura el binding HTTPS en IIS y elimina archivos temporales PFX/contraseña. Requiere PowerShell 5.1 o superior, `step` en `PATH` y una consola elevada.

Opciones útiles:

| Parámetro | Efecto |
|---|---|
| `-KeepPrivateKey` | conserva `C:\PKI\certs\<fqdn>.key` para renovaciones |
| `-SkipIis` | solo emite e importa, sin tocar IIS |
| `-WorkDir <ruta>` | cambia el directorio temporal (por defecto `C:\PKI\certs`) |

Comportamiento en fallo: el PFX y el archivo de contraseña se borran siempre (`finally`); la clave privada solo se conserva con `-KeepPrivateKey`. Corregido el 2026-12-13: la versión anterior usaba process substitution, que es error de parseo en PowerShell 5.1.

### Renovación de un certificado existente

```powershell
.\windows\renovar-certificado.ps1 -Fqdn "siregar.elalto.gob.bo" -IisSiteName "Default Web Site"
```

Requiere el par `C:\PKI\certs\<fqdn>.crt` y `.key` (conservado con `solicitar-certificado.ps1 -KeepPrivateKey`), `step` en `PATH`, la Root CA en `C:\PKI\GAMEA-Root-CA.crt` y consola elevada. Opciones: `-WorkDir`, `-RootCert`, `-CaUrl` y `-SkipIis` (no toca IIS).

El script valida precondiciones, ejecuta `step ca renew` con las opciones antes de `<crt> <key>`, genera el PFX con contraseña aleatoria criptográfica en archivo temporal ASCII, importa en `Cert:\LocalMachine\My`, actualiza el binding HTTPS existente (falla si no existe) y elimina siempre PFX/contraseña; conserva `.crt`/`.key` para la siguiente renovación.

**Corregido 2026-12-23:** la versión anterior pasaba `--ca-url`/`--root` después de los argumentos posicionales y el `step ca renew` real los rechaza. También se reordenaron las opciones de `step` en `instalar-ca.ps1` y `solicitar-certificado.ps1`, y se añadieron precondiciones de `step`/administrador en `instalar-ca.ps1`. Validación estática: parser de Windows PowerShell 5.1 `PASS` en los tres scripts. **Pendiente:** prueba real en Windows Server + IIS (bloque 5.1), bloqueada por falta de acceso a SIREGAR `172.16.0.41` (`9000`/`3389` sin respuesta).

## 3. Alternativa sin `step`: bootstrap HTTP + huella

```powershell
New-Item -ItemType Directory -Force C:\PKI | Out-Null
curl.exe -fsSL -o C:\PKI\GAMEA-Root-CA.crt http://ssl.ca.elalto.gob.bo/roots.pem

# Debe haber 1 solo certificado en el archivo
(Get-Content C:\PKI\GAMEA-Root-CA.crt -Raw | Select-String 'BEGIN CERTIFICATE' -AllMatches).Matches.Count

# SHA-256 sobre DER (debe coincidir con `step certificate fingerprint` del servidor)
$pem = Get-Content C:\PKI\GAMEA-Root-CA.crt -Raw
$b64 = [regex]::Match($pem,'(?s)-----BEGIN CERTIFICATE-----(.+?)-----END CERTIFICATE-----').Groups[1].Value -replace '\s',''
$der = [Convert]::FromBase64String($b64)
$fp  = (([System.Security.Cryptography.SHA256]::Create()).ComputeHash($der) | ForEach-Object { $_.ToString('x2') }) -join ''
$fp

certutil -addstore -f Root C:\PKI\GAMEA-Root-CA.crt
certutil -store Root | findstr /i GAMEA
```

> En PowerShell 5.1, `curl` es alias de `Invoke-WebRequest`; usar siempre `curl.exe`.

## 4. Validar HTTPS con Schannel

Verificado 2026-12-12: el certificado del portal **no publica** `CRL Distribution Points` ni `Authority Information Access` (OCSP). Por eso Schannel devuelve `CRYPT_E_NO_REVOCATION_CHECK`.

Un certificado interno sin CRL/OCSP accesible puede fallar en `curl.exe` con:

```text
curl: (35) schannel: ... CRYPT_E_NO_REVOCATION_CHECK (0x80092012)
```

La cadena es válida; Windows no pudo consultar revocación. Validar con:

```powershell
curl.exe --ssl-revoke-best-effort -I https://ssl.ca.elalto.gob.bo/
curl.exe --ssl-revoke-best-effort -I https://ssl.ca.elalto.gob.bo:9000/health
```

No usar `--ssl-no-revoke` como práctica permanente; `--ssl-revoke-best-effort` mantiene la comprobación cuando está disponible. Los navegadores internos suelen aplicar soft-fail; si alguno bloquea, revisar política de revocación antes de desactivar comprobaciones.

