<#
.SYNOPSIS
    Solicita un certificado SSL/TLS a Smallstep CA, genera un PFX temporal, lo
    importa en LocalMachine\My y lo vincula a IIS.

.DESCRIPTION
    Pensado para Windows Server con PowerShell 5.1 (sin process substitution ni
    características de PowerShell 7). El PFX y el archivo de contraseña temporal
    se eliminan siempre, incluso si falla un paso.

.PARAMETER Fqdn
    Nombre DNS a certificar (debe estar permitido por la politica de la CA).

.PARAMETER IisSiteName
    Sitio de IIS al que se vincula el certificado. Por defecto 'Default Web Site'.

.PARAMETER CaUrl
    URL de la CA. Por defecto https://ssl.ca.elalto.gob.bo:9000.

.PARAMETER RootCert
    Ruta del certificado raiz en formato PEM.

.PARAMETER WorkDir
    Directorio de trabajo para los archivos temporales.

.PARAMETER KeepPrivateKey
    Conserva la clave privada en disco (util para renovaciones). Por defecto se
    elimina al terminar.

.PARAMETER SkipIis
    No crea ni modifica el binding de IIS.

.EXAMPLE
    .\solicitar-certificado.ps1 -Fqdn "siregar.elalto.gob.bo" -IisSiteName "Default Web Site"

.NOTES
    Requiere PowerShell 5.1 o superior, el binario 'step' en PATH y ejecucion
    como administrador (importa en LocalMachine\My y modifica IIS).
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
    [switch]$KeepPrivateKey,
    [switch]$SkipIis
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-Preconditions {
    if (-not (Get-Command step -ErrorAction SilentlyContinue)) {
        throw "No se encontro el binario 'step' en PATH."
    }
    if (-not (Test-Path -LiteralPath $RootCert)) {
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

& step ca certificate --san $Fqdn --ca-url $CaUrl --root $RootCert $Fqdn $CrtPath $KeyPath
if ($LASTEXITCODE -ne 0) {
    throw "Error emitiendo el certificado para $Fqdn (step exit $LASTEXITCODE)."
}

# Contraseña aleatoria para el PFX temporal: 24 bytes -> base64.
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
        throw "Error generando el PFX (step exit $LASTEXITCODE)."
    }

    $Cert = Import-PfxCertificate -FilePath $PfxPath -CertStoreLocation 'Cert:\LocalMachine\My' -Password $SecurePass -ErrorAction Stop
    Write-Host "Certificado importado: $($Cert.Subject) [$($Cert.Thumbprint)]"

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
            New-WebBinding -Name $IisSiteName -Protocol https -Port 443 -HostHeader $Fqdn -SslFlags 1
            $binding = Get-WebBinding -Name $IisSiteName -Protocol https -Port 443 -HostHeader $Fqdn
        }
        if (-not $binding) {
            throw "No se pudo crear ni obtener el binding https para $Fqdn."
        }
        $binding.AddSslCertificate($Cert.Thumbprint, 'my')
        Write-Host "Binding HTTPS actualizado en '$IisSiteName' para $Fqdn (SNI)."
    }
}
finally {
    if (Test-Path -LiteralPath $PfxPath) { Remove-Item -LiteralPath $PfxPath -Force }
    if (Test-Path -LiteralPath $PassFile) { Remove-Item -LiteralPath $PassFile -Force }
}

if ($KeepPrivateKey) {
    Write-Host "Clave privada conservada en $KeyPath."
}
else {
    if (Test-Path -LiteralPath $KeyPath) { Remove-Item -LiteralPath $KeyPath -Force }
    if (Test-Path -LiteralPath $CrtPath) { Remove-Item -LiteralPath $CrtPath -Force }
    Write-Host 'Clave privada eliminada del disco; el certificado queda en LocalMachine\My.'
}

Write-Host "Listo: $Fqdn (thumbprint $($Cert.Thumbprint))."
