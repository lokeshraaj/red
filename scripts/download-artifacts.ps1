<#
.SYNOPSIS
    Downloads and verifies cloud-built artifacts from GitHub Actions or direct URLs to Windows.
.PARAMETER Url
    Direct HTTPS download URL (for example, a GitHub Release asset URL).
.PARAMETER OutputDir
    Local directory under d:\redmi\redmi-ipcam-cloud\artifacts to store downloaded files.
.PARAMETER ExpectedSha256
    Optional expected SHA-256 checksum to verify integrity after download.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Url,

    [string]$OutputDir = "$PSScriptRoot\..\artifacts",

    [string]$ExpectedSha256 = ""
)

$ErrorActionPreference = "Stop"

New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$fileName = Split-Path -Path ([System.Uri]$Url).AbsolutePath -Leaf
if (-not $fileName) { $fileName = "artifact.bin" }
$destPath = Join-Path -Path (Resolve-Path $OutputDir) -ChildPath $fileName

Write-Host "Downloading $Url -> $destPath"
Invoke-WebRequest -Uri $Url -OutFile $destPath -UseBasicParsing

$hash = (Get-FileHash -Path $destPath -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Host "Downloaded: $destPath"
Write-Host "SHA-256   : $hash"

if ($ExpectedSha256) {
    $expected = $ExpectedSha256.Trim().ToLowerInvariant()
    if ($hash -ne $expected) {
        throw "Checksum mismatch! Expected $expected, got $hash"
    }
    Write-Host "Checksum verified OK." -ForegroundColor Green
}
