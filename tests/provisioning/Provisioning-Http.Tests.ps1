BeforeAll {
    . (Join-Path $PSScriptRoot '..\..\labautomation\provisioning-http.ps1')
    function Get-AzAccessToken { param($ResourceUrl) }
}

Describe 'Provisioning stage timing' {
    BeforeEach {
        $script:PreviousTiming = $env:BOOTCAMP_PROVISIONING_TIMING
        $env:BOOTCAMP_PROVISIONING_TIMING = $null
        Mock Write-Information {}
    }

    AfterEach {
        $env:BOOTCAMP_PROVISIONING_TIMING = $script:PreviousTiming
    }

    It 'logs UTC start and elapsed completion by default without changing success-stream results' {
        $expected = @{ id = 'prepared-assets'; value = 'not-for-logging' }
        $actual = @(Invoke-ProvisioningStage 'test.assets' { $expected })
        $actual | Should -HaveCount 1
        [object]::ReferenceEquals($actual[0], $expected) | Should -BeTrue
        Should -Invoke Write-Information -Times 1 -Exactly -ParameterFilter {
            $MessageData -match '^\[timing\] \d{4}-\d\d-\d\dT.*Z stage=test.assets event=start' -and
                $InformationAction -eq 'Continue'
        }
        Should -Invoke Write-Information -Times 1 -Exactly -ParameterFilter {
            $MessageData -match 'stage=test.assets event=complete.*elapsed=\d+\.\ds'
        }
        Should -Invoke Write-Information -Times 0 -ParameterFilter { $MessageData -match 'not-for-logging' }
    }

    It 'can be disabled without suppressing the work or its output' {
        $env:BOOTCAMP_PROVISIONING_TIMING = 'false'
        Invoke-ProvisioningStage 'test.disabled' { 'still-executed' } | Should -Be 'still-executed'
        Should -Invoke Write-Information -Times 0
    }

    It 'logs the failed stage and preserves the original error without logging its contents' {
        { Invoke-ProvisioningStage 'test.failed' { throw 'original-test-error' } } |
            Should -Throw '*original-test-error*'
        Should -Invoke Write-Information -Times 1 -Exactly -ParameterFilter {
            $MessageData -match 'stage=test.failed event=failed.*elapsed='
        }
        Should -Invoke Write-Information -Times 0 -ParameterFilter {
            $MessageData -match 'event=complete|original-test-error'
        }
    }

    It 'includes progress counts and the resource group when available' {
        $ResourceGroupName = 'timing-test-scope'
        Write-ProvisioningTiming 'baseline.indexing' progress -ElapsedSeconds 60.5 -Detail 'documents=10000 next-poll=20s'
        Should -Invoke Write-Information -Times 1 -Exactly -ParameterFilter {
            $MessageData -like '*stage=baseline.indexing event=progress scope=timing-test-scope elapsed=60.5s documents=10000 next-poll=20s'
        }
    }
}

