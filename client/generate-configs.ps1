[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$RenderDomain,

    [Parameter(Mandatory = $false)]
    [string]$TargetDomain = "",

    [Parameter(Mandatory = $false)]
    [string]$TargetCidr = "",

    [Parameter(Mandatory = $false)]
    [string]$RelayPath = "/sync",

    [Parameter(Mandatory = $false)]
    [string]$WsPath = "/ws"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($RenderDomain)) {
    $RenderDomain = Read-Host "Relay hostname (e.g. your-app.onrender.com)"
}

$RenderDomain = $RenderDomain.Trim()
$RenderDomain = $RenderDomain -replace '^https?://', ''
$RenderDomain = ($RenderDomain -split '/')[0].TrimEnd('/')

if ([string]::IsNullOrWhiteSpace($RenderDomain) -or $RenderDomain -notmatch '^[a-zA-Z0-9.-]+$') {
    throw "Invalid RenderDomain '$RenderDomain'. Expected a hostname such as your-app.onrender.com"
}

if ([string]::IsNullOrWhiteSpace($TargetDomain)) {
    $TargetDomain = Read-Host "Target domain to route through the relay (e.g. internal.example.com, leave empty to keep placeholder)"
}
$TargetDomain = $TargetDomain.Trim()
if (-not [string]::IsNullOrWhiteSpace($TargetDomain) -and $TargetDomain -notmatch '^[a-zA-Z0-9.-]+$') {
    throw "Invalid TargetDomain '$TargetDomain'."
}

$TargetCidr = $TargetCidr.Trim()
if (-not [string]::IsNullOrWhiteSpace($TargetCidr) -and $TargetCidr -notmatch '^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$') {
    throw "Invalid TargetCidr '$TargetCidr'. Expected IPv4 CIDR notation such as 10.0.0.0/24"
}

$RelayPath = $RelayPath.Trim()
$WsPath = $WsPath.Trim()
if ($RelayPath -notmatch '^/[a-zA-Z0-9/_-]+$' -or $WsPath -notmatch '^/[a-zA-Z0-9/_-]+$') {
    throw "RelayPath and WsPath must start with '/' and contain only [a-zA-Z0-9/_-]"
}
if ($RelayPath -eq $WsPath -or $RelayPath -eq "/health" -or $WsPath -eq "/health") {
    throw "RelayPath, WsPath, and /health must be distinct"
}

function New-RandomToken {
    param([string]$Prefix, [int]$ByteLen = 12)
    $bytes = New-Object byte[] $ByteLen
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    } finally {
        $rng.Dispose()
    }
    $hex = -join ($bytes | ForEach-Object { $_.ToString("x2") })
    return "${Prefix}${hex}"
}

$RelayUser = New-RandomToken -Prefix "rly_" -ByteLen 6
$RelayPass = New-RandomToken -Prefix "rp_" -ByteLen 12
$ClientUser = New-RandomToken -Prefix "usr_" -ByteLen 6
$ClientPass = New-RandomToken -Prefix "cp_" -ByteLen 12

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = Split-Path -Parent $ScriptDir
$EnvOutputPath = Join-Path $RepoRoot "vm-linux\.env"
$TemplatePath = Join-Path $ScriptDir "client-config.json"
$ClientOutputPath = Join-Path $ScriptDir "client-local.json"

if (-not (Test-Path $TemplatePath)) {
    throw "Missing template: $TemplatePath"
}

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# Write UTF-8 without BOM and LF so Linux bash/systemd reads .env cleanly.
$EnvLines = @(
    "RENDER_DOMAIN=$RenderDomain"
    "RELAY_USER=$RelayUser"
    "RELAY_PASS=$RelayPass"
    "RELAY_PATH=$RelayPath"
    "HEARTBEAT_MIN_MIN=5"
    "HEARTBEAT_MAX_MIN=10"
    "RECONNECT_MIN_MIN=30"
    "RECONNECT_MAX_MIN=60"
    "LOG_LEVEL=warn"
)
$EnvContent = ($EnvLines -join "`n") + "`n"
[System.IO.File]::WriteAllText($EnvOutputPath, $EnvContent, $Utf8NoBom)

$ConfigObj = Get-Content -Path $TemplatePath -Raw -Encoding UTF8 | ConvertFrom-Json
$RelayOutbound = $ConfigObj.outbounds | Where-Object { $_.tag -eq "relay-link" } | Select-Object -First 1
if ($null -eq $RelayOutbound) {
    throw "Outbound 'relay-link' not found in $TemplatePath"
}

$RelayOutbound.settings.servers[0].address = $RenderDomain
$RelayOutbound.settings.servers[0].users[0].user = $ClientUser
$RelayOutbound.settings.servers[0].users[0].pass = $ClientPass
$RelayOutbound.streamSettings.tlsSettings.serverName = $RenderDomain
$RelayOutbound.streamSettings.wsSettings.path = $WsPath
$RelayOutbound.streamSettings.wsSettings.host = $RenderDomain

if (-not [string]::IsNullOrWhiteSpace($TargetDomain)) {
    $ConfigObj.dns.servers[0].domains[0] = "domain:$TargetDomain"
    $DomainRule = $ConfigObj.routing.rules | Where-Object { $_.PSObject.Properties['domain'] } | Select-Object -First 1
    if ($null -ne $DomainRule) {
        $DomainRule.domain[0] = "domain:$TargetDomain"
    }
}

if (-not [string]::IsNullOrWhiteSpace($TargetCidr)) {
    $IpRule = $ConfigObj.routing.rules | Where-Object { $_.PSObject.Properties['ip'] -and $_.outboundTag -eq "relay-link" } | Select-Object -First 1
    if ($null -ne $IpRule -and ($IpRule.ip -notcontains $TargetCidr)) {
        $IpRule.ip += $TargetCidr
    }
}

$JsonContent = ($ConfigObj | ConvertTo-Json -Depth 16) -replace "`r`n", "`n"
if (-not $JsonContent.EndsWith("`n")) {
    $JsonContent += "`n"
}
[System.IO.File]::WriteAllText($ClientOutputPath, $JsonContent, $Utf8NoBom)

Write-Host ""
Write-Host "Generated local config files:" -ForegroundColor Green
Write-Host "  $EnvOutputPath"
Write-Host "  $ClientOutputPath"
Write-Host ""
Write-Host "Render environment variables:" -ForegroundColor Cyan
[PSCustomObject]@{
    RELAY_USER  = $RelayUser
    RELAY_PASS  = $RelayPass
    CLIENT_USER = $ClientUser
    CLIENT_PASS = $ClientPass
    RELAY_PATH  = $RelayPath
    WS_PATH     = $WsPath
} | Format-List

Write-Host "Note: vm-linux/.env and client/client-local.json are ignored by .gitignore. Do not commit them." -ForegroundColor Yellow
