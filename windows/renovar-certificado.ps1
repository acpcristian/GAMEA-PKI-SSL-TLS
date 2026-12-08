<#
.SYNOPSIS
    Renueva un certificado emitido por Smallstep CA y actualiza el binding HTTPS en IIS.
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$Fqdn,

    [string]$IisSiteName = "Default Web Site",
    [string]$CaUrl = "https://ssl.ca.elalto.gob.bo:9000",
    [string]$RootCert = "C:\PKI\GAMEA-Root-CA.crt",
    [string]$WorkDir = "C:\PKI\certs"
)

$ErrorActionPreference = "Stop"
$CrtPath = Join-Path $WorkDir "$Fqdn.crt"
$KeyPath = Join-Path $WorkDir "$Fqdn.key"
$PfxPath = Join-Path $WorkDir "$Fqdn.pfx"
$PassFile = Join-Path $WorkDir "$Fqdn.pass.tmp"

& step ca renew --force $CrtPath $KeyPath --ca-url $CaUrl --root $RootCert
if ($LASTEXITCODE -ne 0) { throw "Error renovando certificado para $Fqdn" }

$TempPass = [Convert]::ToBase64String((1..24 | ForEach-Object { Get-Random -Maximum 256 }))
$SecurePass = ConvertTo-SecureString -String $TempPass -AsPlainText -Force
Set-Content -Path $PassFile -Value $TempPass -NoNewline

try {
    & step certificate p12 $PfxPath $CrtPath $KeyPath --password-file $PassFile --force
    if ($LASTEXITCODE -ne 0) { throw "Error generando PFX renovado" }

    $Cert = Import-PfxCertificate -FilePath $PfxPath -CertStoreLocation "Cert:\LocalMachine\My" -Password $SecurePass
    if (Get-Module -ListAvailable -Name WebAdministration) {
        Import-Module WebAdministration
        $Binding = Get-WebBinding -Name $IisSiteName -Protocol "https" -Port 443 -HostHeader $Fqdn
        if ($Binding) {
            $Binding.AddSslCertificate($Cert.Thumbprint, "my")
        }
    }
    Write-Host "Renovacion completada para $Fqdn. Nuevo Thumbprint: $($Cert.Thumbprint)"
}
finally {
    Remove-Item -Path $PassFile, $PfxPath -Force -ErrorAction SilentlyContinue
}
