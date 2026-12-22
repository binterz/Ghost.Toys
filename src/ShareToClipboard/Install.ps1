param(
    [string] $PackagePath = (Join-Path $PSScriptRoot '..\..\artifacts\ShareToClipboard\ShareToClipboard.msix')
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path $PackagePath)) {
    throw "Package not found: $PackagePath. Build it with Package.ps1 first."
}

Add-AppxPackage -Path (Resolve-Path $PackagePath).Path
Write-Output 'Copy to Clipboard was installed and registered as a Windows Share Target.'