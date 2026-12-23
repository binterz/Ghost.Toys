$ErrorActionPreference = 'Stop'

$repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$waitScript = Join-Path $repositoryRoot 'src\ShareToClipboard\Wait-ForCI.ps1'
$releaseWorkflow = Join-Path $repositoryRoot '.github\workflows\release.yml'
$commitSha = 'abcdef0123456789abcdef0123456789abcdef01'
$global:ciGateTestState = [pscustomobject]@{
    Responses = @()
    ResponseIndex = 0
    ApiCalls = 0
    SleepCalls = 0
    ApiError = $false
    LastRequestUri = ''
}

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

function Assert-Contains {
    param(
        [string] $Value,
        [string] $Expected,
        [string] $Message
    )

    if ($Value -notlike "*$Expected*") {
        throw "$Message Expected '$Value' to contain '$Expected'."
    }
}

function Assert-Throws {
    param(
        [scriptblock] $Action,
        [string] $ExpectedMessage
    )

    try {
        & $Action | Out-Null
    }
    catch {
        if ($_.Exception.Message -like "*$ExpectedMessage*") {
            return
        }
        throw
    }

    throw "Expected an error containing '$ExpectedMessage'."
}

function New-CiRun {
    param(
        [long] $Id,
        [string] $Sha = $script:commitSha,
        [string] $Event = 'push',
        [string] $Branch = 'main',
        [string] $Path = '.github/workflows/ci.yml',
        [string] $Status = 'completed',
        [string] $Conclusion = 'success',
        [string] $CreatedAt = '2026-12-23T12:00:00Z',
        [string] $RunStartedAt = $CreatedAt
    )

    return [pscustomobject]@{
        id = $Id
        path = $Path
        head_branch = $Branch
        head_sha = $Sha
        event = $Event
        status = $Status
        conclusion = $Conclusion
        created_at = $CreatedAt
        run_started_at = $RunStartedAt
        html_url = "https://github.com/example/Ghost.Toys/actions/runs/$Id"
    }
}

function New-CiResponse {
    param([object[]] $Runs)

    return [pscustomobject]@{ workflow_runs = $Runs }
}

function Set-MockResponses {
    param([object[]] $Responses)

    $global:ciGateTestState.Responses = $Responses
    $global:ciGateTestState.ResponseIndex = 0
    $global:ciGateTestState.ApiCalls = 0
    $global:ciGateTestState.SleepCalls = 0
    $global:ciGateTestState.ApiError = $false
    $global:ciGateTestState.LastRequestUri = ''
}

function Invoke-CiGate {
    param([int] $TimeoutSeconds = 30)

    & $waitScript -Repository 'example/Ghost.Toys' -CommitSha $script:commitSha -Token 'test-token' -ApiBaseUrl 'https://api.github.test' -TimeoutSeconds $TimeoutSeconds -PollIntervalSeconds 0
}

function Invoke-RestMethod {
    [CmdletBinding()]
    param(
        [string] $Uri,
        [string] $Method,
        [hashtable] $Headers
    )

    $global:ciGateTestState.ApiCalls++
    $global:ciGateTestState.LastRequestUri = $Uri
    Assert-Equal 'GET' $Method 'CI gate must use the read-only workflow-runs endpoint.'
    Assert-Equal 'Bearer test-token' $Headers.Authorization 'CI gate must use the provided workflow token.'
    if ($global:ciGateTestState.ApiError) {
        throw 'Simulated GitHub API failure.'
    }
    if ($global:ciGateTestState.ResponseIndex -ge $global:ciGateTestState.Responses.Count) {
        throw 'CI gate requested more mocked API responses than provided.'
    }

    $response = $global:ciGateTestState.Responses[$global:ciGateTestState.ResponseIndex]
    $global:ciGateTestState.ResponseIndex++
    return $response
}

function Start-Sleep {
    param([int] $Seconds)

    $global:ciGateTestState.SleepCalls++
}

if (-not (Test-Path -LiteralPath $waitScript -PathType Leaf)) {
    throw "CI gate script was not found: $waitScript"
}

