[CmdletBinding()]
param(
    [ValidateSet('Development', 'GitHub', 'Store')]
    [string] $Channel = 'Development',

    [string] $PublishDirectory,
    [string] $OutputDirectory,
    [string] $ProjectDirectory,
    [string] $IdentityName,
    [string] $Publisher,
    [string] $DisplayName,
    [string] $PublisherDisplayName,
    [string] $CertificateThumbprint,
    [ValidateSet('win-x64')]
    [string] $RuntimeIdentifier = 'win-x64',
    [switch] $ValidateOnly,
    [switch] $StageOnly
)

$ErrorActionPreference = 'Stop'
if ($ValidateOnly -and $StageOnly) {
    throw 'ValidateOnly and StageOnly cannot be used together.'
}

if ([string]::IsNullOrWhiteSpace($ProjectDirectory)) {
    $ProjectDirectory = $PSScriptRoot
}
$ProjectDirectory = [System.IO.Path]::GetFullPath($ProjectDirectory)
$projectPath = Join-Path $ProjectDirectory 'ShareToClipboard.csproj'
$sourceManifestPath = Join-Path $ProjectDirectory 'Package.appxmanifest'

if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = Join-Path $PSScriptRoot '..\..\artifacts\ShareToClipboard'
}
$OutputDirectory = [System.IO.Path]::GetFullPath($OutputDirectory)
if ([string]::IsNullOrWhiteSpace($PublishDirectory)) {
    $PublishDirectory = Join-Path $OutputDirectory 'publish'
}

function Get-CommittedVersion {
    param([string] $Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Project file not found: $Path"
    }

    [xml] $project = [System.IO.File]::ReadAllText($Path)
    $versionNodes = $project.SelectNodes("/*[local-name()='Project']/*[local-name()='PropertyGroup']/*[local-name()='Version']")
    if ($versionNodes.Count -ne 1 -or [string]::IsNullOrWhiteSpace($versionNodes[0].InnerText)) {
        throw 'ShareToClipboard.csproj must contain exactly one non-empty Version property.'
    }

    $versionText = $versionNodes[0].InnerText.Trim()
    if ($versionText -notmatch '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$') {
        throw "Project Version must be MAJOR.MINOR.PATCH with no leading zeroes: $versionText"
    }

    $parts = @($Matches[1], $Matches[2], $Matches[3])
    foreach ($part in $parts) {
        $component = 0
        if (-not [int]::TryParse($part, [ref] $component) -or $component -gt 65535) {
            throw "Project Version component exceeds the MSIX limit of 65535: $versionText"
        }
    }

    return "$($parts[0]).$($parts[1]).$($parts[2]).0"
}

function Assert-ReleaseValue {
    param(
        [string] $Value,
        [string] $Name
    )

    if ([string]::IsNullOrWhiteSpace($Value) -or $Value -match '(?i)(placeholder|your[_ -]?|example|todo|change me|<[^>]+>)') {
        throw "$Name is missing or still contains a placeholder. Set the reviewed value before packaging."
    }
}

function Get-ManifestDocument {
    param([string] $Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Package manifest not found: $Path"
    }

    [xml] $manifest = [System.IO.File]::ReadAllText($Path)
    $namespaceManager = [System.Xml.XmlNamespaceManager]::new($manifest.NameTable)
    $namespaceManager.AddNamespace('appx', 'http://schemas.microsoft.com/appx/manifest/foundation/windows10')
    $namespaceManager.AddNamespace('uap', 'http://schemas.microsoft.com/appx/manifest/uap/windows10')
    $identityNode = $manifest.SelectSingleNode('/appx:Package/appx:Identity', $namespaceManager)
    $displayNameNode = $manifest.SelectSingleNode('/appx:Package/appx:Properties/appx:DisplayName', $namespaceManager)
    $visualElementsNode = $manifest.SelectSingleNode('/appx:Package/appx:Applications/appx:Application/uap:VisualElements', $namespaceManager)
    if ($null -eq $identityNode -or $null -eq $displayNameNode -or $null -eq $visualElementsNode) {
        throw 'Package manifest is missing its Identity, Properties.DisplayName, or Application.VisualElements element.'
    }

    return @{
        Document = $manifest
        NamespaceManager = $namespaceManager
        Identity = $identityNode
        DisplayName = $displayNameNode
        VisualElements = $visualElementsNode
    }
}

