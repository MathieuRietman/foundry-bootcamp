param(
    [Parameter(Mandatory = $true)][string[]]$ProjectResourceId,
    [datetimeoffset]$EndDate = '2027-12-03T00:00:00Z'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Lab5Deployment.psm1')
Sync-LabCostControls @PSBoundParameters
