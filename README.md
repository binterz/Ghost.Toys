# Ghost Toys: Copy to Clipboard

`ShareToClipboard` is a small packaged Windows desktop app that appears as **Copy to Clipboard** in the Windows Share sheet and copies the shared data to the system clipboard.

See the [privacy policy](PRIVACY.md).

## What it supports

- Text, HTML, and RTF.
- Web links and URIs, retained as typed clipboard formats as well as any accompanying text.
- Bitmap stream references.
- Shared files of any file type as clipboard file references (`StorageItems`). Files are not downloaded or copied into a new location.

The app only appears when the source invokes the Windows Share sheet. A browser's own right-click/context menu is browser-specific and cannot be extended by this app. A browser's **Share** action can show this target if it opens the Windows Share sheet. A shared URL is copied as a URL; the page or media is not downloaded. Arbitrary custom clipboard formats are not generically cloneable.

## Build and test

Requirements: Windows 10 version 2004 (build 19041) or later, .NET 8 SDK, Windows App SDK NuGet access, and the Windows 10/11 SDK packaging tools (`MakeAppx.exe` and `SignTool.exe`).

```powershell
dotnet restore .\Ghost.Toys.sln
dotnet build .\src\ShareToClipboard\ShareToClipboard.csproj --configuration Release --runtime win-x64 --self-contained true --no-restore -p:WindowsAppSDKSelfContained=true
dotnet build .\tests\ShareToClipboard.Tests\ShareToClipboard.Tests.csproj --configuration Release --no-restore -p:BuildProjectReferences=false
dotnet test .\tests\ShareToClipboard.Tests\ShareToClipboard.Tests.csproj --configuration Release --no-build --no-restore
.\tests\packaging\Package.Tests.ps1
```

## GitHub release signing

