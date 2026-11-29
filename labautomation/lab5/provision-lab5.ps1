param(
    [Parameter(Mandatory = $true)][hashtable]$Outputs,
    [Parameter(Mandatory = $true)][string]$SubscriptionId,
    [Parameter(Mandatory = $true)][string]$ResourceGroupName
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Lab5Deployment.psm1')
Import-Module (Join-Path $PSScriptRoot 'KnowledgeDeployment.psm1')
Import-Module (Join-Path $PSScriptRoot 'McpDeployment.psm1')
. (Join-Path $PSScriptRoot '..\provisioning-http.ps1')

function Get-AgentDefinition([hashtable]$Config, [string]$File) {
    $source = Get-Content -LiteralPath (Join-Path $PSScriptRoot "agents\$File") -Raw |
        ConvertFrom-Json -AsHashtable -Depth 100
    $name = $source.name
    $source.Remove('name')
    $source.Remove('metadata')
    $source.model = $Config.MODEL_DEPLOYMENT_NAME
    $source.rai_config.rai_policy_name = $Config.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID
    foreach ($tool in $source.tools) {
        if ($tool.type -ne 'mcp') { continue }
        if ($tool.server_label -ne 'support-toolbox') { throw 'Unexpected support-agent MCP server.' }
        $tool.server_url = $Config.SUPPORT_TOOLBOX_MCP_ENDPOINT
        $tool.project_connection_id = $Config.SUPPORT_TOOLBOX_CONNECTION_NAME
        if ($tool.ContainsKey('allowed_tools') -and $tool.allowed_tools -is [array]) {
            $tool.allowed_tools = @{ tool_names = $tool.allowed_tools }
        }
    }
    return @{ name = $name; definition = $source }
}

function Assert-SupportGuardrail([hashtable]$Config) {
    $accountId = ($Config.AZURE_AI_PROJECT_RESOURCE_ID -split '/projects/')[0]
    $expectedId = "$accountId/raiPolicies/customer-support-guardrail"
    if ($Config.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID -cne $expectedId) {
        throw 'Lab5 guardrail is outside its Foundry account.'
    }
    $policy = Invoke-LabRequest $Config GET "https://management.azure.com$expectedId`?api-version=2026-09-01"
    if (-not $policy -or $policy.tags['bootcamp-component'] -ne 'lab5-guardrail' -or
        $policy.properties.mode -ne 'Blocking' -or $policy.properties.basePolicyName -ne 'Microsoft.DefaultV2') {
        throw 'The owned, synchronous lab5 PII guardrail is missing or differs.'
    }
    $names = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'pii-filter-names.json') -Raw | ConvertFrom-Json
    foreach ($name in $names) {
        $filters = @($policy.properties.contentFilters | Where-Object {
            $_.name -ceq $name -and $_.source -eq 'Completion' -and $_.enabled -and $_.blocking
        })
        if ($filters.Count -ne 1) { throw "Lab5 PII output control '$name' is not enabled and blocking." }
    }
}

function Get-LabVersions([hashtable]$Config, [string]$Kind, [string]$Name) {
    $after = ''
    do {
        $uri = "$($Config.AZURE_AI_PROJECT_ENDPOINT)/$Kind/$Name/versions?api-version=v1&limit=100"
        if ($after) { $uri += "&after=$([uri]::EscapeDataString($after))" }
        $page = Invoke-LabRequest $Config GET $uri -Headers @{ 'Foundry-Features' = 'MicrosoftCopilot=V1Preview' } -AllowMissing
        if (-not $page) { return }
        foreach ($version in $page.data) { $version }
        if (-not $page.has_more) { return }
        if (-not $page.data.Count -or $page.data[-1].id -eq $after) { throw 'Agent version listing did not advance.' }
        $after = $page.data[-1].id
    } while ($true)
}

function Get-AgentVersions([hashtable]$Config, [string]$Name) {
    Get-LabVersions $Config 'agents' $Name
}

function Get-SupportToolboxDefinition([hashtable]$Config) {
    $definition = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'support-toolbox.json') -Raw |
        ConvertFrom-Json -AsHashtable -Depth 100
    $endpoints = @{
        'knowledge-base' = $Config.KNOWLEDGE_BASE_MCP_ENDPOINT
        'support-calls' = $Config.SUPPORT_CALLS_MCP_ENDPOINT
        'bootcamp-date-time' = $Config.DATE_TIME_MCP_ENDPOINT
    }
    foreach ($tool in $definition.tools) { $tool.server_url = $endpoints[$tool.server_label] }
    return $definition
}

