<#
.SYNOPSIS
    Instala el certificado raiz institucional de GAMEA en Cert:\LocalMachine\Root.
.EXAMPLE
    .\instalar-ca.ps1 -Fingerprint "<SHA256>"
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Fingerprint,

    [string]$CaUrl = "https://ssl.ca.elalto.gob.bo:9000",
    [string]$CertDir = "C:\PKI"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not (Get-Command step -ErrorAction SilentlyContinue)) {
    throw "No se encontro el binario 'step' en PATH."
}
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Ejecutar como administrador.'
}

New-Item -ItemType Directory -Path $CertDir -Force | Out-Null
$RootPath = Join-Path $CertDir "GAMEA-Root-CA.crt"

& step ca root --ca-url $CaUrl --fingerprint $Fingerprint --force $RootPath
if ($LASTEXITCODE -ne 0) { throw "Error descargando Root CA desde $CaUrl" }

$Imported = Import-Certificate -FilePath $RootPath -CertStoreLocation "Cert:\LocalMachine\Root"
Write-Host "Root CA instalada correctamente. Thumbprint: $($Imported.Thumbprint)"
