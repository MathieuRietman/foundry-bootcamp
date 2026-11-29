# Azure Deployment Plan

Status: Approved (lab5 extension; original core remains deployed)
Generated: 2026-11-29

## 1. Goal

Run the existing labautomation/deploy-lab.ps1 once for one lab environment.
No infrastructure or lab source changes.

## 2. Approved Azure Context

- Subscription: fd9f3c28-a817-4100-82dc-936e7ee53352
- Tenant: 9f67e5cc-f71f-43c6-8955-0fb6f5dd2551 (explicitly reconfirmed by user)
- Resource group: foundry-labxxx (confirmed absent before deployment)
- Location: swedencentral
- DeploymentType: resourcegroup-with-subscriptionowner
- AllowedEntraUserIds: authenticated user's Entra object ID, supplied at runtime.
- User approved the target, region, participant access, costs, and this plan.
- Preserve subscription permissions; do not enable organizer recycling or deletion.
- Set the Az context only within the deployment process without persisting it.

## 3. Existing Components and Recipe

Recipe: Bicep, executed by the existing PowerShell hook.
Template: labautomation/foundry-core.bicep.
Data preparation: provision-baseline.ps1 and provision-evals.ps1.
No AZD environment, scaffold, custom registry, or image build is needed.

## 4. Architecture

Two AIServices S0 accounts and two bootcamp projects.
Four GlobalStandard models: mini 10 units, nano 20 units total,
text-embedding-3-small 10 units.
One Serverless Search, one Standard_LRS Storage, one Log Analytics workspace,
one Application Insights component, one Consumption Container Apps environment
and one public clock-only MCP app (0.25 vCPU, 0.5 GiB, 0-1 replicas).
Managed identities and resource-scoped RBAC; no credential outputs.
Public Storage networking with SecurityControl=Ignore is part of the existing lab.

## 5. Provisioning Limit Checklist

All six deployment providers are registered. Microsoft.Quota was registered
to enable live quota checks. The provisioner is a User with subscription Owner
and unrestricted effective management actions. Tokens for ARM, Storage, Search,
and Foundry can be acquired in the subscription's tenant.

| Resource | Planned | Current | Limit | Source |
|----------|---------|---------|-------|--------|
| AIServices accounts | 2 | 1 | 100 | Cognitive Services regional usage |
| GlobalStandard gpt-5.4-mini | 10 units | 1000 | 2000 | Cognitive Services regional usage |
| GlobalStandard gpt-5.4-nano | 20 units | 1000 | 16000 | Cognitive Services regional usage |
| GlobalStandard text-embedding-3-small | 10 units | 10 | 2000 | Cognitive Services regional usage |
| Container Apps environments | 1 | 0 | 50 | Microsoft.App quota CLI and usages |
| Storage accounts | 1 | 3 | 250 | Microsoft.Storage quota CLI and inventory |
| Search Serverless services | 1 | 1 | 100 | Inventory and Microsoft Learn Search limits |

Quota CLI returned no entries for Search and Cognitive Services; their documented
service limits and Cognitive Services usage API were used instead.
Sweden Central supports Serverless Search, semantic ranker and agentic retrieval.
All three exact model versions support GlobalStandard in this region.
Regional physical capacity remains subject to the provider's deployment validation.

Sources:
https://learn.microsoft.com/en-us/azure/search/search-region-support
https://learn.microsoft.com/en-us/azure/search/search-limits-quotas-capacity

## 6. Execution Checklist

- [x] Read existing script, template, and provisioning requirements.
- [x] Confirm subscription, RG, location, participant, and user approval.
- [x] Check current quotas, model availability, resource inventory, and providers.
- [x] Build Bicep and parse PowerShell; verify packaged baseline SHA-256 and eval archive presence.
- [x] Validate ARM template and permissions before provisioning.
- [x] All validation checks pass
  - [x] Core validation (CLI, auth, Bicep build, ARM validate, what-if).
  - [x] Azure Policy validation (ARM validation passed; three Defender initiatives).
  - [x] Static resource/data-operation RBAC verification.
  - [x] Node runtime check (not applicable: Python-only MCP 3.12.12).
- [x] Run deploy-lab.ps1 once in non-recycling mode.
- [x] Verify ARM state, model deployments, baseline, evals, MCP, and live RBAC.

## 7. Validation Proof

Validated by: azure-validate skill; validation date: 2026-11-29.

