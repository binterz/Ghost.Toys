param(
    [string[]] $PackageName = @('GhostToys.ShareToClipboard')
)

$ErrorActionPreference = 'Stop'
$packages = @(
    foreach ($name in $PackageName) {
        Get-AppxPackage -Name $name
    }
) | Sort-Object PackageFullName -Unique

if ($packages.Count -gt 0) {
    foreach ($package in $packages) {
        Remove-AppxPackage -Package $package.PackageFullName
    }
    Write-Output "Uninstalled $($packages.Count) Copy to Clipboard package(s) for the current user."
}
else {
    Write-Output 'Copy to Clipboard is not installed for the requested package identity or identities.'
}