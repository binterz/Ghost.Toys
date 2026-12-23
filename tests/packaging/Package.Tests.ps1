$ErrorActionPreference = 'Stop'

$repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$packageScript = Join-Path $repositoryRoot 'src\ShareToClipboard\Package.ps1'
$verifyScript = Join-Path $repositoryRoot 'src\ShareToClipboard\Verify-GitHubPackage.ps1'
$verifyInstallerScript = Join-Path $repositoryRoot 'src\ShareToClipboard\Verify-GitHubInstaller.ps1'
$installerProject = Join-Path $repositoryRoot 'src\ShareToClipboard.Installer\ShareToClipboard.Installer.csproj'
$installerSource = Join-Path $repositoryRoot 'src\ShareToClipboard.Installer\Program.cs'
$sourceProject = Join-Path $repositoryRoot 'src\ShareToClipboard\ShareToClipboard.csproj'
$sourceManifest = Join-Path $repositoryRoot 'src\ShareToClipboard\Package.appxmanifest'
$ciWorkflowPath = Join-Path $repositoryRoot '.github\workflows\ci.yml'
$releaseWorkflowPath = Join-Path $repositoryRoot '.github\workflows\release.yml'
$uninstallScriptPath = Join-Path $repositoryRoot 'src\ShareToClipboard\Uninstall.ps1'
$testRoot = Join-Path $repositoryRoot 'artifacts\Package.Tests'
$testDirectory = Join-Path $testRoot ([guid]::NewGuid().ToString('N'))
$projectDirectory = Join-Path $testDirectory 'project'
$publishDirectory = Join-Path $testDirectory 'publish'
$outputDirectory = Join-Path $testDirectory 'output'
$certificates = @()

function Assert-Equal {
    param(
        [object] $Expected,
        [object] $Actual,
        [string] $Message
    )

    if ($Expected -ne $Actual) {
        throw "$Message Expected '$Expected', received '$Actual'."
    }
}

function Assert-Throws {
    param(
        [scriptblock] $Action,
        [string] $ExpectedMessage
    )

    try {
        & $Action
    }
    catch {
        if ($_.Exception.Message -like "*$ExpectedMessage*") {
            return
        }
        throw
    }

    throw "Expected an error containing '$ExpectedMessage'."
}

function Get-ManifestAttribute {
    param(
        [xml] $Manifest,
        [string] $XPath,
        [string] $Attribute
    )

    $node = $Manifest.SelectSingleNode($XPath)
    if ($null -eq $node) {
        throw "Manifest node not found: $XPath"
    }
    return $node.GetAttribute($Attribute)
}

function Get-PackagedManifest {
    param([string] $PackagePath)

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($PackagePath)
    try {
        $entry = $archive.GetEntry('AppxManifest.xml')
        if ($null -eq $entry) {
            throw "MSIX manifest was not found in package: $PackagePath"
        }
        $reader = [System.IO.StreamReader]::new($entry.Open())
        try {
            return [xml] $reader.ReadToEnd()
        }
        finally {
            $reader.Dispose()
        }
    }
    finally {
        $archive.Dispose()
    }
}

function Assert-PinnedActions {
    param([string] $WorkflowContent)

    $usesLines = [regex]::Matches($WorkflowContent, '(?m)^\s+uses:\s+(.+)$')
    if ($usesLines.Count -eq 0) {
        throw 'Workflow contains no actions to validate.'
    }
    foreach ($line in $usesLines) {
        if ($line.Groups[1].Value -notmatch '^[^@]+@[0-9a-f]{40}(?:\s+#.*)?$') {
            throw "Workflow action is not pinned to a full immutable SHA: $($line.Groups[1].Value)"
        }
    }
}

function Normalize-WorkflowContent {
    param([string] $WorkflowContent)

    return [regex]::Replace($WorkflowContent, '\r\n?', "`n")
}

