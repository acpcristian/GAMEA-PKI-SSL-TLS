<#
.SYNOPSIS
    Renueva un certificado emitido por Smallstep CA y actualiza el binding HTTPS en IIS.

.DESCRIPTION
    Pensado para Windows Server con PowerShell 5.1. Renueva el par .crt/.key
    existente con mTLS, genera un PFX temporal, lo importa en LocalMachine\My y
    actualiza el binding HTTPS del sitio IIS. El PFX y el archivo de contrasena
    temporal se eliminan siempre, incluso si falla un paso.

.PARAMETER Fqdn
    Nombre DNS del certificado a renovar (debe existir <fqdn>.crt y <fqdn>.key en WorkDir).

.PARAMETER IisSiteName
    Sitio de IIS cuyo binding HTTPS se actualiza. Por defecto 'Default Web Site'.

.PARAMETER CaUrl
    URL de la CA. Por defecto https://ssl.ca.elalto.gob.bo:9000.

.PARAMETER RootCert
    Ruta del certificado raiz en formato PEM.

.PARAMETER WorkDir
    Directorio donde estan el certificado y la clave privada.

.PARAMETER SkipIis
    No modifica el binding de IIS (util para hosts sin IIS o pruebas).

.NOTES
    Requiere PowerShell 5.1 o superior, el binario 'step' en PATH, el certificado
    y la clave privada ya emitidos, y ejecucion como administrador.
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[A-Za-z0-9.-]+$')]
    [string]$Fqdn,

    [string]$IisSiteName = 'Default Web Site',
    [string]$CaUrl = 'https://ssl.ca.elalto.gob.bo:9000',
    [string]$RootCert = 'C:\PKI\GAMEA-Root-CA.crt',
    [string]$WorkDir = 'C:\PKI\certs',
    [switch]$SkipIis
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-Preconditions {
    if (-not (Get-Command step -ErrorAction SilentlyContinue)) {
        throw "No se encontro el binario 'step' en PATH."
    }
    if (-not (Test-Path -LiteralPath $RootCert -PathType Leaf)) {
        throw "No existe el certificado raiz indicado: $RootCert"
    }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Ejecutar como administrador.'
    }
}

Assert-Preconditions

New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null

$CrtPath = Join-Path $WorkDir "$Fqdn.crt"
$KeyPath = Join-Path $WorkDir "$Fqdn.key"
$PfxPath = Join-Path $WorkDir "$Fqdn.pfx"
$PassFile = Join-Path $WorkDir "$Fqdn.pass.tmp"

if (-not (Test-Path -LiteralPath $CrtPath -PathType Leaf)) {
    throw "No existe el certificado a renovar: $CrtPath"
}
if (-not (Test-Path -LiteralPath $KeyPath -PathType Leaf)) {
    throw "No existe la clave privada a renovar: $KeyPath"
}

# En step ca renew las opciones deben ir antes de los argumentos posicionales.
& step ca renew --force --ca-url $CaUrl --root $RootCert $CrtPath $KeyPath
if ($LASTEXITCODE -ne 0) {
    throw "Error renovando certificado para $Fqdn (step exit $LASTEXITCODE)."
}

# Contrasena aleatoria para el PFX temporal: 24 bytes -> base64.
$passwordBytes = New-Object 'byte[]' 24
$rng = [Security.Cryptography.RandomNumberGenerator]::Create()
try {
    $rng.GetBytes($passwordBytes)
}
finally {
    $rng.Dispose()
}
$TempPass = [Convert]::ToBase64String($passwordBytes)
$SecurePass = ConvertTo-SecureString -String $TempPass -AsPlainText -Force

$Cert = $null
try {
    # PowerShell 5.1 no soporta process substitution: siempre archivo temporal.
    Set-Content -LiteralPath $PassFile -Value $TempPass -NoNewline -Encoding Ascii

    & step certificate p12 --password-file $PassFile --force $PfxPath $CrtPath $KeyPath
    if ($LASTEXITCODE -ne 0) {
        throw "Error generando PFX renovado (step exit $LASTEXITCODE)."
    }

    $Cert = Import-PfxCertificate -FilePath $PfxPath -CertStoreLocation 'Cert:\LocalMachine\My' -Password $SecurePass -ErrorAction Stop

    if ($SkipIis) {
        Write-Host 'Se omite la vinculacion con IIS (-SkipIis).'
    }
    elseif (-not (Get-Module -ListAvailable -Name WebAdministration)) {
        Write-Warning 'El modulo WebAdministration no esta disponible; no se vincula el certificado a IIS.'
    }
    else {
        Import-Module WebAdministration
        $binding = Get-WebBinding -Name $IisSiteName -Protocol https -Port 443 -HostHeader $Fqdn -ErrorAction SilentlyContinue
        if (-not $binding) {
            throw "No existe el binding HTTPS para $Fqdn en el sitio '$IisSiteName'."
        }
        $binding.AddSslCertificate($Cert.Thumbprint, 'my')
        Write-Host "Binding HTTPS actualizado en '$IisSiteName' para $Fqdn (SNI)."
    }

    Write-Host "Renovacion completada para $Fqdn. Nuevo Thumbprint: $($Cert.Thumbprint)"
}
finally {
    if (Test-Path -LiteralPath $PfxPath) { Remove-Item -LiteralPath $PfxPath -Force }
    if (Test-Path -LiteralPath $PassFile) { Remove-Item -LiteralPath $PassFile -Force }
}
