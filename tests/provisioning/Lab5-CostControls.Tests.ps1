BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\labautomation\lab5\Lab5Deployment.psm1') -Force
    function Get-AzContext {}
}

Describe 'Bootcamp project cost controls' {
    BeforeEach {
        $script:Primary = '/subscriptions/sub/resourceGroups/lab/providers/Microsoft.CognitiveServices/accounts/primary'
        $script:Secondary = '/subscriptions/sub/resourceGroups/lab/providers/Microsoft.CognitiveServices/accounts/secondary'
        $global:CostControlTestState = @{}
        Mock Get-AzContext -ModuleName Lab5Deployment { @{ Subscription = @{ Id = 'sub' } } }
        Mock Invoke-LabRequest -ModuleName Lab5Deployment {
            if ($Method -eq 'PUT') {
                $global:CostControlTestState[$Uri] = $Definition | ConvertTo-Json -Depth 20 |
                    ConvertFrom-Json -AsHashtable
            }
            $global:CostControlTestState[$Uri]
        }
    }

    AfterEach { Remove-Variable CostControlTestState -Scope Global }

    It 'creates one account-level block per account with a separate USD15 monthly budget for each project' {
        Sync-LabCostControls -ProjectResourceId @("$script:Primary/projects/bootcamp",
            "$script:Primary/projects/lab5", "$script:Secondary/projects/bootcamp")
        $global:CostControlTestState.Count | Should -Be 2
        foreach ($uri in $global:CostControlTestState.Keys) {
            $uri | Should -Match '/accounts/[^/]+/costControls/bootcamp-project-monthly-15usd\?api-version=2026-11-15-preview$'
            $properties = $global:CostControlTestState[$uri].properties
            $properties.category | Should -Be 'Cost'
            $properties.amount | Should -Be 15
            $properties.timeGrain | Should -Be 'Monthly'
            $properties.grouping.Count | Should -Be 1
            $properties.grouping[0].name | Should -Be 'project'
            $properties.grouping[0].type | Should -Be 'AdditionalInfoKey'
            $properties.ContainsKey('filter') | Should -BeFalse
            $properties.timePeriod.endDate | Should -Be '2027-12-03T00:00:00Z'
            $block = $properties.providerProperties.actions.Block_GreaterThanOrEqualTo_100_Percent
            $block.type | Should -Be 'Block'
            $block.operator | Should -Be 'GreaterThanOrEqualTo'
            $block.threshold | Should -Be 100
            $block.thresholdType | Should -Be 'Percentage'
        }
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 2 -Exactly -ParameterFilter {
            $Method -eq 'PUT' -and $Headers['If-None-Match'] -eq '*'
        }
    }

    It 'preserves existing dates and makes no writes on an unchanged rerun' {
        Sync-LabCostControls -ProjectResourceId "$script:Primary/projects/lab5"
        $saved = @($global:CostControlTestState.Values)[0]
        $oldStart = [datetime]::UtcNow.Date.AddDays(-10).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $saved.properties.timePeriod.startDate = $oldStart
        $saved.properties.timePeriod.endDate = '2028-01-01T00:00:00.0000000+00:00'
        Sync-LabCostControls -ProjectResourceId "$script:Primary/projects/lab5"
        $saved.properties.timePeriod.startDate | Should -Be $oldStart
        $saved.properties.timePeriod.endDate | Should -Be '2028-01-01T00:00:00Z'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter { $Method -eq 'PUT' }
    }

    It 'restores an unfiltered block without resetting the original start date' {
        Sync-LabCostControls -ProjectResourceId "$script:Primary/projects/lab5"
        $saved = @($global:CostControlTestState.Values)[0]
        $oldStart = [datetime]::UtcNow.Date.AddDays(-10).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $saved.properties.timePeriod.startDate = $oldStart
        $saved.properties.amount = 50
        $saved.properties.filter = @{ additionalInfo = @{ name = 'project'; operator = 'In'; values = @('lab5') } }
        $saved.properties.providerProperties.actions = @{}
        Sync-LabCostControls -ProjectResourceId "$script:Primary/projects/lab5"
        $restored = @($global:CostControlTestState.Values)[0].properties
        $restored.timePeriod.startDate | Should -Be $oldStart
        $restored.amount | Should -Be 15
        $restored.ContainsKey('filter') | Should -BeFalse
        $restored.providerProperties.actions.Block_GreaterThanOrEqualTo_100_Percent.type | Should -Be 'Block'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'PUT' -and $Headers.Count -eq 0
        }
    }

    It 'extends the end date only when explicitly requested' {
        Sync-LabCostControls -ProjectResourceId "$script:Primary/projects/lab5"
        Sync-LabCostControls -ProjectResourceId "$script:Primary/projects/lab5" -EndDate '2028-01-01T00:00:00Z'
        @($global:CostControlTestState.Values)[0].properties.timePeriod.endDate | Should -Be '2028-01-01T00:00:00Z'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 2 -Exactly -ParameterFilter { $Method -eq 'PUT' }
    }

    It 'rejects a mixed-subscription target before changing either account' {
        { Sync-LabCostControls -ProjectResourceId @("$script:Primary/projects/lab5",
            '/subscriptions/other/resourceGroups/lab/providers/Microsoft.CognitiveServices/accounts/foreign/projects/lab5') } |
            Should -Throw '*target subscription*'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 0
    }

    It 'rejects an expired end date before contacting ARM' {
        { Sync-LabCostControls -ProjectResourceId "$script:Primary/projects/lab5" -EndDate ([datetimeoffset]::UtcNow.AddDays(-1)) } |
            Should -Throw '*end date must be in the future*'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 0
    }

    It 'does not silently reset the counter of a different reset period' {
        Sync-LabCostControls -ProjectResourceId "$script:Primary/projects/lab5"
        @($global:CostControlTestState.Values)[0].properties.timeGrain = 'Daily'
        { Sync-LabCostControls -ProjectResourceId "$script:Primary/projects/lab5" } |
            Should -Throw '*different budget type or reset period*'
        Should -Invoke Invoke-LabRequest -ModuleName Lab5Deployment -Times 1 -Exactly -ParameterFilter { $Method -eq 'PUT' }
    }

    It 'fails when ARM rejects the control' {
        Mock Invoke-LabRequest -ModuleName Lab5Deployment { throw 'ARM rejected the block' } -ParameterFilter { $Method -eq 'PUT' }
        { Sync-LabCostControls -ProjectResourceId "$script:Primary/projects/lab5" } | Should -Throw '*ARM rejected the block*'
    }

    It 'fails when readback does not contain the saved block' {
        Mock Invoke-LabRequest -ModuleName Lab5Deployment {}
        { Sync-LabCostControls -ProjectResourceId "$script:Primary/projects/lab5" } | Should -Throw '*readback differs*'
    }
}
