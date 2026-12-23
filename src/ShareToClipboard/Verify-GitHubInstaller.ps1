[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string] $InstallerPath,

    [Parameter(Mandatory = $true)]
    [string] $ExpectedPublisher,

    [Parameter(Mandatory = $true)]
    [string] $VerifiedPackagePath,

    [Parameter(Mandatory = $true)]
    [string] $ExtractedPackagePath
)

$ErrorActionPreference = 'Stop'
foreach ($path in @($InstallerPath, $VerifiedPackagePath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required installer verification file not found: $path"
    }
}
$InstallerPath = (Resolve-Path -LiteralPath $InstallerPath).Path
$VerifiedPackagePath = (Resolve-Path -LiteralPath $VerifiedPackagePath).Path

$signature = Get-AuthenticodeSignature -FilePath $InstallerPath
if ($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate) {
    throw "Installer signature is not valid and trusted: $($signature.Status) $($signature.StatusMessage)"
}
if ($signature.SignerCertificate.Subject -cne $ExpectedPublisher) {
    throw "Unexpected installer signer subject '$($signature.SignerCertificate.Subject)'."
}
if ($null -eq $signature.TimeStamperCertificate) {
    throw 'Signed installer has no trusted timestamp certificate.'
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
    throw 'SignTool.exe was not found to verify the signed installer trust chain and timestamp.'
}

& $signToolPath verify /pa /v $InstallerPath
if ($LASTEXITCODE -ne 0) {
    throw "SignTool installer verification failed with exit code $LASTEXITCODE."
}

if (Test-Path -LiteralPath $ExtractedPackagePath) {
    throw "Refusing to overwrite installer extraction path: $ExtractedPackagePath"
}
$extractionDirectory = Split-Path -Parent ([System.IO.Path]::GetFullPath($ExtractedPackagePath))
if (-not [string]::IsNullOrWhiteSpace($extractionDirectory)) {
    New-Item -ItemType Directory -Force -Path $extractionDirectory | Out-Null
}
& $InstallerPath --extract-only $ExtractedPackagePath
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $ExtractedPackagePath -PathType Leaf)) {
    throw "Installer did not extract its embedded MSIX successfully (exit code $LASTEXITCODE)."
}

$verifiedHash = (Get-FileHash -LiteralPath $VerifiedPackagePath -Algorithm SHA256).Hash
$embeddedHash = (Get-FileHash -LiteralPath $ExtractedPackagePath -Algorithm SHA256).Hash
if ($verifiedHash -cne $embeddedHash) {
    throw 'The installer embedded MSIX does not match the previously verified SignPath-signed package.'
}

Write-Output "Verified trusted installer signature and byte-identical embedded MSIX ($embeddedHash)."