function Get-DevelopmentCertificate {
    param(
        [string] $Thumbprint,
        [string] $ExpectedPublisher
    )

    if ([string]::IsNullOrWhiteSpace($Thumbprint)) {
        throw 'Development packaging requires -CertificateThumbprint. Release-channel packages must remain unsigned here.'
    }

    $normalizedThumbprint = $Thumbprint -replace '\s', ''
    $certificate = Get-ChildItem 'Cert:\CurrentUser\My' | Where-Object { $_.Thumbprint -eq $normalizedThumbprint } | Select-Object -First 1
    if ($null -eq $certificate -or -not $certificate.HasPrivateKey) {
        throw "A signing certificate with a private key was not found in the current user's Personal store: $Thumbprint"
    }
    if ($certificate.Subject -ne $ExpectedPublisher) {
        throw "Development certificate subject '$($certificate.Subject)' does not match package publisher '$ExpectedPublisher'."
    }

    return $certificate
}

$msixVersion = Get-CommittedVersion -Path $projectPath
$source = Get-ManifestDocument -Path $sourceManifestPath
if ($Channel -eq 'Development') {
    if ([string]::IsNullOrWhiteSpace($IdentityName)) { $IdentityName = $source.Identity.GetAttribute('Name') }
    if ([string]::IsNullOrWhiteSpace($Publisher)) { $Publisher = $source.Identity.GetAttribute('Publisher') }
    if ([string]::IsNullOrWhiteSpace($DisplayName)) { $DisplayName = $source.DisplayName.InnerText }
}
else {
    Assert-ReleaseValue -Value $IdentityName -Name 'IdentityName'
    Assert-ReleaseValue -Value $Publisher -Name 'Publisher'
    Assert-ReleaseValue -Value $DisplayName -Name 'DisplayName'
    if ($Publisher -eq 'CN=Ghost Toys Development') {
        throw 'Release-channel packages cannot use the development publisher.'
    }
    if (-not [string]::IsNullOrWhiteSpace($CertificateThumbprint)) {
        throw 'GitHub and Store packages must remain unsigned; do not pass CertificateThumbprint.'
    }
}

Assert-ReleaseValue -Value $IdentityName -Name 'IdentityName'
Assert-ReleaseValue -Value $Publisher -Name 'Publisher'
Assert-ReleaseValue -Value $DisplayName -Name 'DisplayName'
if ($IdentityName.Length -lt 3 -or $IdentityName.Length -gt 50 -or $IdentityName -notmatch '^[A-Za-z0-9.-]+$') {
    throw "IdentityName must be 3-50 characters and contain only letters, digits, periods, and hyphens: $IdentityName"
}
if ($PublisherDisplayName -and $PublisherDisplayName -match '(?i)(placeholder|your[_ -]?|example|todo|change me|<[^>]+>)') {
    throw 'PublisherDisplayName still contains a placeholder.'
}

if ($Channel -eq 'Development' -and -not [string]::IsNullOrWhiteSpace($CertificateThumbprint)) {
    $null = Get-DevelopmentCertificate -Thumbprint $CertificateThumbprint -ExpectedPublisher $Publisher
}
elseif ($Channel -eq 'Development' -and -not ($ValidateOnly -or $StageOnly)) {
    throw 'Development packaging requires -CertificateThumbprint. Release-channel packages must remain unsigned here.'
}

$sourcePublisherDisplayName = $source.Document.SelectSingleNode('/appx:Package/appx:Properties/appx:PublisherDisplayName', $source.NamespaceManager)
if ([string]::IsNullOrWhiteSpace($PublisherDisplayName) -and $null -ne $sourcePublisherDisplayName) {
    $PublisherDisplayName = $sourcePublisherDisplayName.InnerText
}

$manifest = $source.Document
$namespaceManager = $source.NamespaceManager
$manifest.SelectSingleNode('/appx:Package/appx:Identity', $namespaceManager).SetAttribute('Name', $IdentityName)
$manifest.SelectSingleNode('/appx:Package/appx:Identity', $namespaceManager).SetAttribute('Publisher', $Publisher)
$manifest.SelectSingleNode('/appx:Package/appx:Identity', $namespaceManager).SetAttribute('Version', $msixVersion)
$manifest.SelectSingleNode('/appx:Package/appx:Properties/appx:DisplayName', $namespaceManager).InnerText = $DisplayName
$manifest.SelectSingleNode('/appx:Package/appx:Applications/appx:Application/uap:VisualElements', $namespaceManager).SetAttribute('DisplayName', $DisplayName)
if (-not [string]::IsNullOrWhiteSpace($PublisherDisplayName)) {
    $manifest.SelectSingleNode('/appx:Package/appx:Properties/appx:PublisherDisplayName', $namespaceManager).InnerText = $PublisherDisplayName
}

if ($ValidateOnly) {
    Write-Output "Validated $Channel package identity '$IdentityName', publisher '$Publisher', version $msixVersion."
    return
}

$PublishDirectory = [System.IO.Path]::GetFullPath($PublishDirectory)
if (-not (Test-Path -LiteralPath $PublishDirectory -PathType Container)) {
    throw "Published application directory not found: $PublishDirectory. Publish the win-x64 app once before packaging channels."
}
if ($RuntimeIdentifier -ne 'win-x64') {
    throw "Only win-x64 packages are supported; received '$RuntimeIdentifier'."
}