function Sync-SupportToolbox([hashtable]$Config) {
    $name = 'support-toolbox'
    $base = "$($Config.AZURE_AI_PROJECT_ENDPOINT)/toolboxes/$name"
    $desired = Get-SupportToolboxDefinition $Config
    $versions = @(Get-LabVersions $Config 'toolboxes' $name)
    $matching = $null
    foreach ($version in $versions) {
        if (-not $version.ContainsKey('metadata') -or
            $version.metadata['bootcamp'] -ne 'foundry-bootcamp-lab5') {
            throw 'Existing support-toolbox is not owned by lab5.'
        }
        $actual = $version.Clone()
        $actual.tools = @($actual.tools | Sort-Object server_label)
        $expected = $desired.Clone()
        $expected.tools = @($expected.tools | Sort-Object server_label)
        if (Test-LabContains $actual $expected) { $matching = $version }
    }
    if (-not $matching) {
        $matching = Invoke-LabRequest $Config POST "$base/versions?api-version=v1" $desired
    }
    if (-not $matching -or [string]$matching.version -notmatch '^[1-9][0-9]*$' -or
        -not (Test-LabContains $matching.metadata $desired.metadata)) {
        throw 'Toolbox publication did not return an owned version.'
    }
    $saved = Invoke-LabRequest $Config GET "$base/versions/$($matching.version)?api-version=v1"
    $actual = $saved.Clone()
    $actual.tools = @($actual.tools | Sort-Object server_label)
    $expected = $desired.Clone()
    $expected.tools = @($expected.tools | Sort-Object server_label)
    if (-not (Test-LabContains $actual $expected)) { throw 'Published toolbox configuration differs.' }
    $current = Invoke-LabRequest $Config GET "$base`?api-version=v1"
    if ([string]$current.default_version -ne [string]$matching.version) {
        $oldUserAgent = $env:AZURE_DEV_USER_AGENT
        try {
            $env:AZURE_DEV_USER_AGENT = 'microsoft_foundry_skill'
            $null = Invoke-LabCli azd @('ai', 'toolbox', 'publish', $name, [string]$matching.version,
                '--project-endpoint', $Config.AZURE_AI_PROJECT_ENDPOINT, '--no-prompt')
        } finally { $env:AZURE_DEV_USER_AGENT = $oldUserAgent }
    }
    $endpoint = "$base/versions/$($matching.version)/mcp?api-version=v1"
    $connectionName = "$name-v$($matching.version)"
    $url = "https://management.azure.com$($Config.AZURE_AI_PROJECT_RESOURCE_ID)/connections/$connectionName`?api-version=2025-10-01-preview"
    $properties = @{
        category = 'RemoteTool'; authType = 'UserEntraToken'; audience = 'https://ai.azure.com'
        target = $endpoint; isSharedToAll = $false
        metadata = @{ type = 'toolbox_MCP'; toolboxName = $name; toolboxVersion = [string]$matching.version
            bootcamp = 'foundry-bootcamp-lab5' }
    }
    $connection = Invoke-LabRequest $Config GET $url -AllowMissing
    if ($connection -and -not (Test-LabContains $connection.properties $properties)) {
        throw 'Existing toolbox connection differs; it was not overwritten.'
    }
    if (-not $connection) { $null = Invoke-LabRequest $Config PUT $url @{ properties = $properties } }
    $Config.SUPPORT_TOOLBOX_NAME = $name
    $Config.SUPPORT_TOOLBOX_VERSION = [string]$matching.version
    $Config.SUPPORT_TOOLBOX_MCP_ENDPOINT = $endpoint
    $Config.SUPPORT_TOOLBOX_CONNECTION_NAME = $connectionName
}

function Test-AgentDefinition([hashtable]$Actual, [hashtable]$Expected) {
    $actualDefinition = $Actual.Clone()
    $expectedDefinition = $Expected.Clone()
    foreach ($definition in @($actualDefinition, $expectedDefinition)) {
        if ($definition.ContainsKey('skills')) {
            $definition.skills = @($definition.skills | Sort-Object { $_.name }, { $_.version })
        }
    }
    return Test-LabContains $actualDefinition $expectedDefinition
}

