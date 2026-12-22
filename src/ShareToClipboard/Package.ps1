param(
    [Parameter(Mandatory = $true)]
    [string] $CertificateThumbprint,

    [string] $Configuration = 'Release',
    [string] $RuntimeIdentifier = 'win-x64'
)

$ErrorActionPreference = 'Stop'
$projectDirectory = $PSScriptRoot
$artifactDirectory = [System.IO.Path]::GetFullPath((Join-Path $projectDirectory '..\..\artifacts\ShareToClipboard'))
$publishDirectory = Join-Path $artifactDirectory 'publish'
$payloadDirectory = Join-Path $artifactDirectory 'payload'
$packagePath = Join-Path $artifactDirectory 'ShareToClipboard.msix'
$sdkBin = 'C:\Program Files (x86)\Windows Kits\10\bin'

$certificate = Get-ChildItem 'Cert:\CurrentUser\My' | Where-Object { $_.Thumbprint -eq $CertificateThumbprint }
if ($null -eq $certificate -or -not $certificate.HasPrivateKey) {
    throw "A signing certificate with a private key was not found in the current user's Personal store: $CertificateThumbprint"
}
if ($certificate.Subject -ne 'CN=Ghost Toys Development') {
    throw "The package manifest publisher is CN=Ghost Toys Development, but the certificate subject is $($certificate.Subject)."
}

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
    if ($null -eq $makeAppxPath -and (Test-Path $makeAppxCandidate)) {
        $makeAppxPath = $makeAppxCandidate
    }
    if ($null -eq $signToolPath -and (Test-Path $signToolCandidate)) {
        $signToolPath = $signToolCandidate
    }
}

if ($null -eq $makeAppxPath -or $null -eq $signToolPath) {
    throw 'MakeAppx.exe and SignTool.exe were not found. Install the Windows 10/11 SDK and rerun this script.'
}

dotnet publish (Join-Path $projectDirectory 'ShareToClipboard.csproj') `
    --configuration $Configuration `
    --runtime $RuntimeIdentifier `
    --self-contained true `
    --output $publishDirectory `
    -p:WindowsAppSDKSelfContained=true
if ($LASTEXITCODE -ne 0) {
    throw "dotnet publish failed with exit code $LASTEXITCODE."
}

New-Item -ItemType Directory -Force -Path $payloadDirectory | Out-Null
Copy-Item (Join-Path $publishDirectory '*') $payloadDirectory -Recurse -Force
Remove-Item (Join-Path $payloadDirectory 'Package.appxmanifest') -ErrorAction SilentlyContinue
Copy-Item (Join-Path $projectDirectory 'Package.appxmanifest') (Join-Path $payloadDirectory 'AppxManifest.xml') -Force

$assetsDirectory = Join-Path $payloadDirectory 'Assets'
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

& $makeAppxPath pack /d $payloadDirectory /p $packagePath /o
if ($LASTEXITCODE -ne 0) {
    throw "MakeAppx failed with exit code $LASTEXITCODE."
}

& $signToolPath sign /fd SHA256 /sha1 $CertificateThumbprint /s My $packagePath
if ($LASTEXITCODE -ne 0) {
    throw "SignTool failed with exit code $LASTEXITCODE."
}

Write-Output "Created signed package: $packagePath"