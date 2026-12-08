<#
.SYNOPSIS
    Solicita un certificado SSL/TLS a Smallstep CA, genera PFX temporal, lo importa en LocalMachine\My y lo vincula a IIS.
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
New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null

$CrtPath = Join-Path $WorkDir "$Fqdn.crt"
$KeyPath = Join-Path $WorkDir "$Fqdn.key"
$PfxPath = Join-Path $WorkDir "$Fqdn.pfx"

& step ca certificate $Fqdn $CrtPath $KeyPath --san $Fqdn --ca-url $CaUrl --root $RootCert
if ($LASTEXITCODE -ne 0) { throw "Error emitiendo certificado para $Fqdn" }

$TempPass = [Convert]::ToBase64String((1..24 | ForEach-Object { Get-Random -Maximum 256 }))
$SecurePass = ConvertTo-SecureString -String $TempPass -AsPlainText -Force

& step certificate p12 $PfxPath $CrtPath $KeyPath --password-file <(Write-Output $TempPass) 2>$null
if ($LASTEXITCODE -ne 0) {
    $PassFile = Join-Path $WorkDir "$Fqdn.pass.tmp"
    Set-Content -Path $PassFile -Value $TempPass -NoNewline
    & step certificate p12 $PfxPath $CrtPath $KeyPath --password-file $PassFile --force
    Remove-Item -Path $PassFile -Force
}

$Cert = Import-PfxCertificate -FilePath $PfxPath -CertStoreLocation "Cert:\LocalMachine\My" -Password $SecurePass
Remove-Item -Path $PfxPath -Force

if (Get-Module -ListAvailable -Name WebAdministration) {
    Import-Module WebAdministration
    $Binding = Get-WebBinding -Name $IisSiteName -Protocol "https" -Port 443 -HostHeader $Fqdn -ErrorAction SilentlyContinue
    if (-not $Binding) {
        New-WebBinding -Name $IisSiteName -Protocol "https" -Port 443 -HostHeader $Fqdn -SslFlags 1
    }
    $Binding = Get-WebBinding -Name $IisSiteName -Protocol "https" -Port 443 -HostHeader $Fqdn
    $Binding.AddSslCertificate($Cert.Thumbprint, "my")
}

Write-Host "Certificado instalado y vinculado a IIS ($Fqdn). Thumbprint: $($Cert.Thumbprint)"
