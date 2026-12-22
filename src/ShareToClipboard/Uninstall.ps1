$ErrorActionPreference = 'Stop'
$package = Get-AppxPackage -Name 'GhostToys.ShareToClipboard'
if ($null -ne $package) {
    Remove-AppxPackage -Package $package.PackageFullName
    Write-Output 'Copy to Clipboard was uninstalled.'
}
else {
    Write-Output 'Copy to Clipboard is not installed for the current user.'
}