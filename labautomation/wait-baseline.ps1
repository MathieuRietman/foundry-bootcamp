param(
    [Parameter(Mandatory = $true)]
    [string]$SearchEndpoint,
    [Parameter(Mandatory = $true)]
    [bool]$IndexerCreated,
    [Parameter(Mandatory = $true)]
    [Diagnostics.Stopwatch]$IndexingTimer
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'provisioning-http.ps1')

$searchAudience = 'https://search.azure.com/'
$searchApiVersion = '2026-10-01'
$indexName = 'bootcamp-baseline-v1'
$indexerName = 'bootcamp-baseline-v1-indexer'
$countUri = "$SearchEndpoint/indexes('$indexName')/docs/`$count?api-version=$searchApiVersion"
$statusUri = "$SearchEndpoint/indexers('$indexerName')/search.status?api-version=$searchApiVersion"
$runUri = "$SearchEndpoint/indexers('$indexerName')/search.run?api-version=$searchApiVersion"
$queryUri = "$SearchEndpoint/indexes('$indexName')/docs/search.post.search?api-version=$searchApiVersion"
$query = @{
    search = 'password'
    searchFields = 'initial_message'
    filter = "ticket_id eq 'TCKT_000001'"
    select = 'ticket_id,initial_message'
    top = 1
}
$queryBody = [Text.Encoding]::UTF8.GetBytes(($query | ConvertTo-Json -Compress))
$resetUri = "$SearchEndpoint/indexers('$indexerName')/search.reset?api-version=$searchApiVersion"
$repairResetRequested = $false
$repairRunStarted = $false
$repairPriorStart = ''
$repairIncompletePolls = 0
$lastFailure = $null
$failureRetries = 0
$lastStatus = 'not started'
$lastCount = 0
$lastDiagnostic = 'No indexer result has been reported.'
for ($poll = 0; $poll -lt 180; $poll++) {
    $statusResponse = Invoke-ProvisioningRequest -Uri $statusUri -Method Get -ResourceUrl $searchAudience
    $status = $statusResponse.Content | ConvertFrom-Json -AsHashtable
    if ($status.status -eq 'error') {
        throw "Baseline indexer is in an error state: $($statusResponse.Content)"
    }
    $lastResult = $status.lastResult
    if ($null -ne $lastResult) {
        $lastStatus = $lastResult.status
        $lastDiagnostic = $statusResponse.Content
        if ($lastResult.status -eq 'success') {
            if (-not $lastResult.ContainsKey('itemsFailed') -or $lastResult.itemsFailed -ne 0) {
                throw "Baseline indexer completed with failures: $($statusResponse.Content)"
            }
            $countResponse = Invoke-ProvisioningRequest -Uri $countUri -Method Get -ResourceUrl $searchAudience
            if (-not [long]::TryParse($countResponse.Content, [ref]$lastCount)) {
                throw 'Baseline Search returned an invalid document count.'
            }
            if ($lastCount -ge 100000) {
                $queryResponse = Invoke-ProvisioningRequest -Uri $queryUri -Method Post -ResourceUrl $searchAudience `
                    -Body $queryBody -ContentType 'application/json'
                $found = $queryResponse.Content | ConvertFrom-Json -AsHashtable
                if (@($found.value).Count -eq 1 -and $found.value[0].ticket_id -eq 'TCKT_000001' -and
                    $found.value[0].initial_message -like '*password is incorrect*') {
                    Write-ProvisioningTiming 'baseline.indexing' complete -ElapsedSeconds $IndexingTimer.Elapsed.TotalSeconds `
                        -Detail "documents=$lastCount query-check=passed"
                    return $indexName
                }
            } elseif (-not $IndexerCreated) {
                # Blob change tracking skips unchanged shards, so an incomplete index needs a reset to refill.
                # Documents are keyed by ticket_id and merged, so a full re-read cannot duplicate tickets.
                if (-not $repairRunStarted) {
                    if (-not $repairResetRequested) {
                        $null = Invoke-ProvisioningRequest -Uri $resetUri -Method Post -ResourceUrl $searchAudience
                        $repairResetRequested = $true
                        $repairPriorStart = [string]$lastResult['startTime']
                    }
                    $runResponse = Invoke-ProvisioningRequest -Uri $runUri -Method Post -ResourceUrl $searchAudience -AcceptStatus 409
                    $repairRunStarted = $runResponse.StatusCode -ne 409
                } elseif ([string]$lastResult['startTime'] -ne $repairPriorStart) {
                    # Allow brief document-count lag before declaring the completed repair incomplete.
                    $repairIncompletePolls++
                    if ($repairIncompletePolls -ge 3) {
                        throw "Baseline index repair completed, but '$indexName' contains $lastCount of 100000 documents. No credentials were published; an organizer must investigate the index and the dataset-v1 shards."
                    }
                }
            }
        } elseif ($lastResult.status -eq 'transientFailure') {
            $fingerprint = "$($lastResult['startTime'])|$($lastResult['errorMessage'])"
            if ($fingerprint -ne $lastFailure) {
                if ($failureRetries -ge 6) {
                    throw "Baseline indexer repeatedly failed: $($statusResponse.Content)"
                }
                $lastFailure = $fingerprint
                $failureRetries++
                Start-Sleep -Seconds 30
                $null = Invoke-ProvisioningRequest -Uri $runUri -Method Post -ResourceUrl $searchAudience -AcceptStatus 409
            }
        }
    }
    if ($poll % 3 -eq 0) {
        $processed = if ($null -ne $lastResult) { $lastResult['itemsProcessed'] } else { 'unknown' }
        Write-ProvisioningTiming 'baseline.indexing' progress -ElapsedSeconds $IndexingTimer.Elapsed.TotalSeconds `
            -Detail "poll=$($poll + 1) status=$lastStatus items-processed=$processed last-verified-documents=$lastCount next-poll=20s"
    }
    Start-Sleep -Seconds 20
}
throw "Baseline indexer did not produce the complete queryable dataset within one hour of readiness polling (status: $lastStatus; documents: $lastCount). Last result: $lastDiagnostic"
