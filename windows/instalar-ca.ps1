<#
.SYNOPSIS
    Instala el certificado raiz institucional de GAMEA en Cert:\LocalMachine\Root.
.EXAMPLE
    .\instalar-ca.ps1 -Fingerprint "<SHA256>"
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$Fingerprint,

    [string]$CaUrl = "https://ssl.ca.elalto.gob.bo:9000",
    [string]$CertDir = "C:\PKI"
)

$ErrorActionPreference = "Stop"
New-Item -ItemType Directory -Path $CertDir -Force | Out-Null
$RootPath = Join-Path $CertDir "GAMEA-Root-CA.crt"

& step ca root $RootPath --ca-url $CaUrl --fingerprint $Fingerprint --force
if ($LASTEXITCODE -ne 0) { throw "Error descargando Root CA desde $CaUrl" }

$Imported = Import-Certificate -FilePath $RootPath -CertStoreLocation "Cert:\LocalMachine\Root"
Write-Host "Root CA instalada correctamente. Thumbprint: $($Imported.Thumbprint)"
