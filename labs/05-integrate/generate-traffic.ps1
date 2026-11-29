#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$ProjectEndpoint = $env:AZURE_AI_PROJECT_ENDPOINT,
    [string]$DatasetPath = (Join-Path $PSScriptRoot 'data\support-call-tests.jsonl'),
    [ValidateRange(1, 10)][int]$Rounds = 1,
    [ValidateRange(0, 300)][int]$IntervalSeconds = 5,
    [ValidatePattern('^\d+$')][string]$SupportVersion,
    [ValidatePattern('^\d+$')][string]$CopilotVersion,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

if (-not $PSBoundParameters.ContainsKey('ProjectEndpoint')) {
    $envFile = Join-Path $PSScriptRoot '.env'
    if (Test-Path -LiteralPath $envFile) {
        foreach ($line in Get-Content -LiteralPath $envFile) {
            if ($line -match '^\s*AZURE_AI_PROJECT_ENDPOINT\s*=\s*(.*?)\s*$') {
                $ProjectEndpoint = $Matches[1].Trim().Trim('"', "'")
            }
        }
    }
}

$endpointUri = $null
if (-not [uri]::TryCreate($ProjectEndpoint, [UriKind]::Absolute, [ref]$endpointUri) -or
    $endpointUri.Scheme -ne 'https' -or $endpointUri.AbsolutePath -notmatch '^/api/projects/[^/]+/?$' -or
    $endpointUri.Query -or $endpointUri.Fragment -or $endpointUri.UserInfo -or
    $ProjectEndpoint -match 'YOUR_|[<>]') {
    throw 'Set AZURE_AI_PROJECT_ENDPOINT in the lab .env file, or pass -ProjectEndpoint with an existing HTTPS Foundry project endpoint.'
}
$ProjectEndpoint = $ProjectEndpoint.TrimEnd('/')

$cases = @(Get-Content -LiteralPath $DatasetPath | Where-Object { $_.Trim() } | ForEach-Object {
    $case = $_ | ConvertFrom-Json
    if ($case.id -isnot [string] -or [string]::IsNullOrWhiteSpace($case.id) -or
        $case.query -isnot [string] -or [string]::IsNullOrWhiteSpace($case.query)) {
        throw 'Every dataset row must contain a nonempty string id and query.'
    }
    $case
})
if ($cases.Count -eq 0) { throw 'The traffic dataset must contain at least one test case.' }
if (-not $DryRun) { Get-Command azd -ErrorAction Stop | Out-Null }

$agents = @(
    @{ Name = 'lab5-support-agent'; Version = $SupportVersion }
    @{ Name = 'lab5-support-agent-copilot'; Version = $CopilotVersion }
)
$followup = 'Now read CALL-1002 for that same customer. What is its stored resolution? Do not change any records.'

function Invoke-TrafficTurn {
    param([hashtable]$Agent, [string]$Question, [switch]$NewConversation)

    $agentEndpoint = "$ProjectEndpoint/agents/$($Agent.Name)/endpoint/protocols/openai/responses?api-version=v1"
    $arguments = @('ai', 'agent', 'invoke', $Agent.Name, $Question,
        '--agent-endpoint', $agentEndpoint, '--protocol', 'responses', '--timeout', '180', '--no-prompt')
    if ($NewConversation) { $arguments += @('--new-session', '--new-conversation') }
    if ($Agent.Version) { $arguments += @('--version', $Agent.Version) }
    if ($DryRun) {
        Write-Host ('azd ' + (($arguments | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }) -join ' '))
        return
    }

    & azd @arguments
    if ($LASTEXITCODE -ne 0) {
        throw "azd invocation failed for $($Agent.Name) (exit $LASTEXITCODE). No retry was attempted."
    }
}

Write-Host "Agent requests: $(4 + $Rounds * $cases.Count * $agents.Count)"
if ($DryRun) {
    Write-Host 'DRY RUN: no cloud requests or delays.'
} else {
    Write-Host 'Paid cloud traffic; no approval responses are sent. Press Ctrl+C to stop new requests.'
}
foreach ($agent in $agents) {
    Write-Host "`nTwo-turn test: $($agent.Name)"
    Invoke-TrafficTurn -Agent $agent -Question $cases[0].query -NewConversation
    Invoke-TrafficTurn -Agent $agent -Question $followup
}
for ($round = 1; $round -le $Rounds; $round++) {
    foreach ($case in $cases) {
        foreach ($agent in $agents) {
            Write-Host "`nRound $round | $($case.id) | $($agent.Name)"
            Invoke-TrafficTurn -Agent $agent -Question $case.query -NewConversation
            if (-not $DryRun -and $IntervalSeconds -gt 0) { Start-Sleep -Seconds $IntervalSeconds }
        }
    }
}
