<#
.SYNOPSIS
    Stage M2: Reversible RAM-only Fastboot test of lk2nd.img on Redmi 5A (riva).
    Does NOT write or flash any partition. Rebooting restores Android/crDroid.
.PARAMETER Lk2ndPath
    Path to lk2nd.img (defaults to cloud-built Stage M2 lk2nd.img, falling back to local lk2nd-msm8952.img).
#>
[CmdletBinding()]
param(
    [string]$Lk2ndPath = ""
)

$ErrorActionPreference = "Stop"

if (-not $Lk2ndPath) {
    $cloudLk2nd = Join-Path $PSScriptRoot "..\artifacts\stage-m2\lk2nd.img"
    $localLk2nd = "D:\redmi\redmi-alpine-lab\builds\lk2nd-23.1\lk2nd-msm8952.img"
    if (Test-Path $cloudLk2nd) {
        $Lk2ndPath = $cloudLk2nd
    } elseif (Test-Path $localLk2nd) {
        $Lk2ndPath = $localLk2nd
    } else {
        throw "No lk2nd image found in $cloudLk2nd or $localLk2nd"
    }
}

if (-not (Test-Path $Lk2ndPath)) {
    throw "lk2nd image not found at $Lk2ndPath"
}

$devs = & fastboot devices
if (-not $devs) {
    throw "No fastboot device detected. Boot Redmi 5A with Power + Volume Down and connect USB."
}

$prod = (& fastboot getvar product 2>&1) -join "`n"
Write-Host $prod
if ($prod -notmatch "riva") {
    throw "Connected fastboot device is NOT riva! Aborting safely."
}

$sha = (Get-FileHash -Path $Lk2ndPath -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Host "Booting $Lk2ndPath into RAM only (SHA-256: $sha)..."
& fastboot boot $Lk2ndPath