Set-MockResponses -Responses @((New-CiResponse -Runs @((New-CiRun -Id 101))))
$successOutput = Invoke-CiGate | Out-String
Assert-Contains $successOutput 'CI run 101 succeeded' 'A successful exact-commit CI run must pass the gate.'
Assert-Contains $global:ciGateTestState.LastRequestUri 'workflows/ci.yml/runs' 'The gate must query the CI workflow specifically.'
Assert-Contains $global:ciGateTestState.LastRequestUri 'branch=main' 'The gate must restrict CI to main.'
Assert-Contains $global:ciGateTestState.LastRequestUri 'event=push' 'The gate must ignore pull-request runs.'
Assert-Contains $global:ciGateTestState.LastRequestUri "head_sha=$commitSha" 'The gate must query the exact dispatched commit.'

Set-MockResponses -Responses @(
    (New-CiResponse -Runs @((New-CiRun -Id 102 -Status 'in_progress' -Conclusion ''))),
    (New-CiResponse -Runs @((New-CiRun -Id 102)))
)
$pendingOutput = Invoke-CiGate | Out-String
Assert-Contains $pendingOutput 'CI run 102 succeeded' 'The gate must wait for an in-progress CI run.'
Assert-Equal 2 $global:ciGateTestState.ApiCalls 'The gate must poll while the matching run is pending.'
Assert-Equal 1 $global:ciGateTestState.SleepCalls 'The gate must sleep between polls.'

Set-MockResponses -Responses @((New-CiResponse -Runs @(
    (New-CiRun -Id 103 -Event 'pull_request'),
    (New-CiRun -Id 104 -Sha 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'),
    (New-CiRun -Id 105 -Branch 'feature'),
    (New-CiRun -Id 106 -Path '.github/workflows/other.yml')
)))
Assert-Throws -Action { Invoke-CiGate -TimeoutSeconds 0 } -ExpectedMessage 'No matching CI push run'

Set-MockResponses -Responses @((New-CiResponse -Runs @()))
Assert-Throws -Action { Invoke-CiGate -TimeoutSeconds 0 } -ExpectedMessage 'No matching CI push run'

foreach ($conclusion in @('failure', 'cancelled')) {
    Set-MockResponses -Responses @((New-CiResponse -Runs @((New-CiRun -Id 107 -Status 'completed' -Conclusion $conclusion))))
    Assert-Throws -Action { Invoke-CiGate } -ExpectedMessage "conclusion '$conclusion'"
}

Set-MockResponses -Responses @((New-CiResponse -Runs @(
    (New-CiRun -Id 108 -CreatedAt '2026-12-23T12:00:00Z' -RunStartedAt '2026-12-23T12:00:00Z'),
    (New-CiRun -Id 109 -Status 'completed' -Conclusion 'failure' -CreatedAt '2026-12-23T12:01:00Z' -RunStartedAt '2026-12-23T12:01:00Z')
)))
Assert-Throws -Action { Invoke-CiGate } -ExpectedMessage "CI run 109 completed with conclusion 'failure'"

Set-MockResponses -Responses @((New-CiResponse -Runs @((New-CiRun -Id 110 -Status 'in_progress' -Conclusion ''))))
Assert-Throws -Action { Invoke-CiGate -TimeoutSeconds 0 } -ExpectedMessage 'Timed out waiting for CI run 110'

Set-MockResponses -Responses @()
$global:ciGateTestState.ApiError = $true
Assert-Throws -Action { Invoke-CiGate } -ExpectedMessage 'Unable to query CI workflow runs'

$releaseContent = [System.IO.File]::ReadAllText($releaseWorkflow)
if ($releaseContent -match '(?m)^\s+run:\s+Write-Output "SignPath request .*completed:') {
    throw 'The SignPath reporting command must use a block scalar so its colon is valid YAML.'
}
if ($releaseContent -notmatch '(?m)^  wait-for-ci:\r?\n' -or
    $releaseContent -notmatch '(?s)build-release-inputs:\r?\n    needs:\r?\n      - wait-for-ci\r?\n' -or
    $releaseContent -notmatch 'Wait-ForCI\.ps1') {
    throw 'Release packaging must depend on the CI success gate.'
}

Write-Output 'CI release gate tests passed.'
Remove-Variable -Name ciGateTestState -Scope Global