function Assert-ReleaseBranchConfiguration {
    param([string] $WorkflowContent)

    $branch = 'master'
    $triggerPattern = '(?m)^on:\n  workflow_run:\n    workflows:\n      - CI\n    types:\n      - completed\n    branches:\n      - ' + [regex]::Escape($branch) + '(?:\n|$)'
    if ($WorkflowContent -notmatch $triggerPattern) {
        throw "Release workflow trigger must target $branch."
    }

    $buildJob = [regex]::Match($WorkflowContent, '(?ms)^  build-release-inputs:\n(?<body>.*?)(?=^  [a-z][a-z-]+:\n|\z)')
    $buildGuard = [regex]::Match($buildJob.Groups['body'].Value, '(?m)^    if: (.+)$')
    $requiredBuildConditions = @(
        "github.event.workflow_run.name == 'CI'",
        "github.event.workflow_run.conclusion == 'success'",
        "github.event.workflow_run.event == 'push'",
        "github.event.workflow_run.head_branch == '$branch'",
        'github.event.workflow_run.head_repository.full_name == github.repository',
        "github.ref == 'refs/heads/$branch'"
    )
    if (-not $buildJob.Success -or -not $buildGuard.Success) {
        throw 'Release build job must have a guarded condition targeting master.'
    }
    foreach ($condition in $requiredBuildConditions) {
        if ($buildGuard.Groups[1].Value -notmatch [regex]::Escape($condition)) {
            throw "Release build guard must include '$condition' and target master."
        }
    }

    $downstreamJobs = @(
        'package-github',
        'package-store',
        'sign-and-upload-github',
        'build-github-installer',
        'sign-github-installer',
        'submit-store-update',
        'publish-github-release'
    )
    foreach ($jobName in $downstreamJobs) {
        $jobPattern = '(?ms)^  ' + [regex]::Escape($jobName) + ':\n(?<body>.*?)(?=^  [a-z][a-z-]+:\n|\z)'
        $job = [regex]::Match($WorkflowContent, $jobPattern)
        $jobGuard = [regex]::Match($job.Groups['body'].Value, "(?m)^    if: .*github\.ref == 'refs/heads/$([regex]::Escape($branch))'.*$")
        if (-not $job.Success -or -not $jobGuard.Success) {
            throw "Release job '$jobName' must be guarded for refs/heads/master."
        }
    }
}

function Assert-CIWorkflowSecurity {
    param([string] $WorkflowContent)

    $normalizedWorkflow = Normalize-WorkflowContent -WorkflowContent $WorkflowContent
    if ($normalizedWorkflow -notmatch '(?m)^permissions:\n  contents: read$' -or
        $normalizedWorkflow -match '(?i)\$\{\{\s*secrets\.|\bsecrets\.') {
        throw 'CI must use read-only repository permissions and must not reference release secrets.'
    }
}

function Assert-WorkflowPowerShellSyntax {
    param([string] $WorkflowContent)

    $lines = $WorkflowContent -split '\r?\n'
    for ($index = 0; $index -lt $lines.Count; $index++) {
        $runMatch = [regex]::Match($lines[$index], '^(?<indent>\s*)run:\s*\|\s*$')
        if (-not $runMatch.Success) {
            continue
        }

        $blockIndent = $runMatch.Groups['indent'].Value.Length + 2
        $codeLines = @()
        $lineIndex = $index + 1
        while ($lineIndex -lt $lines.Count) {
            $line = $lines[$lineIndex]
            if ([string]::IsNullOrWhiteSpace($line)) {
                $codeLines += ''
                $lineIndex++
                continue
            }
            $lineIndent = [regex]::Match($line, '^\s*').Length
            if ($lineIndent -lt $blockIndent) {
                break
            }
            $codeLines += $line.Substring($blockIndent)
            $lineIndex++
        }

        $tokens = $null
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseInput(($codeLines -join [Environment]::NewLine), [ref] $tokens, [ref] $errors) | Out-Null
        if ($errors.Count -gt 0) {
            throw "Malformed PowerShell in release workflow run block: $($errors[0].Message)"
        }
        $index = $lineIndex - 1
    }
}