| Check | Command run | Result | Date |
|-------|-------------|--------|------|
| Exact tenant and subscription | Set-AzContext -SubscriptionId fd9f3c28-a817-4100-82dc-936e7ee53352 -Scope Process; ARM token tenant claim | Pass: tenant 9f67e5cc-f71f-43c6-8955-0fb6f5dd2551 | 2026-11-29 |
| PowerShell syntax | PowerShell Parser.ParseFile on labautomation scripts | Pass | 2026-11-29 |
| Packaged dataset | Get-FileHash synthetic-it-support-tickets-v1.zip -Algorithm SHA256 | Pass: expected hash | 2026-11-29 |
| Evals archive | ZipFile.OpenRead; ConvertFrom-Json; unique row count | Pass: 8 rows, 3 knowledge files | 2026-11-29 |
| Build, auth, ARM validation and what-if | azure-validate validate-deployment.ps1 -Scope sub -Location swedencentral -Template .azure/validation.bicep -Parameters session validation.parameters.json -Subscription fd9f3c28-a817-4100-82dc-936e7ee53352 | OVERALL PASS; 35 Create, 0 Modify, 0 Delete | 2026-11-29 |
| Quotas | az quota list/usage list with explicit subscription; az cognitiveservices model list/usage list | Pass; capacity available | 2026-11-29 |
| Policy | az policy assignment list with inherited scope; ARM provider validation | Pass | 2026-11-29 |
| RBAC | Static review of all foundry-core.bicep role assignments and provisioning data operations | Pass: participant/provisioner, Foundry account/project, Search MI have matching resource-scoped data roles | 2026-11-29 |
| Runtime | Existing template image and embedded application inspected | Python 3.12.12; Node not applicable; no ACR pull RBAC needed | 2026-11-29 |

The temporary subscription validation wrapper includes the unchanged core module
and the prospective RG, enabling provider validation without creating resources.
The real deployment uses deploy-lab.ps1, not the wrapper.
Existing nonblocking Bicep warnings: safe-access suggestions, Storage public-cloud
hostname, and missing local Search 2026-11-01 schema; live ARM validation passed.

## 8. Parameter Semantics

| Parameter | Behavior |
|-----------|----------|
| DeploymentType | Mandatory: subscription, resourcegroup, or resourcegroup-with-subscriptionowner |
| SubscriptionId | Mandatory; the already-authenticated Az context must match. The hook never signs in or switches subscription. |
| ResourceGroupName | Required for both resourcegroup modes; subscription mode replaces it with a participant-ID-derived lab hash and requires Get-MhhStableHash. |
| PreferredLocation | At least one explicit region; arrays and comma-separated strings accepted. Standard provisioning uses only the first region for a new RG. |
| AllowedEntraUserIds | At least one nonempty participant user object ID from the subscription tenant. Participant receives RG Owner and resource-scoped lab data roles. |

resourcegroup removes each participant's direct subscription Reader assignment.
resourcegroup-with-subscriptionowner preserves existing subscription roles; its
name does not mean the hook grants a new subscription Owner role.
Organizer initial provisioning may invoke destructive MicroHack fallback helpers.
That path was explicitly disabled for this deployment. The selected standard
resourcegroup-with-subscriptionowner path does not invoke MicroHack helper cmdlets.

## 9. Persistence

Commit and push this deployment context document only.
Keep generated template, local parameters, logs, and runtime user IDs out of git.
No changes to labs, scripts, infrastructure, or workflows are planned.

## 10. Deployment Result

Completed successfully on 2026-11-29 by the existing deploy-lab.ps1.
Exactly one bootcamp-core resource-group deployment; ARM state Succeeded.
Ten discoverable resources including two accounts and two projects; four model
deployments all Succeeded with their declared capacities.
No resources or subscription Reader assignments were deleted.

| Post-deployment check | Result |
|-----------------------|--------|
| Primary mini, primary nano judge, secondary nano | Responses API HTTP 200, completed |
| Embedding | Account OpenAI embeddings API HTTP 200, 1536 dimensions |
| Search baseline | Exactly 100000 indexed documents |
| Evaluation dataset and agent versions | Read-back HTTP 200; version 1 |
| Evaluation knowledge/toolbox | Hook verified three ingested files, retrieval and MCP file_search |
| Public clock MCP | healthz HTTP 200; initialize and get_current_datetime succeeded |
| Live RBAC | All 13 expected principal/role/resource-scope tuples asserted |
| Azure-generated Failure Anomalies alert | Recovered successfully after registering Microsoft.AlertsManagement |

