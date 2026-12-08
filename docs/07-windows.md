# 07. Certificados en Windows Server e IIS

## 1. Instalar CA Raíz
```powershell
.\windows\instalar-ca.ps1 -Fingerprint "<FINGERPRINT_ROOT_CA>"
```

## 2. Emitir e Instalar en IIS
```powershell
.\windows\solicitar-certificado.ps1 -Fqdn "siregar.elalto.gob.bo" -IisSiteName "Default Web Site"
```

El script genera la clave localmente, importa el certificado en `Cert:\LocalMachine\My`, configura el binding HTTPS en IIS y elimina archivos temporales PFX/contraseña.