The protected release workflow first submits the unsigned GitHub MSIX to SignPath. After verifying the signed MSIX, it embeds that exact package in a self-contained executable and submits the executable in a separate SignPath request; both approvals and signatures must succeed before GitHub publication. Before enabling production signing, the owner must choose an OSI-approved license and satisfy [SignPath Foundation's conditions](https://signpath.org/terms.html), including an eligible already-released app, MFA, a signing policy, and release approvers. This repository currently has no license file; do not select one on the owner's behalf. The owner must also install the SignPath GitHub App with access to this repository, configure GitHub.com as a trusted build system linked to the project, enable origin verification and require human approval in the signing policy, and restrict that policy to reviewed builds from `master`. Protect `master` with required reviews and CI status checks, and include workflow files and packaging scripts in the source-review policy. The build and signing jobs use GitHub-hosted Windows runners; self-hosted runners are not eligible for this integration. GitHub and Store identity checks are independent, so an unavailable channel is skipped without preventing the other channel from building.

Configure the non-secret settings below as **repository variables** under **Settings → Secrets and variables → Actions → Variables**. Set `DOTNET_VERSION` to `8.0.x`; repository variables are editable outside code review, so restrict who can change them to release administrators and audit changes. The workflow skips a channel whose package identity is missing or invalid, then fails closed if a selected channel lacks its required signing or submission settings; it also fails if neither channel identity is valid.

| Repository variable | Value |
| --- | --- |
| `DOTNET_VERSION` | `8.0.x` or an exact .NET 8.0 SDK version. |
| `GITHUB_PACKAGE_IDENTITY_NAME` | Approved GitHub MSIX identity name. |
| `GITHUB_PACKAGE_PUBLISHER` | Exact publisher subject of the SignPath signing certificate. |
| `GITHUB_PACKAGE_DISPLAY_NAME` | GitHub package display name. |
| `SIGNPATH_ORGANIZATION_ID` | SignPath organization identifier. |
| `SIGNPATH_PROJECT_SLUG` | SignPath project slug. |
| `SIGNPATH_SIGNING_POLICY_SLUG` | Required human-approved SignPath signing policy. |
| `SIGNPATH_ARTIFACT_CONFIGURATION_SLUG` | SignPath configuration for signing the GitHub MSIX. |
| `SIGNPATH_INSTALLER_ARTIFACT_CONFIGURATION_SLUG` | Separate SignPath configuration for signing the Windows installer executable. |
| `STORE_PACKAGE_IDENTITY_NAME` | Partner Center Store package identity. |
| `STORE_PACKAGE_PUBLISHER` | Exact publisher from the Partner Center identity. |
| `STORE_PACKAGE_DISPLAY_NAME` | Store package display name. |
| `STORE_PRODUCT_ID` | Existing Partner Center product ID. |
| `STORE_PRODUCT_IS_FREE` | Set to `true` only after confirming the product is free; all other values keep Store submission disabled. |

Keep `SIGNPATH_API_TOKEN` as a secret in the protected `github-signing` environment. Keep `AZURE_AD_TENANT_ID`, `AZURE_AD_APPLICATION_CLIENT_ID`, `AZURE_AD_APPLICATION_SECRET`, and `SELLER_ID` as secrets in the protected `store-submission` environment; do not put credentials in variables or workflow source. Configure required reviewers and allowed branches for the `release-build`, `github-signing`, and `github-release` environments. The release version remains committed in `src/ShareToClipboard/ShareToClipboard.csproj`; it is never supplied by a workflow input.

The release workflow starts automatically when the `CI` workflow completes successfully for a `push` to `master` in this repository. Keep `master` as the repository's default branch because GitHub only runs `workflow_run` listeners from the default branch. Failed or cancelled runs, pull requests, fork runs, and runs from other branches are rejected before release work starts. Every release checkout and the GitHub release tag use the exact SHA tested by that CI run, even if `master` advances before release begins. If CI fails, fix the issue in a reviewed change; the next successful `master` push will start the release workflow.

Each signing request waits up to 30 minutes for SignPath approval and completion. A rejection, timeout, missing credential, invalid signature, missing timestamp, unexpected signer/publisher, or manifest mismatch fails the workflow and prevents GitHub publication; there is no unsigned or development-signed fallback. On timeout, check the request status in SignPath before retrying because the request may still be pending. After rejection or missing credentials, resolve the issue and rerun the successful `CI` workflow for that same `master` commit to retry the automatic release; if the version was already released, increment `<Version>` in a reviewed change instead. Never publish the unsigned artifact or a local development package as a substitute. GitHub publication starts as a draft only after both signatures and the embedded-package hash are verified; if asset upload fails, inspect the draft and tag and either complete or remove both before retrying, because the version gate intentionally rejects an existing tag.

## Microsoft Store onboarding and updates

The [Microsoft Store GitHub Actions integration](https://learn.microsoft.com/en-us/windows/apps/publish/msstore-dev-cli/github-actions) uses Microsoft's `microsoft-store-apppublisher` action and the `msstore` CLI. Microsoft currently documents GitHub Action package updates for **free products only**. The Store job fails closed until the owner confirms the existing Store product is free and sets the `STORE_PRODUCT_IS_FREE` repository variable to `true`. If the product is paid, this automation path is not enabled; use Partner Center manually or revisit the integration when Microsoft supports paid-product updates.

Before enabling automatic updates, the owner must:

1. Register with Partner Center, reserve the app identity, create the Store product, and complete the first submission and publication manually. The app must already be live; the CLI cannot create the product or perform its first publication.
2. Associate Partner Center with a Microsoft Entra tenant, register an authorized Entra application, and add it to Partner Center with permission to manage submissions.
3. Configure the protected GitHub environment `store-submission` with secrets `AZURE_AD_TENANT_ID`, `AZURE_AD_APPLICATION_CLIENT_ID`, `AZURE_AD_APPLICATION_SECRET`, and `SELLER_ID`; configure required reviewers and restrict the environment to `master`.
4. Configure `STORE_PRODUCT_ID`, `STORE_PRODUCT_IS_FREE`, `STORE_PACKAGE_IDENTITY_NAME`, `STORE_PACKAGE_PUBLISHER`, and `STORE_PACKAGE_DISPLAY_NAME` as repository variables using the instructions above.

After the first Store publication, each successful CI run for a `master` push starts the Store update path when its protected settings are available. The Store job downloads only the Store-specific unsigned MSIX, configures the CLI from the protected secrets, submits it to the existing product, and reports the current Partner Center submission status. A successful submission is **not** certification or publication: certification and availability are determined later by Partner Center. Review Partner Center's status and certification report for later results; failed or rejected statuses observed by the workflow fail that Store job. If Partner Center rejects a submission, fix the reported issue, increment `<Version>`, and submit a new reviewed release; do not retry an identical failed package. The Store channel is independent of SignPath, so a Store prerequisite or certification failure does not bypass signing or publish an unsigned GitHub package.

## Release and identity migration

Change the committed `<Version>` in `src/ShareToClipboard/ShareToClipboard.csproj` in a reviewed pull request. Use `MAJOR.MINOR.PATCH`; the workflow maps it to `vMAJOR.MINOR.PATCH` and MSIX `MAJOR.MINOR.PATCH.0`, and rejects existing or non-increasing release tags. When the merged change's `master` push passes CI, the release starts automatically, tests and publishes the app once, builds channel packages from that publish, and runs each eligible channel independently. A later successful CI run with an already-released version is rejected; increment `<Version>` in a reviewed change for the next release. GitHub publication requires two approved SignPath requests, a trusted signature on both the MSIX and executable, and byte-identical embedded-package verification; Store submission requires its own protected environment and credentials.

Development, GitHub, and Store packages can have different package names and publisher identities. Windows treats those as separate packages, so changing channels is not an in-place update: uninstall the old channel before installing the new one. Installing multiple channel identities at once can create duplicate **Copy to Clipboard** targets in the Share sheet. The GitHub Release provides one executable installer (`ShareToClipboardInstaller.exe`) and its SHA-256 checksum; the installer registers its embedded signed MSIX for the current user through Windows package deployment. The Store artifact in the workflow is an unsigned Partner Center input, not an installer to distribute directly. Microsoft signs the accepted Store package after certification.

For a GitHub Release, download `ShareToClipboardInstaller.exe` and its matching `.sha256` file. Run the executable as your normal user; administrator privileges or importing a development certificate are not required:

```powershell
.\ShareToClipboardInstaller.exe
```

The installer extracts the embedded MSIX to a unique temporary directory and invokes Windows `Add-AppxPackage` for the current user. Windows enforces the MSIX signature and publisher trust; if installation reports an untrusted or invalid package, stop and verify that the executable came from the official GitHub Release rather than bypassing signature checks. The installer removes its temporary package files after installation.

Install Store builds from the Microsoft Store after the submission is certified and published. To remove an identity, pass its exact `Identity Name` from the release configuration to `Uninstall.ps1`; the default continues to remove the development identity:

```powershell
.\src\ShareToClipboard\Uninstall.ps1 -PackageName @('GhostToys.ShareToClipboard', 'YOUR_GITHUB_PACKAGE_IDENTITY', 'YOUR_PARTNER_CENTER_PACKAGE_IDENTITY')
```

Public-trust signing avoids manually trusting a development certificate but does not guarantee SmartScreen reputation or eliminate all Windows warnings. The Share Target is package-identity based: installing the package registers it, while launching the app executable directly does not. It appears only when another app invokes the Windows Share sheet; browser right-click menus are browser-specific.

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
$publishDirectory = '.\artifacts\ShareToClipboard\publish'
dotnet publish .\src\ShareToClipboard\ShareToClipboard.csproj --configuration Release --runtime win-x64 --self-contained true --output $publishDirectory -p:WindowsAppSDKSelfContained=true
.\src\ShareToClipboard\Package.ps1 -Channel Development -PublishDirectory $publishDirectory -CertificateThumbprint $cert.Thumbprint
```

After rebuilding, the package signer may have changed. Verify its thumbprint with `Get-AuthenticodeSignature '.\artifacts\ShareToClipboard\ShareToClipboard.msix'` and repeat the elevated trust steps above using that signer's thumbprint in `$expectedThumbprint`. Do not trust a certificate just because it has the expected subject name.

After installation, choose **Copy to Clipboard** from the Windows Share sheet and paste into a destination app. The Share Target integration is package-identity based; launching the executable directly does not register it. Full interactive Share-sheet verification requires a source app/browser that invokes the Windows Share sheet.