Describe 'Conditional initial blob uploads' {
    BeforeEach {
        $script:Bytes = [Text.Encoding]::UTF8.GetBytes('reviewed content')
        $script:BlobUri = 'https://storage.example/container/article.md'
        $script:BlobHeaders = @{
            'Content-Length' = $script:Bytes.Length
            'Content-MD5' = [Convert]::ToBase64String([Security.Cryptography.MD5]::HashData($script:Bytes))
            'x-ms-meta-sha256' = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($script:Bytes)).ToLowerInvariant()
        }
        $script:BlobMethods = [Collections.Generic.List[string]]::new()
        Mock Invoke-ProvisioningRequest {
            $script:BlobMethods.Add($Method)
            @{ StatusCode = $(if ($Method -eq 'Put') { 201 } else { 200 }); Headers = $script:BlobHeaders }
        }
    }

    It 'uses two requests for a new blob while retaining conditional create and full verification' {
        @(Publish-ProvisioningBlob $script:BlobUri $script:Bytes 'text/plain' -CreateFirst).Count | Should -Be 0
        @($script:BlobMethods) | Should -Be @('Put', 'Head')
        Should -Invoke Invoke-ProvisioningRequest -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'Put' -and $Headers['If-None-Match'] -eq '*' -and
                $Headers['Content-MD5'] -eq $script:BlobHeaders['Content-MD5'] -and 412 -in $AcceptStatus
        }
    }

    It 'uses only a HEAD for a matching blob on the normal rerun path' {
        Publish-ProvisioningBlob $script:BlobUri $script:Bytes 'text/plain'
        @($script:BlobMethods) | Should -Be @('Head')
    }

    It 'reconciles an existing blob after a conditional-create conflict without overwriting it' {
        Mock Invoke-ProvisioningRequest {
            $script:BlobMethods.Add($Method)
            @{ StatusCode = $(if ($Method -eq 'Put') { 412 } else { 200 }); Headers = $script:BlobHeaders }
        }
        Publish-ProvisioningBlob $script:BlobUri $script:Bytes 'text/plain' -CreateFirst
        @($script:BlobMethods) | Should -Be @('Put', 'Head')
    }

    It 'rejects mismatching <Header> after the initial create attempt' -ForEach @(
        @{ Header = 'Content-Length' }
        @{ Header = 'Content-MD5' }
        @{ Header = 'x-ms-meta-sha256' }
    ) {
        $script:BlobHeaders[$Header] = $(if ($Header -eq 'Content-Length') { 999 } else { 'different' })
        { Publish-ProvisioningBlob $script:BlobUri $script:Bytes 'text/plain' -CreateFirst } |
            Should -Throw '*different content*not overwritten*'
        @($script:BlobMethods) | Should -Be @('Put', 'Head')
    }
}