Azure created two successful policy deployments and an automatic Application
Insights Failure Anomalies alert deployment alongside bootcamp-core. The alert
initially failed because Microsoft.AlertsManagement was not registered.
Registered that provider, exported Azure's original alert template, validated it,
and retried only that same named alert deployment in Incremental mode. It succeeded;
the lab hook was not rerun and no second lab environment was created.

The project OpenAI endpoint supports Responses, but not the tested models listing
or embeddings routes. Embeddings were verified using the provisioned account's
OpenAI Language Model Instance API endpoint instead. No source changes were needed.

Endpoints:

- Primary project: https://foundry-sir-prompts-a-lot-inwttxonoxogo.services.ai.azure.com/api/projects/bootcamp
- Secondary project: https://foundry-count-tokenstein-inwttxonoxogo.services.ai.azure.com/api/projects/bootcamp
- Search: https://srch-inwttxonoxogo.search.windows.net
- Clock MCP: https://mcp-time-inwttxonoxogo.icymoss-e19bd113.swedencentral.azurecontainerapps.io/mcp
- Embedding account API: https://foundry-sir-prompts-a-lot-inwttxonoxogo.openai.azure.com/openai/v1/

## 11. Lab5 Extension Planning

Requested: add one lab5 project to the existing primary Foundry account, two
support agents, the two local lab5 datasets in existing Storage and Search,
knowledge sources/base, a lab5-support-calls Function with seed data and MCP
configuration matching the example implementation.

Reuse existing RG, Foundry account/models, Storage, Search and monitoring.
Preserve bootcamp projects, existing indexes and participant work.
Do not rerun the original core or change any existing resource SKU.
Example source: foundry-bootcamp-2026-operate-integrate, revision f6e4f70.
Confirmed names: lab5-support-agent and lab5-support-agent-copilot, project lab5.
User requested integration into deploy-lab.ps1 and one foundry-core.bicep rather
than a standalone deployment script.
Validation proof above applies to the original core only, not this extension.
Code changes require a branch, PR and an approving review before merging.

### Approved Extension Design

User explicitly approved this integrated design and its costs.

- Extend the same core template with the lab5 project and serialized parent-account
  dependencies, lab5 telemetry/knowledge connections and resource-scoped identities.
- Reuse the existing Storage account for private knowledge-kb/knowledge-policies
  containers, call-records seed blobs, SupportCalls Table, and Function host/deployments.
  Reuse the existing public Entra-only Search and existing 10-unit model deployments.
- Add one uniquely suffixed lab5-support-calls Linux Python 3.13 Flex Consumption
  Function and FC1 plan. No new Storage, Search, model, registry or network resource.
- The existing Storage endpoint remains public and Entra-only; unlike the example's
  separate private Function/Table accounts, this addition must not disable the shared
  endpoint or break baseline indexing. The Function MCP endpoint uses a system key
  held only in Azure/Foundry configuration, never in participant outputs.
- Package the local 17 KB articles, archived KB variant, five policies, their license,
  and 40 synthetic calls. Preserve existing blobs and Table records on reruns.
- Native Blob knowledge sources create separate 1536-vector KB/policy indexes and
  a lab5-prefixed support-knowledge base. A separate call-records index exposes the
  seed snapshot; history/CRUD remains authoritative in Table via MCP, not policy
  knowledge. Golden support-call-tests.jsonl is excluded from ingestion.
- The existing PowerShell hook provisions data-plane knowledge and Function code
  after ARM. Bicep cannot directly deploy Search data-plane indexes or agent/skill
  versions; keep those steps in an internal PowerShell helper called by the hook.
- Publish/reuse three immutable service-desk skills and deploy both agent definitions,
  retaining the example's Microsoft Copilot harness and code interpreter.
  Read tools do not require approval; create/update/delete always require approval.
- Do not enable recurring evaluations or seed-triggered paid agent traffic. Run only
  bounded read-only deployment smoke checks.

### Extension Capacity

Microsoft.Web is registered. Regional Flex Consumption usage is zero with a
360-core quota. One 2-GB instance uses about 1 core; maximum 40 instances fits.
Existing Storage, Search and model quotas were validated for the core; this
extension consumes no additional account/service or model-deployment capacity.
Native Search knowledge sources may incur ingestion/embedding/query costs.
The existing Search has ample index object capacity (Serverless 10000 indexes).