try {
    New-Item -ItemType Directory -Force -Path $projectDirectory, $publishDirectory | Out-Null
    Copy-Item -LiteralPath $sourceProject -Destination (Join-Path $projectDirectory 'ShareToClipboard.csproj')
    Copy-Item -LiteralPath $sourceManifest -Destination (Join-Path $projectDirectory 'Package.appxmanifest')
    [System.IO.File]::WriteAllText((Join-Path $publishDirectory 'ShareToClipboard.exe'), 'test executable')
    [System.IO.File]::WriteAllText((Join-Path $publishDirectory 'payload.txt'), 'publish payload')

    $sourceManifestBefore = [System.IO.File]::ReadAllText($sourceManifest)
    $validation = & $packageScript -Channel GitHub -ProjectDirectory $projectDirectory -IdentityName 'GhostToys.Test.GitHub' -Publisher 'CN=Test GitHub' -DisplayName 'Copy to Clipboard GitHub' -ValidateOnly | Out-String
    if ($validation -notmatch 'version 1\.0\.0\.0') {
        throw "Committed version did not map to the expected MSIX version: $validation"
    }

    $githubArguments = @{
        Channel = 'GitHub'
        ProjectDirectory = $projectDirectory
        PublishDirectory = $publishDirectory
        OutputDirectory = $outputDirectory
        IdentityName = 'GhostToys.Test.GitHub'
        Publisher = 'CN=Test GitHub'
        DisplayName = 'Copy to Clipboard GitHub'
        StageOnly = $true
    }
    $null = & $packageScript @githubArguments
    $githubStage = Join-Path $outputDirectory 'staging\GitHub'
    [xml] $githubManifest = [System.IO.File]::ReadAllText((Join-Path $githubStage 'AppxManifest.xml'))
    Assert-Equal 'GhostToys.Test.GitHub' (Get-ManifestAttribute -Manifest $githubManifest -XPath "/*[local-name()='Package']/*[local-name()='Identity']" -Attribute 'Name') 'GitHub identity was not staged.'
    Assert-Equal 'CN=Test GitHub' (Get-ManifestAttribute -Manifest $githubManifest -XPath "/*[local-name()='Package']/*[local-name()='Identity']" -Attribute 'Publisher') 'GitHub publisher was not staged.'
    Assert-Equal '1.0.0.0' (Get-ManifestAttribute -Manifest $githubManifest -XPath "/*[local-name()='Package']/*[local-name()='Identity']" -Attribute 'Version') 'MSIX version mapping failed.'
    Assert-Equal 'Copy to Clipboard GitHub' $githubManifest.SelectSingleNode("/*[local-name()='Package']/*[local-name()='Applications']/*[local-name()='Application']/*[local-name()='VisualElements']").GetAttribute('DisplayName') 'GitHub display name was not staged.'
    $githubFormats = @($githubManifest.SelectNodes("//*[local-name()='DataFormat']") | ForEach-Object InnerText | Sort-Object)
    $expectedFormats = @('Bitmap', 'Html', 'Rtf', 'StorageItems', 'Text', 'Uri', 'WebLink') | Sort-Object
    if (Compare-Object $expectedFormats $githubFormats) {
        throw 'Staged GitHub manifest did not preserve all Share Target data formats.'
    }
    if (-not (Test-Path -LiteralPath (Join-Path $githubStage 'payload.txt'))) {
        throw 'Published payload was not copied into the GitHub staging directory.'
    }

    $stalePayload = Join-Path $githubStage 'stale.txt'
    [System.IO.File]::WriteAllText($stalePayload, 'stale')
    $null = & $packageScript @githubArguments
    if (Test-Path -LiteralPath $stalePayload) {
        throw 'A repeat staging run retained stale payload files.'
    }

    $storeArguments = @{
        Channel = 'Store'
        ProjectDirectory = $projectDirectory
        PublishDirectory = $publishDirectory
        OutputDirectory = $outputDirectory
        IdentityName = 'GhostToys.Test.Store'
        Publisher = 'CN=Test Store'
        DisplayName = 'Copy to Clipboard Store'
        StageOnly = $true
    }
    $null = & $packageScript @storeArguments
    $storeManifestPath = Join-Path $outputDirectory 'staging\Store\AppxManifest.xml'
    [xml] $storeManifest = [System.IO.File]::ReadAllText($storeManifestPath)
    Assert-Equal 'GhostToys.Test.Store' (Get-ManifestAttribute -Manifest $storeManifest -XPath "/*[local-name()='Package']/*[local-name()='Identity']" -Attribute 'Name') 'Store identity was not staged.'
    Assert-Equal 'CN=Test Store' (Get-ManifestAttribute -Manifest $storeManifest -XPath "/*[local-name()='Package']/*[local-name()='Identity']" -Attribute 'Publisher') 'Store publisher was not staged.'

    $githubArguments.StageOnly = $false
    $null = & $packageScript @githubArguments
    $githubPackagePath = Join-Path $outputDirectory 'ShareToClipboard-GitHub.msix'
    if (-not (Test-Path -LiteralPath $githubPackagePath -PathType Leaf)) {
        throw 'GitHub MSIX was not created.'
    }
    $githubPackageManifest = Get-PackagedManifest -PackagePath $githubPackagePath
    Assert-Equal 'GhostToys.Test.GitHub' (Get-ManifestAttribute -Manifest $githubPackageManifest -XPath "/*[local-name()='Package']/*[local-name()='Identity']" -Attribute 'Name') 'GitHub MSIX contains the wrong identity.'
    Assert-Equal 'NotSigned' (Get-AuthenticodeSignature -FilePath $githubPackagePath).Status.ToString() 'GitHub package must remain unsigned before SignPath.'
    Assert-Throws -Action {
        & $verifyScript -PackagePath $githubPackagePath -ExpectedIdentityName 'GhostToys.Test.GitHub' -ExpectedPublisher 'CN=Test GitHub' -ExpectedVersion '1.0.0.0'
    } -ExpectedMessage 'not valid and trusted'
    Assert-Throws -Action {
        & $verifyScript -PackagePath $githubPackagePath -ExpectedIdentityName 'GhostToys.Test.GitHub' -ExpectedPublisher 'CN=Unexpected Publisher' -ExpectedVersion '1.0.0.0'
    } -ExpectedMessage 'manifest publisher'

    $storeArguments.StageOnly = $false
    $null = & $packageScript @storeArguments
    $storePackagePath = Join-Path $outputDirectory 'ShareToClipboard-Store.msix'
    if (-not (Test-Path -LiteralPath $storePackagePath -PathType Leaf)) {
        throw 'Store MSIX was not created.'
    }
    $storePackageManifest = Get-PackagedManifest -PackagePath $storePackagePath
    Assert-Equal 'GhostToys.Test.Store' (Get-ManifestAttribute -Manifest $storePackageManifest -XPath "/*[local-name()='Package']/*[local-name()='Identity']" -Attribute 'Name') 'Store MSIX contains the wrong identity.'
    Assert-Equal 'NotSigned' (Get-AuthenticodeSignature -FilePath $storePackagePath).Status.ToString() 'Store package must remain unsigned for Partner Center.'

    $projectPath = Join-Path $projectDirectory 'ShareToClipboard.csproj'
    $validProject = [System.IO.File]::ReadAllText($projectPath)
    [System.IO.File]::WriteAllText($projectPath, $validProject.Replace('<Version>1.0.0</Version>', '<Version>65536.0.0</Version>'))
    Assert-Throws -Action {
        & $packageScript -Channel GitHub -ProjectDirectory $projectDirectory -IdentityName 'GhostToys.Test.GitHub' -Publisher 'CN=Test GitHub' -DisplayName 'Copy to Clipboard GitHub' -ValidateOnly
    } -ExpectedMessage 'MSIX limit'
    [System.IO.File]::WriteAllText($projectPath, $validProject)

    Assert-Throws -Action {
        & $packageScript -Channel GitHub -ProjectDirectory $projectDirectory -IdentityName 'YOUR_PACKAGE_ID' -Publisher 'CN=Test GitHub' -DisplayName 'Copy to Clipboard GitHub' -ValidateOnly
    } -ExpectedMessage 'placeholder'
    Assert-Throws -Action {
        & $packageScript -Channel GitHub -ProjectDirectory $projectDirectory -IdentityName 'GhostToys.Test.GitHub' -Publisher 'CN=Ghost Toys Development' -DisplayName 'Copy to Clipboard GitHub' -ValidateOnly
    } -ExpectedMessage 'development publisher'

    $mismatchCertificate = New-SelfSignedCertificate -Type Custom -Subject 'CN=Package Test Mismatch' -KeyUsage DigitalSignature -CertStoreLocation 'Cert:\CurrentUser\My' -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3')
    $certificates += $mismatchCertificate
    Assert-Throws -Action {
        & $packageScript -Channel Development -ProjectDirectory $projectDirectory -CertificateThumbprint $mismatchCertificate.Thumbprint -ValidateOnly
    } -ExpectedMessage 'does not match package publisher'

    $developmentCertificate = New-SelfSignedCertificate -Type Custom -Subject 'CN=Ghost Toys Development' -KeyUsage DigitalSignature -CertStoreLocation 'Cert:\CurrentUser\My' -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3')
    $certificates += $developmentCertificate
    $developmentArguments = @{
        Channel = 'Development'
        ProjectDirectory = $projectDirectory
        PublishDirectory = $publishDirectory
        OutputDirectory = $outputDirectory
        CertificateThumbprint = $developmentCertificate.Thumbprint
    }
    $null = & $packageScript @developmentArguments
    $developmentPackagePath = Join-Path $outputDirectory 'ShareToClipboard.msix'
    $developmentSignature = Get-AuthenticodeSignature -FilePath $developmentPackagePath
    Assert-Equal $developmentCertificate.Thumbprint $developmentSignature.SignerCertificate.Thumbprint 'Development MSIX was not signed by the selected certificate.'

    $developmentStalePayload = Join-Path $outputDirectory 'staging\Development\stale.txt'
    [System.IO.File]::WriteAllText($developmentStalePayload, 'stale')
    $null = & $packageScript @developmentArguments
    if (Test-Path -LiteralPath $developmentStalePayload) {
        throw 'A repeat MSIX packaging run retained stale payload files.'
    }
    $developmentSignature = Get-AuthenticodeSignature -FilePath $developmentPackagePath
    Assert-Equal $developmentCertificate.Thumbprint $developmentSignature.SignerCertificate.Thumbprint 'Repeated development MSIX packaging lost or changed its signature.'

    if ([System.IO.File]::ReadAllText($sourceManifest) -cne $sourceManifestBefore) {
        throw 'Packaging modified the checked-in source manifest.'
    }

    $installerTestPackage = Join-Path $testDirectory 'InstallerTestPayload.msix'
    $installerOutputDirectory = Join-Path $testDirectory 'installer-publish'
    $extractedTestPackage = Join-Path $testDirectory 'extracted\InstallerTestPayload.msix'
    $installerPayloadBytes = [System.Text.Encoding]::UTF8.GetBytes('test package payload')
    [System.IO.File]::WriteAllBytes($installerTestPackage, $installerPayloadBytes)
    $publishInstallerArguments = @(
        'publish',
        $installerProject,
        '--configuration', 'Release',
        '--runtime', 'win-x64',
        '--self-contained', 'true',
        "-p:GitHubMsixPath=$installerTestPackage",
        '-p:RequireGitHubMsix=true',
        '-p:PublishSingleFile=true',
        '-p:Version=1.0.0',
        '--output', $installerOutputDirectory
    )
    & dotnet @publishInstallerArguments
    if ($LASTEXITCODE -ne 0) {
        throw "Test installer publish failed with exit code $LASTEXITCODE."
    }

    $installerExecutable = Join-Path $installerOutputDirectory 'ShareToClipboardInstaller.exe'
    if (-not (Test-Path -LiteralPath $installerExecutable -PathType Leaf)) {
        throw 'Single-file installer executable was not published.'
    }
    if (Test-Path -LiteralPath (Join-Path $installerOutputDirectory 'InstallerTestPayload.msix')) {
        throw 'Installer package payload was emitted as a sidecar instead of being embedded.'
    }

    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $extractedTestPackage) | Out-Null
    & $installerExecutable --extract-only $extractedTestPackage
    if ($LASTEXITCODE -ne 0) {
        throw "Installer failed to extract its test payload (exit code $LASTEXITCODE)."
    }
    $expectedPayloadHash = (Get-FileHash -LiteralPath $installerTestPackage -Algorithm SHA256).Hash
    Assert-Equal $expectedPayloadHash (Get-FileHash -LiteralPath $extractedTestPackage -Algorithm SHA256).Hash 'Extracted installer payload did not match the embedded test payload.'

    & $installerExecutable --extract-only $extractedTestPackage
    if ($LASTEXITCODE -eq 0) {
        throw 'Installer extraction unexpectedly overwrote an existing destination file.'
    }
    Assert-Equal $expectedPayloadHash (Get-FileHash -LiteralPath $extractedTestPackage -Algorithm SHA256).Hash 'Failed overwrite attempt modified the existing payload.'

    & $installerExecutable --invalid-option
    if ($LASTEXITCODE -ne 2) {
        throw "Installer did not reject an unsupported command-line option (exit code $LASTEXITCODE)."
    }
    $global:LASTEXITCODE = 0

    $missingPayloadOutputDirectory = Join-Path $testDirectory 'installer-without-payload'
    $missingPayloadArguments = @(
        'publish',
        $installerProject,
        '--configuration', 'Release',
        '--runtime', 'win-x64',
        '--self-contained', 'true',
        '--no-restore',
        '-p:RequireGitHubMsix=true',
        '--output', $missingPayloadOutputDirectory
    )
    $missingPayloadOutput = (& dotnet @missingPayloadArguments 2>&1 | Out-String)
    $missingPayloadExitCode = $LASTEXITCODE
    if ($missingPayloadExitCode -eq 0) {
        throw 'Installer publish unexpectedly succeeded without an embedded MSIX payload.'
    }
    if ($missingPayloadOutput -notmatch 'Set GitHubMsixPath to the verified GitHub MSIX before publishing the installer\.') {
        throw "Installer publish failed without the expected missing-payload diagnostic (exit code $missingPayloadExitCode):`n$missingPayloadOutput"
    }
    $global:LASTEXITCODE = 0

    Assert-Throws -Action {
        & $verifyInstallerScript -InstallerPath $installerExecutable -ExpectedPublisher 'CN=Test GitHub' -VerifiedPackagePath $githubPackagePath -ExtractedPackagePath (Join-Path $testDirectory 'must-not-extract.msix')
    } -ExpectedMessage 'not valid and trusted'

    $ciWorkflowSource = [System.IO.File]::ReadAllText($ciWorkflowPath)
    foreach ($lineEnding in @("`n", "`r`n")) {
        $ciWorkflowVariant = [regex]::Replace($ciWorkflowSource, '\r\n?', $lineEnding)
        Assert-CIWorkflowSecurity -WorkflowContent $ciWorkflowVariant

        $writableCiWorkflow = $ciWorkflowVariant -replace '(?m)^permissions:\r?\n  contents: read(?=\r?$)', "permissions:$lineEnding  contents: write"
        if ($writableCiWorkflow -notmatch '(?m)^permissions:\r?\n  contents: write\r?$') {
            throw 'Could not create writable-permissions test fixture.'
        }
        Assert-Throws -Action {
            Assert-CIWorkflowSecurity -WorkflowContent $writableCiWorkflow
        } -ExpectedMessage 'read-only repository permissions'

        $ciWorkflowWithSecret = $ciWorkflowVariant + $lineEnding + '# secrets.TEST_TOKEN'
        Assert-Throws -Action {
            Assert-CIWorkflowSecurity -WorkflowContent $ciWorkflowWithSecret
        } -ExpectedMessage 'must not reference release secrets'
    }
    $ciWorkflow = Normalize-WorkflowContent -WorkflowContent $ciWorkflowSource
    if ($ciWorkflow -notmatch '(?m)^on:\r?\n  push:\r?\n  pull_request:') {
        throw 'CI must run for pushes and pull requests.'
    }
    Assert-PinnedActions -WorkflowContent $ciWorkflow

    $releaseWorkflow = Normalize-WorkflowContent -WorkflowContent ([System.IO.File]::ReadAllText($releaseWorkflowPath))
    Assert-ReleaseBranchConfiguration -WorkflowContent $releaseWorkflow
    $wrongTriggerBranchWorkflow = $releaseWorkflow -replace '(?m)^      - master$', '      - main'
    Assert-Throws -Action {
        Assert-ReleaseBranchConfiguration -WorkflowContent $wrongTriggerBranchWorkflow
    } -ExpectedMessage 'must target master'
    $wrongGuardBranchWorkflow = $releaseWorkflow -replace "head_branch == 'master'", "head_branch == 'main'" -replace "refs/heads/master", "refs/heads/main"
    Assert-Throws -Action {
        Assert-ReleaseBranchConfiguration -WorkflowContent $wrongGuardBranchWorkflow
    } -ExpectedMessage 'target master'
    $packageStoreJob = [regex]::Match($releaseWorkflow, '(?ms)^  package-store:\n(?<body>.*?)(?=^  [a-z][a-z-]+:\n|\z)')
    $packageStoreGuard = [regex]::Match($packageStoreJob.Groups['body'].Value, '(?m)^    if: .+$')
    if (-not $packageStoreGuard.Success -or $packageStoreGuard.Value -notmatch 'refs/heads/master') {
        throw 'Could not create the downstream branch-guard test fixture.'
    }
    $wrongDownstreamGuardWorkflow = $releaseWorkflow.Replace(
        $packageStoreGuard.Value,
        $packageStoreGuard.Value.Replace('refs/heads/master', 'refs/heads/main'))
    if ($wrongDownstreamGuardWorkflow -ceq $releaseWorkflow) {
        throw 'Could not mutate the package-store branch-guard test fixture.'
    }
    Assert-Throws -Action {
        Assert-ReleaseBranchConfiguration -WorkflowContent $wrongDownstreamGuardWorkflow
    } -ExpectedMessage "Release job 'package-store'"
    $checkoutCount = [regex]::Matches($releaseWorkflow, 'uses: actions/checkout@[0-9a-f]{40}').Count
    $testedCommitCheckoutCount = [regex]::Matches($releaseWorkflow, 'ref: \$\{\{ github\.event\.workflow_run\.head_sha \}\}').Count
    if ($releaseWorkflow -match '(?m)^  workflow_dispatch:$' -or
        $releaseWorkflow -match '(?i)wait-for-ci|Wait-ForCI\.ps1' -or
        $ciWorkflow -match '(?i)CIReleaseGate\.Tests\.ps1|Wait-ForCI\.ps1' -or
        $checkoutCount -eq 0 -or $checkoutCount -ne $testedCommitCheckoutCount -or
        $releaseWorkflow -notmatch '(?m)^  RELEASE_COMMIT_SHA: \$\{\{ github\.event\.workflow_run\.head_sha \}\}$' -or
        $releaseWorkflow -notmatch 'target_commitish = \$env:RELEASE_COMMIT_SHA' -or
        $releaseWorkflow -match 'target_commitish = \$env:GITHUB_SHA' -or
        $releaseWorkflow -match '(?m)^\s+run:\s+Write-Output "SignPath request .*completed:') {
        throw 'Release must automatically follow successful same-repository master push CI and build/tag the exact tested commit, without polling or manual dispatch.'
    }
    $repositoryVariables = @(
        'DOTNET_VERSION',
        'GITHUB_PACKAGE_IDENTITY_NAME',
        'GITHUB_PACKAGE_PUBLISHER',
        'GITHUB_PACKAGE_DISPLAY_NAME',
        'STORE_PACKAGE_IDENTITY_NAME',
        'STORE_PACKAGE_PUBLISHER',
        'STORE_PACKAGE_DISPLAY_NAME',
        'STORE_PRODUCT_ID',
        'STORE_PRODUCT_IS_FREE',
        'SIGNPATH_ORGANIZATION_ID',
        'SIGNPATH_PROJECT_SLUG',
        'SIGNPATH_SIGNING_POLICY_SLUG',
        'SIGNPATH_ARTIFACT_CONFIGURATION_SLUG',
        'SIGNPATH_INSTALLER_ARTIFACT_CONFIGURATION_SLUG'
    )
    foreach ($variableName in $repositoryVariables) {
        $variableBinding = '(?m)^  ' + [regex]::Escape($variableName) + ': \$\{\{ vars\.' + [regex]::Escape($variableName) + ' \}\}$'
        if ($releaseWorkflow -notmatch $variableBinding) {
            throw "Release setting '$variableName' must be bound to a GitHub repository variable."
        }
    }
    if ($releaseWorkflow -match '\$\{\{\s*vars\.(SIGNPATH_API_TOKEN|AZURE_AD_TENANT_ID|AZURE_AD_APPLICATION_CLIENT_ID|AZURE_AD_APPLICATION_SECRET|SELLER_ID)') {
        throw 'Release credentials must remain protected GitHub environment secrets, not repository variables.'
    }
    if ($releaseWorkflow -notmatch 'DOTNET_VERSION -notmatch') {
        throw 'Release workflow must validate the configured .NET SDK repository variable.'
    }
    if ($releaseWorkflow -notmatch 'SignPath organization, project, signing-policy, and installer artifact-configuration values must be reviewed before signing' -or
        $releaseWorkflow -notmatch 'STORE_PRODUCT_ID must be the reviewed Partner Center product ID') {
        throw 'Release workflow must fail closed when signing or Store product variables are missing or placeholders.'
    }
    if ($releaseWorkflow -notmatch '(?m)^permissions:\r?\n  contents: read$' -or
        $releaseWorkflow -notmatch '(?m)^    if: github\.ref == ''refs/heads/master''(?:$| &&)' -or
        $releaseWorkflow -notmatch '(?m)^    environment: release-build$' -or
        $releaseWorkflow -notmatch '(?m)^  workflow_run:$' -or
        $releaseWorkflow -match '(?m)^  (push|pull_request):') {
        throw 'Release workflow must be CI-completion-only, master-only, protected by release-build, and read-only.'
    }
    if ($releaseWorkflow -notmatch 'git tag --list' -or $releaseWorkflow -notmatch 'must be greater than the latest release tag') {
        throw 'Release workflow must reject duplicate and non-increasing versions.'
    }
    if ($releaseWorkflow -notmatch 'github_enabled: \$\{\{ steps\.release-version\.outputs\.github_enabled \}\}' -or
        $releaseWorkflow -notmatch 'store_enabled: \$\{\{ steps\.release-version\.outputs\.store_enabled \}\}' -or
        $releaseWorkflow -notmatch 'GitHub release channel is unavailable' -or
        $releaseWorkflow -notmatch 'Microsoft Store channel is unavailable') {
        throw 'Release workflow must evaluate GitHub and Store eligibility independently.'
    }
    $verifier = [System.IO.File]::ReadAllText($verifyScript)
    if ($releaseWorkflow -notmatch 'Verify-GitHubPackage\.ps1' -or
        $verifier -notmatch "Status -ne 'Valid'" -or
        $verifier -notmatch 'TimeStamperCertificate' -or
        $verifier -notmatch 'SignerCertificate\.Subject' -or
        $verifier -notmatch 'SignTool verification failed') {
        throw 'GitHub release must be gated on trusted signature, timestamp, signer, and manifest verification.'
    }
    if ($releaseWorkflow -notmatch 'signpath/github-action-submit-signing-request@[0-9a-f]{40}' -or
        [regex]::Matches($releaseWorkflow, 'signpath/github-action-submit-signing-request@[0-9a-f]{40}').Count -ne 2 -or
        $releaseWorkflow -notmatch 'wait-for-completion-timeout-in-seconds: 1800' -or
        $releaseWorkflow -notmatch 'secrets\.SIGNPATH_API_TOKEN' -or
        $releaseWorkflow -notmatch 'SignPath must return exactly one MSIX package' -or
        $releaseWorkflow -notmatch 'SignPath must return exactly one installer executable' -or
        $releaseWorkflow -notmatch 'artifact-configuration-slug: \$\{\{ env\.SIGNPATH_INSTALLER_ARTIFACT_CONFIGURATION_SLUG \}\}' -or
        $releaseWorkflow -notmatch 'build-github-installer:\r?\n    needs:\r?\n      - build-release-inputs\r?\n      - sign-and-upload-github' -or
        $releaseWorkflow -notmatch 'sign-github-installer:\r?\n    needs:\r?\n      - build-release-inputs\r?\n      - build-github-installer' -or
        $releaseWorkflow -notmatch 'publish-github-release:\r?\n    needs:\r?\n      - build-release-inputs\r?\n      - sign-github-installer') {
        throw 'MSIX and installer signing must use pinned SignPath requests, protected credentials, bounded waits, and gate publication.'
    }
    $installerVerifier = [System.IO.File]::ReadAllText($verifyInstallerScript)
    $installerProgram = [System.IO.File]::ReadAllText($installerSource)
    $installerProjectContent = [System.IO.File]::ReadAllText($installerProject)
    if ($releaseWorkflow -notmatch 'Verify-GitHubInstaller\.ps1' -or
        $releaseWorkflow -notmatch 'ShareToClipboardInstaller\.exe' -or
        $releaseWorkflow -notmatch 'RequireGitHubMsix=true' -or
        $releaseWorkflow -notmatch 'path: artifacts/github-installer-unsigned/ShareToClipboardInstaller\.exe' -or
        $releaseWorkflow -notmatch 'foreach \(\$assetPath in @\(\$installerPath, \$checksumPath\)\)' -or
        $installerVerifier -notmatch "Status -ne 'Valid'" -or
        $installerVerifier -notmatch 'TimeStamperCertificate' -or
        $installerVerifier -notmatch 'Get-FileHash' -or
        $installerProgram -notmatch 'Add-AppxPackage -Path \$env:GHOST_TOYS_MSIX_PATH' -or
        $installerProgram -notmatch 'FileMode.CreateNew' -or
        $installerProjectContent -notmatch '<PublishSingleFile>true</PublishSingleFile>' -or
        $installerProjectContent -notmatch 'EmbeddedResource Include="\$\(GitHubMsixPath\)"') {
        throw 'The executable installer must be single-file, install the embedded package, and verify its trusted signature and payload before publication.'
    }
    $msixVerificationIndex = $releaseWorkflow.IndexOf('- name: Verify the MSIX before embedding', [System.StringComparison]::Ordinal)
    $installerPublishIndex = $releaseWorkflow.IndexOf('- name: Publish self-contained executable with the verified MSIX embedded', [System.StringComparison]::Ordinal)
    $installerSignatureVerificationIndex = $releaseWorkflow.IndexOf('- name: Verify installer signature and embedded MSIX', [System.StringComparison]::Ordinal)
    $githubPublicationIndex = $releaseWorkflow.IndexOf('- name: Create draft release and publish verified installer with checksum', [System.StringComparison]::Ordinal)
    if ($msixVerificationIndex -lt 0 -or $installerPublishIndex -le $msixVerificationIndex -or
        $installerSignatureVerificationIndex -lt 0 -or $githubPublicationIndex -le $installerSignatureVerificationIndex) {
        throw 'The release workflow must verify the signed MSIX before embedding and verify the signed installer before publication.'
    }
    $storeJobMatch = [regex]::Match($releaseWorkflow, '(?s)  submit-store-update:\r?\n(.*?)(?:\r?\n  [a-z][a-z-]+:\r?\n|\z)')
    if (-not $storeJobMatch.Success -or
        $storeJobMatch.Groups[1].Value -notmatch '(?m)^    needs:\r?\n      - build-release-inputs\r?\n      - package-store$' -or
        $storeJobMatch.Groups[1].Value -match 'sign-and-upload-github|sign-github-installer' -or
        $releaseWorkflow -notmatch 'STORE_PRODUCT_IS_FREE: \$\{\{ vars\.STORE_PRODUCT_IS_FREE \}\}' -or
        $releaseWorkflow -notmatch 'microsoft/microsoft-store-apppublisher@[0-9a-f]{40}' -or
        $releaseWorkflow -notmatch 'version: v0\.4\.5' -or
        $releaseWorkflow -notmatch 'msstore publish \$packagePath -id \$env:STORE_PRODUCT_ID' -or
        $releaseWorkflow -notmatch 'msstore submission status \$env:STORE_PRODUCT_ID' -or
        $releaseWorkflow -notmatch 'returned no submission status' -or
        $releaseWorkflow -notmatch 'Partner Center reports a failed or rejected submission') {
        throw 'Store update must use a protected, independent job with pinned CLI setup, free-product gating, and submission-status reporting.'
    }
    if ($releaseWorkflow -notmatch '(?s)  package-github:\r?\n    needs: build-release-inputs.*?published-win-x64.*?github-unsigned' -or
        $releaseWorkflow -notmatch '(?s)  package-store:\r?\n    needs: build-release-inputs.*?published-win-x64.*?store-submission') {
        throw 'GitHub and Store packages must be assembled in separate jobs from the same tested publish artifact.'
    }
    $installerVerifierTokens = $null
    $installerVerifierErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($verifyInstallerScript, [ref] $installerVerifierTokens, [ref] $installerVerifierErrors) | Out-Null
    if ($installerVerifierErrors.Count -gt 0) {
        throw "Verify-GitHubInstaller.ps1 syntax is invalid: $($installerVerifierErrors[0].Message)"
    }
    $uninstallTokens = $null
    $uninstallErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($uninstallScriptPath, [ref] $uninstallTokens, [ref] $uninstallErrors) | Out-Null
    if ($uninstallErrors.Count -gt 0) {
        throw "Uninstall.ps1 syntax is invalid: $($uninstallErrors[0].Message)"
    }
    Assert-WorkflowPowerShellSyntax -WorkflowContent $releaseWorkflow
    Assert-PinnedActions -WorkflowContent $releaseWorkflow

    Write-Output 'Packaging/workflow tests passed: channel manifests, repeat packaging, development signing, GitHub variable bindings, installer single-file extraction and failure handling, signature verification gates, secret isolation, independent release channels, and Store submission checks.'
}
finally {
    foreach ($certificate in $certificates) {
        Remove-Item -LiteralPath "Cert:\CurrentUser\My\$($certificate.Thumbprint)" -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $testDirectory) {
        Remove-Item -LiteralPath $testDirectory -Recurse -Force
    }
}