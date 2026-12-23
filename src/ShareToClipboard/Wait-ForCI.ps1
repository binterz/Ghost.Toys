[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')]
    [string] $Repository,

    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[0-9a-fA-F]{40}$')]
    [string] $CommitSha,

    [Parameter(Mandatory = $true)]
    [string] $Token,

    [string] $WorkflowFile = 'ci.yml',

    [string] $Branch = 'main',

    [string] $ApiBaseUrl = 'https://api.github.com',

    [ValidateRange(0, 86400)]
    [int] $TimeoutSeconds = 1800,

    [ValidateRange(0, 300)]
    [int] $PollIntervalSeconds = 15
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($Token)) {
    throw 'A GitHub token is required to inspect CI workflow runs.'
}
if ($WorkflowFile -notmatch '^[A-Za-z0-9_.-]+\.ya?ml$') {
    throw "WorkflowFile must be a YAML workflow file name, not a path: $WorkflowFile"
}
if ([string]::IsNullOrWhiteSpace($Branch)) {
    throw 'The CI branch must not be empty.'
}

$CommitSha = $CommitSha.ToLowerInvariant()
$workflowPath = ".github/workflows/$WorkflowFile"
$workflowReference = [uri]::EscapeDataString($WorkflowFile)
$branchQuery = [uri]::EscapeDataString($Branch)
$apiBase = $ApiBaseUrl.TrimEnd('/')
$requestUri = "$apiBase/repos/$Repository/actions/workflows/$workflowReference/runs?branch=$branchQuery&event=push&head_sha=$CommitSha&per_page=100"
$headers = @{
    Accept = 'application/vnd.github+json'
    Authorization = "Bearer $Token"
    'User-Agent' = 'Ghost.Toys-release-ci-gate'
    'X-GitHub-Api-Version' = '2022-11-28'
}

$timer = [System.Diagnostics.Stopwatch]::StartNew()
$latestObservedRun = $null
while ($true) {
    try {
        $response = Invoke-RestMethod -Uri $requestUri -Method Get -Headers $headers -ErrorAction Stop
        if ($null -eq $response -or $null -eq $response.PSObject.Properties['workflow_runs']) {
            throw 'The workflow-runs API response did not contain a workflow_runs collection.'
        }
    }
    catch {
        throw "Unable to query CI workflow runs for commit ${CommitSha}: $($_.Exception.Message)"
    }

    $matchingRuns = @(
        $response.workflow_runs | Where-Object {
            ($_.path -ceq $workflowPath -or $_.path -ceq $WorkflowFile) -and
            $_.head_branch -ceq $Branch -and
            $_.event -ceq 'push' -and
            $_.head_sha -ieq $CommitSha
        }
    )

    if ($matchingRuns.Count -gt 0) {
        $latestObservedRun = $matchingRuns |
            Sort-Object -Descending -Property @(
                @{ Expression = {
                    $timestamp = $_.run_started_at
                    if ([string]::IsNullOrWhiteSpace([string] $timestamp)) {
                        $timestamp = $_.created_at
                    }
                    if ([string]::IsNullOrWhiteSpace([string] $timestamp)) {
                        return [long] $_.id
                    }
                    return ([System.DateTimeOffset]::Parse([string] $timestamp)).UtcDateTime.Ticks
                } },
                @{ Expression = { [long] $_.id } }
            ) |
            Select-Object -First 1

        if ($latestObservedRun.status -ceq 'completed') {
            if ($latestObservedRun.conclusion -ceq 'success') {
                Write-Output "CI run $($latestObservedRun.id) succeeded for commit ${CommitSha}: $($latestObservedRun.html_url)"
                return
            }

            throw "Latest matching CI run $($latestObservedRun.id) completed with conclusion '$($latestObservedRun.conclusion)' for commit $CommitSha. Release is blocked."
        }
    }

    $remainingSeconds = $TimeoutSeconds - $timer.Elapsed.TotalSeconds
    if ($remainingSeconds -le 0) {
        if ($null -eq $latestObservedRun) {
            throw "No matching CI push run for commit $CommitSha on branch '$Branch' was found before the $TimeoutSeconds-second timeout. Release is blocked."
        }

        throw "Timed out waiting for CI run $($latestObservedRun.id) to complete successfully for commit $CommitSha. Last status: '$($latestObservedRun.status)'. Release is blocked."
    }

    $sleepSeconds = [int] [Math]::Min($PollIntervalSeconds, [Math]::Ceiling($remainingSeconds))
    Start-Sleep -Seconds $sleepSeconds
}