Describe 'Foundry endpoint routing propagation' {
    BeforeEach {
        Mock Get-AzAccessToken { @{ Token = 'test-token' } }
        Mock Start-Sleep {}
        $script:Calls = 0
        $script:Pending = @{
            StatusCode = 404
            Content = '{"error":{"code":"ResourceNotFound","message":"Subdomain does not map to a resource."}}'
        }
        Mock Invoke-WebRequest {
            $script:Calls++
            if ($script:Calls -eq 1) { return $script:Pending }
            @{ StatusCode = 200; Content = '{"id":"dataset-version"}' }
        }
        $script:Request = @{
            Uri = 'https://foundry-example.services.ai.azure.com/api/projects/lab3/datasets/lab03-support-golden-jsonl-v2/versions/1?api-version=v1'
            ResourceUrl = 'https://ai.azure.com/'
        }
    }

    It 'retries an unmapped-subdomain response for <Method>' -ForEach @(
        @{ Method = 'Get'; AcceptStatus = @(404) }
        @{ Method = 'Patch'; AcceptStatus = @() }
        @{ Method = 'Post'; AcceptStatus = @() }
    ) {
        $response = Invoke-ProvisioningRequest @script:Request -Method $Method -AcceptStatus $AcceptStatus
        $response.StatusCode | Should -Be 200
        Should -Invoke Invoke-WebRequest -Times 2 -Exactly
        Should -Invoke Start-Sleep -Times 1 -Exactly
    }

    It 'retries a newly created project that the endpoint does not know yet for <Method>' -ForEach @(
        @{ Method = 'Get'; AcceptStatus = @(404) }
        @{ Method = 'Patch'; AcceptStatus = @() }
    ) {
        $script:Pending.Content = '{"error":{"code":"NotFound","message":"Project not found"}}'
        $response = Invoke-ProvisioningRequest @script:Request -Method $Method -AcceptStatus $AcceptStatus
        $response.StatusCode | Should -Be 200
        Should -Invoke Invoke-WebRequest -Times 2 -Exactly
    }

    It 'never treats a permanently unmapped subdomain as an absent dataset' {
        Mock Invoke-WebRequest { $script:Pending }
        { Invoke-ProvisioningRequest @script:Request -Method Get -AcceptStatus 404 } |
            Should -Throw '*HTTP 404*Subdomain does not map to a resource*'
        Should -Invoke Invoke-WebRequest -Times 61 -Exactly
        Should -Invoke Start-Sleep -Times 60 -Exactly
    }

    It 'preserves normal dataset-not-found handling without retrying' {
        $script:Pending.Content = '{"error":{"code":"ResourceNotFound","message":"Dataset version was not found."}}'
        (Invoke-ProvisioningRequest @script:Request -Method Get -AcceptStatus 404).StatusCode | Should -Be 404
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
        Should -Invoke Start-Sleep -Times 0
    }

    It 'does not replay ambiguous server-side failures for dataset writes' {
        $script:Pending.StatusCode = 500
        { Invoke-ProvisioningRequest @script:Request -Method Patch } | Should -Throw '*HTTP 500*'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
    }

    It 'does not classify a non-Foundry 404 as Foundry routing propagation' {
        $script:Request.Uri = 'https://storage.example/dataset'
        (Invoke-ProvisioningRequest @script:Request -Method Get -AcceptStatus 404).StatusCode | Should -Be 404
        Should -Invoke Start-Sleep -Times 0
    }

    It 'still reports other dataset write 404s immediately' {
        $script:Pending.Content = '{"error":{"code":"ResourceNotFound","message":"Storage connection was not found."}}'
        { Invoke-ProvisioningRequest @script:Request -Method Patch } | Should -Throw '*HTTP 404*Storage connection*'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
    }

    It 'does not retry or wait on best-effort HTTP <Status> responses' -ForEach @(
        @{ Status = 404 }
        @{ Status = 403 }
        @{ Status = 429 }
        @{ Status = 500 }
    ) {
        $script:Pending.StatusCode = $Status
        { Invoke-ProvisioningRequest @script:Request -Method Get -NoRetry } | Should -Throw "*HTTP $Status*"
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $TimeoutSec -eq 15 }
        Should -Invoke Start-Sleep -Times 0
    }

    It 'does not retry a best-effort transport failure' {
        Mock Invoke-WebRequest { throw [System.Net.Http.HttpRequestException]::new('Connection failed') }
        { Invoke-ProvisioningRequest @script:Request -Method Get -NoRetry } | Should -Throw '*Connection failed*'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
        Should -Invoke Start-Sleep -Times 0
    }
}

