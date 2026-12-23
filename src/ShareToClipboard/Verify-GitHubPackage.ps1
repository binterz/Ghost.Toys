[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string] $PackagePath,

    [Parameter(Mandatory = $true)]
    [string] $ExpectedIdentityName,

    [Parameter(Mandatory = $true)]
    [string] $ExpectedPublisher,

    [Parameter(Mandatory = $true)]
    [string] $ExpectedVersion
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $PackagePath -PathType Leaf)) {
    throw "Signed package not found: $PackagePath"
}
$PackagePath = (Resolve-Path -LiteralPath $PackagePath).Path

Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [System.IO.Compression.ZipFile]::OpenRead($PackagePath)
try {
    $manifestEntry = $archive.GetEntry('AppxManifest.xml')
    if ($null -eq $manifestEntry) {
        throw 'Signed GitHub MSIX does not contain AppxManifest.xml.'
    }
    $reader = [System.IO.StreamReader]::new($manifestEntry.Open())
    try {
        [xml] $manifest = $reader.ReadToEnd()
    }
    finally {
        $reader.Dispose()
    }
}
finally {
    $archive.Dispose()
}

$identity = $manifest.SelectSingleNode("/*[local-name()='Package']/*[local-name()='Identity']")
if ($null -eq $identity -or $identity.GetAttribute('Name') -cne $ExpectedIdentityName) {
    throw 'Signed GitHub MSIX package identity does not match the reviewed release setting.'
}
if ($identity.GetAttribute('Publisher') -cne $ExpectedPublisher) {
    throw 'Signed GitHub MSIX manifest publisher does not match the expected SignPath certificate subject.'
}
if ($identity.GetAttribute('Version') -cne $ExpectedVersion) {
    throw 'Signed GitHub MSIX package version does not match the reviewed release version.'
}

$signature = Get-AuthenticodeSignature -FilePath $PackagePath
if ($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate) {
    throw "GitHub MSIX signature is not valid and trusted: $($signature.Status) $($signature.StatusMessage)"
}
if ($signature.SignerCertificate.Subject -cne $ExpectedPublisher) {
    throw "Unexpected signer subject '$($signature.SignerCertificate.Subject)'."
}
if ($null -eq $signature.TimeStamperCertificate) {
    throw 'Signed GitHub MSIX has no trusted timestamp certificate.'
}

$sdkBin = 'C:\Program Files (x86)\Windows Kits\10\bin'
$signToolPath = $null
if (Test-Path -LiteralPath $sdkBin) {
    foreach ($sdkDirectory in (Get-ChildItem -LiteralPath $sdkBin -Directory | Where-Object Name -Match '^\d' | Sort-Object Name -Descending)) {
        $candidate = Join-Path $sdkDirectory.FullName 'x64\SignTool.exe'
        if (Test-Path -LiteralPath $candidate) {
            $signToolPath = $candidate
            break
        }
    }
}
if ($null -eq $signToolPath) {
    throw 'SignTool.exe was not found to verify the signed MSIX trust chain and timestamp.'
}

& $signToolPath verify /pa /v $PackagePath
if ($LASTEXITCODE -ne 0) {
    throw "SignTool verification failed with exit code $LASTEXITCODE."
}

Write-Output "Verified trusted SignPath signature and manifest for $($identity.GetAttribute('Name')) version $($identity.GetAttribute('Version'))."