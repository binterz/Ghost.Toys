# Ghost Toys: Copy to Clipboard

`ShareToClipboard` is a small packaged Windows desktop app that appears as **Copy to Clipboard** in the Windows Share sheet and copies the shared data to the system clipboard.

## What it supports

- Text, HTML, and RTF.
- Web links and URIs, retained as typed clipboard formats as well as any accompanying text.
- Bitmap stream references.
- Shared files of any file type as clipboard file references (`StorageItems`). Files are not downloaded or copied into a new location.

The app only appears when the source invokes the Windows Share sheet. A browser's own right-click/context menu is browser-specific and cannot be extended by this app. A browser's **Share** action can show this target if it opens the Windows Share sheet. A shared URL is copied as a URL; the page or media is not downloaded. Arbitrary custom clipboard formats are not generically cloneable.

## Build and test

Requirements: Windows 10 version 2004 (build 19041) or later, .NET 8 SDK, Windows App SDK NuGet access, and the Windows 10/11 SDK packaging tools (`MakeAppx.exe` and `SignTool.exe`).

```powershell
dotnet test .\tests\ShareToClipboard.Tests\ShareToClipboard.Tests.csproj
dotnet build .\Ghost.Toys.sln
```

## Install the package in this checkout

The existing MSIX is signed with thumbprint `F80E76C6949D939076C38E0EDE9D7E35DF32F0C1`. The checked-in `GhostToys.Development.cer` has a different thumbprint, so do not use it to trust this package.

First, open PowerShell **as Administrator** in the repository root. This checks the package signature and imports only that verified signer into the machine's `TrustedPeople` store. Only do this for a package you trust.

```powershell
$packagePath = '.\artifacts\ShareToClipboard\ShareToClipboard.msix'
$expectedThumbprint = 'F80E76C6949D939076C38E0EDE9D7E35DF32F0C1'
$signature = Get-AuthenticodeSignature -FilePath $packagePath
if ($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate -or $signature.SignerCertificate.Thumbprint -ne $expectedThumbprint) {
    throw 'Package signature is invalid or the signer is unexpected. Do not install this package.'
}
$certificatePath = '.\artifacts\ShareToClipboard\ShareToClipboard.Signing.cer'
Export-Certificate -Cert $signature.SignerCertificate -FilePath $certificatePath -Force | Out-Null
Import-Certificate -FilePath $certificatePath -CertStoreLocation 'Cert:\LocalMachine\TrustedPeople'
```

Then close the elevated window, open a normal PowerShell window in the repository root, and install the package for your user:

```powershell
.\src\ShareToClipboard\Install.ps1
```

Do not import the certificate into the machine `Root` store. Remove the app for your current user with:

```powershell
.\src\ShareToClipboard\Uninstall.ps1
```

## Build a new package

Requirements: .NET 8 SDK, Windows App SDK NuGet access, and the Windows 10/11 SDK packaging tools (`MakeAppx.exe` and `SignTool.exe`). The certificate must be in your current user's Personal store and have the manifest publisher subject `CN=Ghost Toys Development`.

```powershell
$cert = New-SelfSignedCertificate -Type Custom -Subject 'CN=Ghost Toys Development' -KeyUsage DigitalSignature -CertStoreLocation 'Cert:\CurrentUser\My' -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3')
dotnet test .\tests\ShareToClipboard.Tests\ShareToClipboard.Tests.csproj
dotnet build .\Ghost.Toys.sln --configuration Release
.\src\ShareToClipboard\Package.ps1 -CertificateThumbprint $cert.Thumbprint
```

After rebuilding, the package signer may have changed. Verify its thumbprint with `Get-AuthenticodeSignature '.\artifacts\ShareToClipboard\ShareToClipboard.msix'` and repeat the elevated trust steps above using that signer's thumbprint in `$expectedThumbprint`. Do not trust a certificate just because it has the expected subject name.

After installation, choose **Copy to Clipboard** from the Windows Share sheet and paste into a destination app. The Share Target integration is package-identity based; launching the executable directly does not register it. Full interactive Share-sheet verification requires a source app/browser that invokes the Windows Share sheet.