Describe 'Provisioning HTTP pooling and bounded retries' {
    BeforeEach {
        Mock Get-AzAccessToken { @{ Token = 'test-token' } }
        Mock Start-Sleep { $script:LastWait = $Milliseconds; $script:Elapsed += $Milliseconds / 1000 }
        Mock Get-ProvisioningElapsedSeconds { $script:Elapsed }
        Mock Get-Random { 1000 }
        Mock Write-Warning {}
        $script:Elapsed = 0
        $script:Sessions = [Collections.Generic.List[object]]::new()
        $script:Calls = 0
        $script:Pending = @{
            StatusCode = 503; Content = 'temporary failure'
            Headers = @{ 'apim-request-id' = 'request-123' }
        }
        $script:Request = @{ Uri = 'https://foundry.example/api/projects/lab3/files'; ResourceUrl = 'https://ai.azure.com/' }
        Mock Invoke-WebRequest {
            $script:Sessions.Add($WebSession)
            $script:Calls++
            if ($script:Calls -eq 1) { return $script:Pending }
            @{ StatusCode = 200; Content = 'ok'; Headers = @{} }
        }
    }

    It 'reuses a session across requests, retries and repeated helper loads' {
        $null = Invoke-ProvisioningRequest @script:Request -Method Get
        . (Join-Path $PSScriptRoot '..\..\labautomation\provisioning-http.ps1')
        $null = Invoke-ProvisioningRequest @script:Request -Method Head
        $script:Sessions | Should -HaveCount 3
        [object]::ReferenceEquals($script:Sessions[0], $script:Sessions[1]) | Should -BeTrue
        [object]::ReferenceEquals($script:Sessions[0], $script:Sessions[2]) | Should -BeTrue
    }

    It 'isolates pools by scheme, host, port and token audience, not URL path' {
        $first = Get-ProvisioningSession $script:Request.Uri $script:Request.ResourceUrl
        [object]::ReferenceEquals($first, (Get-ProvisioningSession 'https://foundry.example/another' $script:Request.ResourceUrl)) |
            Should -BeTrue
        foreach ($uri in @('http://foundry.example/files', 'https://other.example/files', 'https://foundry.example:444/files')) {
            [object]::ReferenceEquals($first, (Get-ProvisioningSession $uri $script:Request.ResourceUrl)) | Should -BeFalse
        }
        [object]::ReferenceEquals($first, (Get-ProvisioningSession $script:Request.Uri 'https://storage.azure.com/')) |
            Should -BeFalse
    }

    It 'backs off exponentially with bounded jitter and a 60-second client cap' {
        $upper = @(1..8 | ForEach-Object { Get-ProvisioningRetryDelay $_ $null })
        $upper -join ',' | Should -Be '2,4,8,16,32,60,60,60'
        Mock Get-Random { 500 }
        $lower = @(1..8 | ForEach-Object { Get-ProvisioningRetryDelay $_ $null })
        $lower -join ',' | Should -Be '1,2,4,8,16,30,30,30'
    }

    It 'honors server minimum delays for <Header>' -ForEach @(
        @{ Header = 'Retry-After'; Value = '90'; ExpectedMilliseconds = 90000 }
        @{ Header = 'retry-after-ms'; Value = '4500'; ExpectedMilliseconds = 4500 }
        @{ Header = 'x-ms-retry-after-ms'; Value = '6500'; ExpectedMilliseconds = 6500 }
    ) {
        $script:Pending.Headers[$Header] = @($Value)
        (Get-ProvisioningRetryDelay 1 $script:Pending) | Should -Be ($ExpectedMilliseconds / 1000)
        $null = Invoke-ProvisioningRequest @script:Request -Method Get
        Should -Invoke Start-Sleep -Times 1 -Exactly
        $script:LastWait | Should -Be $ExpectedMilliseconds
    }

    It 'honors HTTP-date guidance and selects the longest valid server delay' {
        $script:Pending.Headers['Retry-After'] = [DateTimeOffset]::UtcNow.AddSeconds(90).ToString('R')
        $delay = Get-ProvisioningRetryDelay 1 $script:Pending
        $delay | Should -BeGreaterThan 88
        $delay | Should -BeLessOrEqual 90
        $script:Pending.Headers['x-ms-retry-after-ms'] = '95000'
        Get-ProvisioningRetryDelay 1 $script:Pending | Should -Be 95
    }

    It 'ignores malformed, negative or nonfinite retry guidance' {
        $script:Pending.Headers['Retry-After'] = 'invalid'
        $script:Pending.Headers['retry-after-ms'] = '-10'
        $script:Pending.Headers['x-ms-retry-after-ms'] = 'Infinity'
        Get-ProvisioningRetryDelay 1 $script:Pending | Should -Be 2
    }

    It 'stops retries by elapsed time instead of spending 61 request timeouts' {
        Mock Invoke-WebRequest { $script:Calls++; $script:Pending }
        { Invoke-ProvisioningRequest @script:Request -Method Get -RetryTimeoutSec 10 } |
            Should -Throw '*10s deadline*HTTP 503*'
        $script:Calls | Should -Be 3
        $script:Elapsed | Should -Be 6
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
            $TimeoutSec -eq 4 -and $OperationTimeoutSeconds -eq 4 -and $MaximumRetryCount -eq 0
        }
    }

    It 'does not truncate server guidance or send another request past the deadline' {
        $script:Pending.Headers['Retry-After'] = '120'
        { Invoke-ProvisioningRequest @script:Request -Method Get -RetryTimeoutSec 60 } |
            Should -Throw '*60s deadline*HTTP 503*'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
        Should -Invoke Start-Sleep -Times 0
    }

    It 'checks the deadline again after a delayed wakeup' {
        Mock Start-Sleep { $script:Elapsed = 601 }
        { Invoke-ProvisioningRequest @script:Request -Method Get } | Should -Throw '*exceeded*600s*HTTP 503*'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
    }

    It 'does not send a request if authentication consumed the remaining budget' {
        Mock Get-AzAccessToken { $script:Elapsed = 600; @{ Token = 'test-token' } }
        { Invoke-ProvisioningRequest @script:Request -Method Get } | Should -Throw '*deadline during authentication*'
        Should -Invoke Invoke-WebRequest -Times 0
    }

    It 'logs the first and every fifth failure without query credentials, bearer tokens or response bodies' {
        $script:Request.Uri += '?sig=secret-query'
        Mock Invoke-WebRequest { $script:Pending }
        { Invoke-ProvisioningRequest @script:Request -Method Get -RetryTimeoutSec 100 } | Should -Throw
        Should -Invoke Write-Warning -Times 2 -Exactly
        Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter {
            $Message -like '*attempt 1*HTTP 503*apim-request-id=request-123*elapsed=*retry in*deadline=100s*'
        }
        Should -Invoke Write-Warning -Times 0 -ParameterFilter {
            $Message -match 'secret-query|test-token|temporary failure'
        }
    }

    It 'does not replay ambiguous HTTP <Status> for <Method>' -ForEach @(
        @{ Method = 'Post'; Status = 500 }
        @{ Method = 'Post'; Status = 503 }
        @{ Method = 'Patch'; Status = 500 }
        @{ Method = 'Patch'; Status = 503 }
    ) {
        $script:Pending.StatusCode = $Status
        { Invoke-ProvisioningRequest @script:Request -Method $Method } | Should -Throw "*HTTP $Status*"
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
        Should -Invoke Start-Sleep -Times 0
    }

    It 'does not replay ambiguous transport errors for <Method>' -ForEach @(
        @{ Method = 'Post' }
        @{ Method = 'Patch' }
    ) {
        Mock Invoke-WebRequest { throw [Net.Http.HttpRequestException]::new('Connection failed') }
        { Invoke-ProvisioningRequest @script:Request -Method $Method } | Should -Throw '*Connection failed*'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
    }

    It 'retries rejected HTTP <Status> for <Method>' -ForEach @(
        @{ Method = 'Post'; Status = 429 }
        @{ Method = 'Patch'; Status = 429 }
        @{ Method = 'Post'; Status = 403 }
        @{ Method = 'Patch'; Status = 403 }
    ) {
        $script:Pending.StatusCode = $Status
        (Invoke-ProvisioningRequest @script:Request -Method $Method).StatusCode | Should -Be 200
        Should -Invoke Invoke-WebRequest -Times 2 -Exactly
    }

    It 'retries safe transport failures using the same pool' {
        Mock Invoke-WebRequest {
            $script:Sessions.Add($WebSession)
            $script:Calls++
            if ($script:Calls -eq 1) { throw [Net.Http.HttpRequestException]::new('Connection reset') }
            @{ StatusCode = 200; Content = 'ok' }
        }
        (Invoke-ProvisioningRequest @script:Request -Method Get).StatusCode | Should -Be 200
        [object]::ReferenceEquals($script:Sessions[0], $script:Sessions[1]) | Should -BeTrue
    }
}