$stagingDirectory = Join-Path (Join-Path $OutputDirectory 'staging') $Channel
if (Test-Path -LiteralPath $stagingDirectory) {
    Remove-Item -LiteralPath $stagingDirectory -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $stagingDirectory | Out-Null
Get-ChildItem -LiteralPath $PublishDirectory -Force | ForEach-Object {
    if ($_.Name -notin @('AppxManifest.xml', 'Package.appxmanifest')) {
        Copy-Item -LiteralPath $_.FullName -Destination $stagingDirectory -Recurse -Force
    }
}

$stagedManifestPath = Join-Path $stagingDirectory 'AppxManifest.xml'
$manifest.Save($stagedManifestPath)
$assetsDirectory = Join-Path $stagingDirectory 'Assets'
New-Item -ItemType Directory -Force -Path $assetsDirectory | Out-Null
Add-Type -AssemblyName System.Drawing
foreach ($asset in @(
    @{ Name = 'StoreLogo.png'; Size = 50 },
    @{ Name = 'Square44x44Logo.png'; Size = 44 },
    @{ Name = 'Square150x150Logo.png'; Size = 150 }
)) {
    $bitmap = [System.Drawing.Bitmap]::new($asset.Size, $asset.Size)
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $pen = [System.Drawing.Pen]::new([System.Drawing.Color]::White, [Math]::Max(2, [int]($asset.Size * 0.07)))
    try {
        $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $graphics.Clear([System.Drawing.Color]::FromArgb(31, 93, 170))
        $graphics.DrawRectangle($pen, [int]($asset.Size * 0.25), [int]($asset.Size * 0.2), [int]($asset.Size * 0.5), [int]($asset.Size * 0.62))
        $graphics.DrawLine($pen, [int]($asset.Size * 0.38), [int]($asset.Size * 0.43), [int]($asset.Size * 0.62), [int]($asset.Size * 0.43))
        $graphics.DrawLine($pen, [int]($asset.Size * 0.38), [int]($asset.Size * 0.59), [int]($asset.Size * 0.62), [int]($asset.Size * 0.59))
        $bitmap.Save((Join-Path $assetsDirectory $asset.Name), [System.Drawing.Imaging.ImageFormat]::Png)
    }
    finally {
        $pen.Dispose()
        $graphics.Dispose()
        $bitmap.Dispose()
    }
}

if ($StageOnly) {
    Write-Output "Staged $Channel manifest and payload: $stagingDirectory"
    return
}

$sdkBin = 'C:\Program Files (x86)\Windows Kits\10\bin'
$sdkDirectories = @()
if (Test-Path $sdkBin) {
    $sdkDirectories += Get-ChildItem $sdkBin -Directory |
        Where-Object Name -Match '^\d' |
        Sort-Object Name -Descending |
        ForEach-Object FullName
    $sdkDirectories += $sdkBin
}

$makeAppxPath = $null
$signToolPath = $null
foreach ($directory in $sdkDirectories) {
    $makeAppxCandidate = Join-Path $directory 'x64\MakeAppx.exe'
    $signToolCandidate = Join-Path $directory 'x64\SignTool.exe'
    if ($null -eq $makeAppxPath -and (Test-Path $makeAppxCandidate)) { $makeAppxPath = $makeAppxCandidate }
    if ($null -eq $signToolPath -and (Test-Path $signToolCandidate)) { $signToolPath = $signToolCandidate }
}
if ($null -eq $makeAppxPath -or ($Channel -eq 'Development' -and $null -eq $signToolPath)) {
    throw 'MakeAppx.exe (and SignTool.exe for Development) were not found. Install the Windows 10/11 SDK and rerun this script.'
}

$packageName = if ($Channel -eq 'Development') { 'ShareToClipboard.msix' } else { "ShareToClipboard-$Channel.msix" }
$packagePath = Join-Path $OutputDirectory $packageName
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
if (Test-Path -LiteralPath $packagePath) {
    Remove-Item -LiteralPath $packagePath -Force
}
& $makeAppxPath pack /d $stagingDirectory /p $packagePath
if ($LASTEXITCODE -ne 0) {
    throw "MakeAppx failed with exit code $LASTEXITCODE."
}

if ($Channel -eq 'Development') {
    & $signToolPath sign /fd SHA256 /sha1 ($CertificateThumbprint -replace '\s', '') /s My $packagePath
    if ($LASTEXITCODE -ne 0) {
        throw "SignTool failed with exit code $LASTEXITCODE."
    }
    Write-Output "Created development-signed package: $packagePath"
}
else {
    Write-Output "Created unsigned $Channel package for its production signing/submission path: $packagePath"
}