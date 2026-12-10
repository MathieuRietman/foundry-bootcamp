BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\labautomation\lab5\KnowledgeDeployment.psm1') -Force
}

Describe 'Lab 5 knowledge HTTP pooling and conditional writes' {
    BeforeEach {
        $script:Config = @{
            AZURE_KNOWLEDGE_STORAGE_ENDPOINT = 'https://knowledge.blob.core.windows.net/'
            PROVISIONING_HTTP_SESSIONS = @{}
        }
        $script:Document = @{ container = 'kb'; name = 'article.md' }
        Mock Get-ProvisioningToken -ModuleName KnowledgeDeployment { 'test-token' }
        Mock Start-Sleep -ModuleName KnowledgeDeployment {}
        Mock Invoke-WebRequest -ModuleName KnowledgeDeployment {
            @{ StatusCode = 200; Content = ''; Headers = @{} }
        }
    }

    AfterEach {
        foreach ($session in $script:Config.PROVISIONING_HTTP_SESSIONS.Values) { $session.Dispose() }
    }

    It 'shares the job pool, preserves Storage API version and does not leak conditional headers' {
        $headers = @{ 'If-Match' = 'reviewed-etag'; 'x-ms-version' = '2023-11-03' }
        $bytes = [Text.Encoding]::UTF8.GetBytes('reviewed document')
        $null = Invoke-KnowledgeBlob $script:Config PUT $script:Document $headers $bytes
        $session = @($script:Config.PROVISIONING_HTTP_SESSIONS.Values)[0]
        $null = Invoke-KnowledgeBlob $script:Config GET $script:Document @{}
        $script:Config.PROVISIONING_HTTP_SESSIONS.Count | Should -Be 1
        $headers.ContainsKey('Authorization') | Should -BeFalse
        Should -Invoke Invoke-WebRequest -ModuleName KnowledgeDeployment -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'PUT' -and [object]::ReferenceEquals($WebSession, $session) -and
                $Headers['If-Match'] -eq 'reviewed-etag' -and $Headers['x-ms-version'] -eq '2023-11-03' -and
                [Text.Encoding]::UTF8.GetString($Body) -eq 'reviewed document'
        }
        Should -Invoke Invoke-WebRequest -ModuleName KnowledgeDeployment -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'GET' -and [object]::ReferenceEquals($WebSession, $session) -and
                -not $Headers.ContainsKey('If-Match')
        }
    }

    It 'returns missing documents only when explicitly allowed' {
        Mock Invoke-WebRequest -ModuleName KnowledgeDeployment { @{ StatusCode = 404; Content = ''; Headers = @{} } }
        Invoke-KnowledgeBlob $script:Config HEAD $script:Document @{} -AllowMissing | Should -BeNullOrEmpty
        { Invoke-KnowledgeBlob $script:Config HEAD $script:Document @{} } | Should -Throw '*HTTP 404*'
    }

    It 'does not reuse a previous job connection when the caller supplies a new registry' {
        $null = Invoke-KnowledgeBlob $script:Config GET $script:Document @{}
        $first = @($script:Config.PROVISIONING_HTTP_SESSIONS.Values)[0]
        $nextJob = $script:Config.Clone()
        $nextJob.PROVISIONING_HTTP_SESSIONS = @{}
        try {
            $null = Invoke-KnowledgeBlob $nextJob GET $script:Document @{}
            $second = @($nextJob.PROVISIONING_HTTP_SESSIONS.Values)[0]
            [object]::ReferenceEquals($first, $second) | Should -BeFalse
        } finally {
            foreach ($session in $nextJob.PROVISIONING_HTTP_SESSIONS.Values) { $session.Dispose() }
        }
    }

    It 'fails a conditional-write conflict immediately instead of overwriting newer content' {
        Mock Invoke-WebRequest -ModuleName KnowledgeDeployment {
            @{ StatusCode = 412; Content = ''; Headers = @{} }
        } -ParameterFilter { $Headers.ContainsKey('If-Match') }
        { Invoke-KnowledgeBlob $script:Config PUT $script:Document @{ 'If-Match' = 'old-etag' } ([byte[]](1, 2)) } |
            Should -Throw '*HTTP 412*'
        Should -Invoke Invoke-WebRequest -ModuleName KnowledgeDeployment -Times 1 -Exactly
        Should -Invoke Start-Sleep -ModuleName KnowledgeDeployment -Times 0
    }

    It 'logs and retries transient <Method> failures through the shared policy' -ForEach @(
        @{ Method = 'GET' }
        @{ Method = 'PUT' }
    ) {
        $script:Attempts = 0
        Mock Invoke-WebRequest -ModuleName KnowledgeDeployment {
            $script:Attempts++
            @{ StatusCode = $(if ($script:Attempts -eq 1) { 503 } else { 200 }); Content = ''; Headers = @{} }
        }
        Mock Write-Warning -ModuleName KnowledgeDeployment {}
        $null = Invoke-KnowledgeBlob $script:Config $Method $script:Document @{ 'If-Match' = 'reviewed-etag' }
        Should -Invoke Invoke-WebRequest -ModuleName KnowledgeDeployment -Times 2 -Exactly
        Should -Invoke Invoke-WebRequest -ModuleName KnowledgeDeployment -Times 2 -Exactly -ParameterFilter {
            $Headers['If-Match'] -eq 'reviewed-etag'
        }
        Should -Invoke Start-Sleep -ModuleName KnowledgeDeployment -Times 1 -Exactly
        Should -Invoke Write-Warning -ModuleName KnowledgeDeployment -Times 1 -Exactly -ParameterFilter {
            $Message -like '*attempt 1 failed*HTTP 503*deadline=300s*'
        }
    }
}