function Find-AgentVersion([hashtable]$Config, [hashtable]$Agent) {
    $versions = @(Get-AgentVersions $Config $Agent.name)
    foreach ($version in $versions) {
        if (-not $version.ContainsKey('metadata') -or -not $version.metadata -or
            $version.metadata['bootcamp'] -ne 'foundry-bootcamp-lab5') {
            throw "Existing agent '$($Agent.name)' is not owned by lab5."
        }
        if (Test-AgentDefinition $version.definition $Agent.definition) { return $version }
    }
    return $null
}

function Sync-Skills([hashtable]$Config) {
    foreach ($name in @('servicedesk-triage', 'servicedesk-policy', 'servicedesk-export-calculation')) {
        $args = @('ai', 'skill', 'show', $name, '--project-endpoint', $Config.AZURE_AI_PROJECT_ENDPOINT, '--output', 'json')
        $existing = Invoke-LabCli azd $args -AllowNotFound
        if (-not $existing) {
            $null = Invoke-LabCli azd @('ai', 'skill', 'create', $name, '--file',
                (Join-Path $PSScriptRoot "skills\$name"), '--project-endpoint',
                $Config.AZURE_AI_PROJECT_ENDPOINT, '--no-prompt')
            $existing = Invoke-LabCli azd $args
        }
        $skill = $existing | ConvertFrom-Json -AsHashtable -Depth 100
        if ([string]$skill.default_version -ne '1') {
            throw "Skill '$name' default version differs from the explicitly pinned version 1."
        }
        if (-not $Config['VERIFY_LAB5']) { continue }
        $download = Join-Path $Config.Lab5AssetRoot "skills\$name"
        $null = Invoke-LabCli azd @('ai', 'skill', 'download', $name, '--version', '1',
            '--output-dir', $download, '--project-endpoint', $Config.AZURE_AI_PROJECT_ENDPOINT, '--no-prompt')
        $expected = Join-Path $PSScriptRoot "skills\$name\SKILL.md"
        $saved = Join-Path $download 'SKILL.md'
        if (-not (Test-Path -LiteralPath $saved -PathType Leaf) -or
            (Get-FileHash -LiteralPath $saved).Hash -ne (Get-FileHash -LiteralPath $expected).Hash) {
            throw "Skill '$name' version 1 differs from the reviewed source; it was not replaced."
        }
    }
}

function Deploy-Copilot([hashtable]$Config) {
    $oldUserAgent = $env:AZURE_DEV_USER_AGENT
    $oldManagedHarness = $env:AZD_ALPHA_ENABLE_AGENTS_MANAGED_HARNESS
    Push-Location $PSScriptRoot
    try {
        $env:AZURE_DEV_USER_AGENT = 'microsoft_foundry_skill'
        $env:AZD_ALPHA_ENABLE_AGENTS_MANAGED_HARNESS = 'true'
        Sync-Skills $Config
        $agent = Get-AgentDefinition $Config 'support-agent-copilot.json'
        $existing = Find-AgentVersion $Config $agent
        if ($existing) { return $existing }
        $environment = 'lab5-' + ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
            [Text.Encoding]::UTF8.GetBytes($Config.AZURE_AI_PROJECT_RESOURCE_ID))).Substring(0, 12).ToLowerInvariant())
        if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot ".azure\$environment\config.json"))) {
            $null = Invoke-LabCli azd @('env', 'new', $environment, '--no-prompt')
        }
        foreach ($entry in @{
            AZURE_TENANT_ID = $Config.AZURE_TENANT_ID
            AZURE_SUBSCRIPTION_ID = $Config.AZURE_SUBSCRIPTION_ID
            AZURE_RESOURCE_GROUP = $Config.AZURE_RESOURCE_GROUP
            AZURE_LOCATION = $Config.AZURE_LOCATION
            AZURE_AI_PROJECT_ENDPOINT = $Config.AZURE_AI_PROJECT_ENDPOINT
            FOUNDRY_PROJECT_ENDPOINT = $Config.AZURE_AI_PROJECT_ENDPOINT
            USE_EXISTING_AI_PROJECT = 'true'
            AZURE_AI_PROJECT_ID = $Config.AZURE_AI_PROJECT_RESOURCE_ID
            AZURE_AI_PROJECT_RESOURCE_ID = $Config.AZURE_AI_PROJECT_RESOURCE_ID
            AZURE_AI_ACCOUNT_NAME = $Config.AZURE_AI_ACCOUNT_NAME
            AZURE_AI_PROJECT_NAME = 'lab5'
            CALCULATOR_MODEL_DEPLOYMENT_NAME = $Config.MODEL_DEPLOYMENT_NAME
            AZURE_AI_MODEL_DEPLOYMENT_NAME = $Config.MODEL_DEPLOYMENT_NAME
            KNOWLEDGE_BASE_MCP_ENDPOINT = $Config.KNOWLEDGE_BASE_MCP_ENDPOINT
            SUPPORT_CALLS_MCP_ENDPOINT = $Config.SUPPORT_CALLS_MCP_ENDPOINT
            SUPPORT_TOOLBOX_MCP_ENDPOINT = $Config.SUPPORT_TOOLBOX_MCP_ENDPOINT
            SUPPORT_TOOLBOX_CONNECTION_NAME = $Config.SUPPORT_TOOLBOX_CONNECTION_NAME
            CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID = $Config.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID
        }.GetEnumerator()) {
            $null = Invoke-LabCli azd @('env', 'set', $entry.Key, [string]$entry.Value, '-e', $environment)
        }
        $null = Invoke-LabCli azd @('deploy', 'lab5-support-agent-copilot', '--no-prompt', '-e', $environment)
        $saved = Find-AgentVersion $Config $agent
        if (-not $saved -or $saved.status -ne 'active') { throw 'Published Copilot harness, tools or skill pins differ.' }
        return $saved
    } finally {
        Pop-Location
        $env:AZURE_DEV_USER_AGENT = $oldUserAgent
        $env:AZD_ALPHA_ENABLE_AGENTS_MANAGED_HARNESS = $oldManagedHarness
    }
}

function Test-Lab5Runtime([hashtable]$Config, [object[]]$Records) {
    if (-not $Config['VERIFY_LAB5']) { return }
    Test-LabKnowledgeBase $Config
    Test-LabKnowledgeMcp $Config
    $key = Get-LabMcpKey $Config
    $headers = @{ 'x-functions-key' = $key; Accept = 'application/json, text/event-stream' }
    $initialized = Invoke-LabMcpRpc $Config $headers initialize @{
        protocolVersion = '2025-03-26'; capabilities = @{}; clientInfo = @{ name = 'lab5-seed-verification'; version = '1' }
    } 1
    $headers['MCP-Protocol-Version'] = $initialized.protocolVersion
    Test-LabCallSeed $Config $headers $Records
}

$context = Get-AzContext
$config = @{
    AZURE_TENANT_ID = $context.Tenant.Id; AZURE_SUBSCRIPTION_ID = $SubscriptionId
    AZURE_RESOURCE_GROUP = $ResourceGroupName; AZURE_LOCATION = $Outputs.Region
    AZURE_AI_ACCOUNT_NAME = $Outputs.FoundryAccountName
    AZURE_AI_PROJECT_NAME = 'lab5'; AZURE_AI_PROJECT_ENDPOINT = $Outputs.Lab5ProjectEndpoint
    AZURE_AI_PROJECT_RESOURCE_ID = $Outputs.Lab5ProjectResourceId
    AZURE_KNOWLEDGE_STORAGE_RESOURCE_ID = $Outputs.StorageAccountResourceId
    AZURE_KNOWLEDGE_STORAGE_ENDPOINT = "https://$($Outputs.StorageAccountName).blob.core.windows.net/"
    AZURE_SEARCH_ENDPOINT = $Outputs.SearchEndpoint
    SUPPORT_CALLS_FUNCTION_APP_RESOURCE_ID = $Outputs.Lab5FunctionAppResourceId
    SUPPORT_CALLS_MCP_ENDPOINT = $Outputs.Lab5CallsMcpEndpoint
    DATE_TIME_MCP_ENDPOINT = $Outputs.McpServerUrl
    CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID = $Outputs.Lab5GuardrailResourceId
    MODEL_DEPLOYMENT_NAME = $Outputs.ChatDeploymentName
    EMBEDDING_MODEL_DEPLOYMENT_NAME = $Outputs.EmbeddingDeploymentName
    KNOWLEDGE_PUBLIC_ACCESS_APPROVED = 'true'
    VERIFY_LAB5 = $env:BOOTCAMP_VERIFY_LAB5 -ceq 'true'
}
Assert-LabScope $config
Assert-SupportGuardrail $config
$work = Join-Path ([IO.Path]::GetTempPath()) "bootcamp-lab5-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $work
try {
    $archivePath = Join-Path $PSScriptRoot '..\dataset\lab5-assets-v1.zip'
    $archive = [IO.Compression.ZipFile]::OpenRead($archivePath)
    try {
        foreach ($entry in $archive.Entries) {
            if ($entry.FullName -notmatch '^(knowledge-documents|call-records)/' -or
                $entry.FullName -match '(^|/)\.\.(/|$)|\\|^/') { throw 'Lab5 archive has an unexpected path.' }
        }
    } finally { $archive.Dispose() }
    [IO.Compression.ZipFile]::ExtractToDirectory($archivePath, $work)
    $config.Lab5AssetRoot = $work
    $records = @(Get-Content -LiteralPath (Join-Path $work 'call-records\seed.json') -Raw | ConvertFrom-Json -AsHashtable)
    Publish-ProvisioningBlob "$($config.AZURE_KNOWLEDGE_STORAGE_ENDPOINT)lab5-call-records/seed.json" `
        ([IO.File]::ReadAllBytes((Join-Path $work 'call-records\seed.json'))) 'application/json; charset=utf-8'
    Sync-LabKnowledgeBase $config

    $packageRoot = Join-Path $work 'function'
    $null = New-Item -ItemType Directory -Path $packageRoot
    foreach ($name in @('function_app.py', 'call_store.py', 'host.json', 'requirements.txt')) {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot "support-calls\$name") -Destination (Join-Path $packageRoot $name)
    }
    Copy-Item -LiteralPath (Join-Path $work 'call-records\seed.json') -Destination (Join-Path $packageRoot 'seed.json')
    $manifest = @(Get-ChildItem -LiteralPath $packageRoot -File | Sort-Object Name |
        ForEach-Object { "$($_.Name):$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)" }) -join "`n"
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($manifest)))
    $app = Invoke-LabRequest $config GET "https://management.azure.com$($config.SUPPORT_CALLS_FUNCTION_APP_RESOURCE_ID)?api-version=2024-11-01"
    if ($app.tags['bootcamp-package-sha256'] -ne $hash) {
        $zip = Join-Path $work 'support-calls.zip'
        [IO.Compression.ZipFile]::CreateFromDirectory($packageRoot, $zip)
        Publish-LabFunction $config $zip
    }
    Sync-LabMcpConnection $config
    Sync-SupportToolbox $config
    Test-Lab5Runtime $config $records
    $null = Update-AzTag -ResourceId $config.SUPPORT_CALLS_FUNCTION_APP_RESOURCE_ID `
        -Tag @{ 'bootcamp-package-sha256' = $hash } -Operation Merge

    $agent = Get-AgentDefinition $config 'support-agent.json'
    $support = Find-AgentVersion $config $agent
    if (-not $support) {
        $support = Invoke-LabRequest $config POST "$($config.AZURE_AI_PROJECT_ENDPOINT)/agents/$($agent.name)/versions?api-version=v1" @{
            definition = $agent.definition; metadata = @{ bootcamp = 'foundry-bootcamp-lab5' }
        }
    }
    if (-not (Test-AgentDefinition $support.definition $agent.definition) -or $support.status -ne 'active') {
        throw 'Published support-agent definition differs.'
    }
    $copilot = Deploy-Copilot $config
    @{
        Lab5ProjectEndpoint = $Outputs.Lab5ProjectEndpoint
        Lab5SupportAgentName = 'lab5-support-agent'; Lab5SupportAgentVersion = [string]$support.version
        Lab5CopilotAgentName = 'lab5-support-agent-copilot'; Lab5CopilotAgentVersion = [string]$copilot.version
        Lab5KnowledgeBaseName = $config.KNOWLEDGE_BASE_NAME
        Lab5KnowledgeMcpEndpoint = $config.KNOWLEDGE_BASE_MCP_ENDPOINT
        Lab5KbIndexName = $config.SUPPORT_KB_INDEX_NAME; Lab5PolicyIndexName = $config.SUPPORT_POLICY_INDEX_NAME
        Lab5CallsMcpEndpoint = $Outputs.Lab5CallsMcpEndpoint
        Lab5DateTimeMcpEndpoint = $config.DATE_TIME_MCP_ENDPOINT
        Lab5ToolboxName = $config.SUPPORT_TOOLBOX_NAME; Lab5ToolboxVersion = $config.SUPPORT_TOOLBOX_VERSION
        Lab5ToolboxMcpEndpoint = $config.SUPPORT_TOOLBOX_MCP_ENDPOINT
        Lab5GuardrailResourceId = $config.CUSTOMER_SUPPORT_GUARDRAIL_RESOURCE_ID
        Lab5FunctionAppName = $Outputs.Lab5FunctionAppName
    }
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
