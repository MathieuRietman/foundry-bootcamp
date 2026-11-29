# Azure Deployment Plan

Status: Ready for Validation
Generated: 2026-11-29

## Pending change: audit approved model deployments

Requested change: set only the resource-group assignment
"Foundry model deployments should only use approved models" to Audit.
Preserve the model eligibility policy, publisher allowlist, model versions,
capacity, role assignments, agent guardrails and existing user notebook edits.
Update the corresponding regression test and directly dependent documentation.
Verify the compiled Bicep assignment and unchanged other policy locally, then
commit/push all changes together through a reviewed PR. No live policy update or
deployment is included. Approval: user confirmed the plan and also requested
the five existing working-tree changes in the same PR: this plan, the notebook
with saved synthetic outputs, and all three devcontainer files.
The built-in policy definition was queried read-only: effect allowedValues are
Audit, Deny and Disabled; Audit is supported.
The new devcontainer bootstrap referenced a missing helper from another layout.
Remove that invalid call; root Python dependencies and kernel setup remain.
Local verification passed: two focused provisioning tests compiled Bicep and
confirmed approved-model Audit, eligibility Deny and unchanged Blocking PII
guardrail; eight notebook traffic tests passed and all notebook code compiled.
Devcontainer JSON, feature-lock consistency and PowerShell syntax passed;
bootstrap completed with mocked tools, without installation or Azure calls.
No container image build, live assignment update or Azure deployment was run.
PR #6 has already been merged; publish this change and the five requested
files together in a new PR, using an isolated worktree to preserve the shared
checkout. No code is pushed directly to main or merged without review.
The requested Audit change is not proof that the provider's
InvalidResourceProperties model-policy validation error is resolved.

## Pending change: separate Copilot chat deployment

Scope: configuration/code changes only; no live deployment in this session.
Add bootcamp-chat-test using OpenAI gpt-6.1-terra version 2026-10-26,
GlobalStandard capacity 10 (10000 TPM), conditionally with lab5.
Bind only lab5-support-agent-copilot to this deployment; preserve the
standard lab5-support-agent on bootcamp-chat and bootcamp-judge for evaluation.
Keep lab5 traffic/evaluation exercises focused on the standard agent.
Preserve existing models, guardrails, tools and the user's notebook edits.
Additional approved changes: grant Monitoring Reader to both connected Foundry
projects' managed identities on their shared Application Insights resource.
Create/publish support-toolbox with knowledge, support-calls and date-time,
preserving write approvals, but do not attach it to either agent or invoke it.
Validation and publication plan: focused local provisioning tests and Bicep
build, then publish code through a reviewed PR without merging.
Model/version/SKU and unit mapping were confirmed read-only from the
Sweden Central Azure model catalog; live quota and deployment will be checked
when the user requests the subsequent deployment test.
Approval: user approved the configuration-only plan.

Configuration-only validation completed:
- Focused provisioning/model routing/CLI alias/evaluation tests: 25 passed.
- Updated toolbox, model, trace-RBAC and hook tests: 26 passed.
- Existing exact workload-RBAC grant contract: 1 passed after adding the reader.
- Offline PowerShell traffic regression suite: passed; default requests only
  target lab5-support-agent, with explicit opt-in required for Copilot.
- All six changed PowerShell files parsed without errors.
- Bicep compilation passed in the model, serialization and RBAC tests.
- User notebook execution outputs and source edits were left untouched and
  excluded from the earlier Copilot-model commit. The current Audit commit
  includes them at the user's explicit request.
- Live ARM validation, current quota/capacity and RBAC propagation are deferred
  to the next requested deployment test. This update is not deployed.

All validation checks pass (current change):
- [ ] Core Validation (CLI, auth, build, validate, what-if).
  - [x] Local Bicep compilation and PowerShell syntax.
  - [ ] Live ARM validation, what-if and current quota/capacity preflight.
- [x] Local regression tests, including toolbox non-use and scoped RBAC.
- [ ] Azure Policy Validation in the actual target subscription.
The azure-validate handoff is paused before live recipe validation; previous
deployment proofs below are historical, not proof for this pending update.

## 1. Goal

The original one-environment deployment is complete. Extend the same
labautomation/deploy-lab.ps1 and foundry-core.bicep with the approved lab5
addition in section 11, preserving the deployed core and existing participant data.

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

### Integrated Lab5 Validation

| Check | Command/result |
|-------|----------------|
| Syntax/build | Parser.ParseFile on all provisioning PowerShell; az bicep build of the single updated foundry-core.bicep: pass |
| Functional tests | 89 core provisioning tests, 4 lab5 tests, 5 Function unit tests and 22 content-pack tests: pass; the two corrected assertion expectations were rerun successfully |
| Azure validation | azure-validate validate-deployment.ps1 -Scope group -ResourceGroup foundry-labxxx -Template labautomation/foundry-core.bicep -Parameters session lab5.parameters.json -Subscription fd9f3c28-a817-4100-82dc-936e7ee53352: OVERALL PASS |
| Safe incremental what-if | FullResourcePayloads JSON: 20 Create, 26 Modify, 8 NoChange, 1 Ignore, **0 resource Delete** |
| Preservation | Existing Storage/Search/model SKUs and four model definitions remain unchanged; all creates are approved lab5 components/roles |
| Policy | Authenticated Az REST policyAssignments atScope: nine inherited/current assignments reviewed; provider validation passes |
| Roles | Static Function host/Table/telemetry, lab5 project Foundry/Search/telemetry, Search embedding/planning and provisioner scopes verified |
| Runtimes | Existing Python 3.12.12 clock and Python 3.13 Function; no Node application or container build |
| Copilot tooling | azd Foundry extensions, auth, skill create/show/download contracts and managed-harness environment checks pass |

The shared validation script's text summary counts property-level +/- lines too,
so its reported Delete count is not a resource-deletion count. The independent
JSON preview verifies zero resource deletions. Existing-resource Modify entries
include read-only/default fields omitted by ARM, unresolved identity/endpoint
references, probe array ordering and existing connection normalization. These
do not introduce new declared core settings; live preservation is checked after
deployment. Validation artifacts remain in the session workspace, not the
participant pack.

Amendment/recovery revalidated on 2026-11-29: all six updated lab5 tests pass
(MCP-only seed verification and Entra remote-build success/failure included),
alongside the two targeted integrated hook/template assertions. Provisioning
syntax passes. The shared validate-deployment script again reports OVERALL PASS;
resource-ID JSON what-if shows 54 Deploy, 1 Ignore and zero resource Deletes.
The applying policies and unchanged template roles remain verified. A live
Entra-authenticated SCM GET returns HTTP 200 while basic publishing authentication
stays disabled. Live checks verify all 22 required scope/principal/role tuples,
100000 original indexed tickets, four unchanged model deployments and absence
of the user-approved deleted calls Search index.

Recovery hook correction validated on 2026-11-29: moved lab5 provisioning out
of the evaluation-output validation loop so it executes exactly once per hook.
The new full-hook regression, default-on guard and legacy core smoke all pass
(3 targeted tests; 90 core tests discovered). Bicep compilation, Azure provider
validation and what-if again pass; no infrastructure or role definitions changed.
The Entra Function remote build completed successfully (SCM status 4), but seed,
MCP and agent provisioning still require the corrected hook to finish.

Skill backing-blob recovery validated on 2026-11-29: the updated architecture
regression passes, including the exact shared Storage scope and lab5 project
identity for Blob Data Contributor. Azure compilation/provider validation pass.
FullResourcePayloads JSON what-if: 1 Create (only that Storage-scoped role),
43 Modify, 11 NoChange, 1 Ignore and 0 resource Delete. The role's principal is
the existing lab5 project identity reference; no new identity or Storage account
is introduced. The approved failed diagnostic triage record is now removed.

All three skill versions now publish and download byte-identically after the
Storage role correction. Copilot packaging then reported the disabled local
azd preview feature agents.managed_harness. The helper enables only the process
environment flag AZD_ALPHA_ENABLE_AGENTS_MANAGED_HARNESS during Copilot deployment
and restores it on success or failure; it never writes global azd configuration.
All eight lab5 tests pass, including successful activation and failure cleanup.
The validated infrastructure is unchanged; resume only the hook's data-plane
phase using its successful ARM outputs.

### Date-Time, Toolbox and PII Guardrail Validation (2026-11-29)

Core validate-deployment.ps1 for foundry-labxxx with the session
toolbox.parameters.json and explicit subscription: OVERALL PASS.
The corrected native PII filter names use catalog properties.name (for example
Name Protection), not catalog resource IDs (NameProtection). A non-deploying
ARM validation confirmed the contract, then full provider validation passed.

Resource-level FullResourcePayloads what-if with --no-pretty-print:
2 Create (only lab5/bootcamp-date-time and customer-support-guardrail),
44 Modify, 11 NoChange, 1 Ignore, 0 resource Delete. Existing model deployments,
Storage, Search and Function settings are unchanged; Function package tags are
copied from the live resource. Nine applicable policy assignments were checked.

Twenty local lab5 tests passed for the toolbox update, followed by 14 focused
guardrail/toolbox/core regression cases and three corrected-name fail-closed
checks. Static RBAC review confirms the existing 23 scoped relationships remain
sufficient; neither new resource introduces an identity or role assignment.
Existing runtime versions remain Python 3.12.12 and Python 3.13; no Node app.
Published agent/guardrail configuration and synthetic PII runtime tests remain
post-deployment steps, not claimed as complete here.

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

Commit and push deployment context directly to main.
Keep generated template, local parameters, logs, and runtime user IDs out of git.
Publish integrated lab5 code, data and tests on feat/integrated-lab5-provisioning
through a PR; require an approving review before merging.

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
Do not recreate the original core or change any existing resource SKU.
Example source: foundry-bootcamp-2026-operate-integrate, revision f6e4f70.
Confirmed names: lab5-support-agent and lab5-support-agent-copilot, project lab5.
User requested integration into deploy-lab.ps1 and one foundry-core.bicep rather
than a standalone deployment script.
The Integrated Lab5 Validation subsection above covers this extension.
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
- Package the local 17 KB articles including the archived variant, five policies, their license,
  and 40 synthetic calls. Preserve existing blobs and Table records on reruns.
- Native Blob knowledge sources create separate 1536-vector KB/policy indexes and
  a lab5-prefixed support-knowledge base. Per the user's subsequent clarification,
  calls use Table/MCP only, with no call-records Search index.
  Golden support-call-tests.jsonl is excluded from ingestion.
- The existing PowerShell hook provisions data-plane knowledge and Function code
  after ARM. Bicep cannot directly deploy Search data-plane indexes or agent/skill
  versions; keep those steps in an internal PowerShell helper called by the hook.
- Publish/reuse three immutable service-desk skills and deploy both agent definitions,
  retaining the example's Microsoft Copilot harness and code interpreter.
  Read tools do not require approval; create/update/delete always require approval.
- Do not enable recurring evaluations or seed-triggered paid agent traffic.
  Following the user's final instruction, live deployment smoke checks are
  default-off and require BOOTCAMP_VERIFY_LAB5=true.

### Extension Capacity

Microsoft.Web is registered. Regional Flex Consumption usage is zero with a
360-core quota. One 2-GB instance uses about 1 core; maximum 40 instances fits.
Existing Storage, Search and model quotas were validated for the core; this
extension consumes no additional account/service or model-deployment capacity.
Native Search knowledge sources may incur ingestion/embedding/query costs.
The existing Search has ample index object capacity (Serverless 10000 indexes).

### Extension Preparation Proof

PowerShell syntax and the updated single Bicep template compile successfully.
All 89 core provisioning tests passed across the combined run and the focused
rerun of its corrected architecture assertion. The four lab5 tests verify
byte-identical packaged data, exclusion of golden test answers, complete seed
read-back, write-free MCP verification and refusal to reuse unowned agents.
Five Function unit tests verify preservation, conflicts, customer-scoped
pagination, etag/confirmation requirements and non-retryable uncertain writes.
All 22 content-pack tests and the repository structure check pass. Generated
deployment context is now explicitly excluded from the Student ZIP.
Python runtimes are 3.12.12 (existing clock) and 3.13 (new Function);
there is no Node application. Azure CLI and azd are available, authenticated,
and the Copilot harness extension checks passed. The target subscription's
tenant and existing resource names/SKUs/tags were read back before validation.
New static role checks cover Function Blob/Queue host access, Table-only CRUD,
lab5 Foundry/Search/telemetry access and Search embedding/planning access.
No new principal receives subscription- or RG-scoped deployment roles.

### Approved Scope Amendment and Recovery

The user explicitly clarified that support-calls need no Search index and must
use only the lab5-support-calls MCP. The user approved deleting only the already
created redundant lab5-support-calls Search index; its deletion and HTTP 404
read-back succeeded. Knowledge indexes, baseline, call seed blobs and Table
are retained. The hook no longer creates, expects or outputs a calls Search index.
Call verification is read-only MCP pagination covering every supplied seed ID.

The initial integrated ARM deployment succeeded, as did both native knowledge
sources, source/vector coverage, reference-grounded retrieval and knowledge MCP.
Function publication through the installed CLI failed with HTTP 403 because
SCM basic publishing credentials are disabled. Network restrictions allow access;
basic auth remains disabled. Recovery uses Entra-authenticated native Flex
OneDeploy with remote Python build and bounded deployment-status polling, matching
the official Azure/functions-action implementation. No permissions or security
controls are weakened.
https://learn.microsoft.com/azure/azure-functions/functions-deployment-technologies
https://github.com/Azure/functions-action/blob/master/src/appservice-rest/Kudu/azure-app-kudu-service.ts

### Extension Validation Checklist

- [x] All validation checks pass
  - [x] Core validation (CLI, auth, build, provider validation, full-template what-if).
  - [x] Azure Policy validation for the existing resource group.
  - [x] Static role and data-operation verification.
  - [x] Python build/tests and Node runtime applicability check.
- [x] Deploy through the existing hook without recycling.
- [x] Complete resource/configuration provisioning; retain earlier knowledge,
  40-call MCP and core verification evidence without repeating expensive checks.

### Skill Import Recovery

The corrected hook verified the Function remote build, seven native MCP tools,
all 40 call IDs and the ordinary support agent. Skill publication failed because
the native assetstore reported ResourceMsiTokenDoesntHavePermissionsOnStorage:
the lab5 project identity needs Blob Data Contributor on stinwttxonoxogo.
The same scoped role already exists for the bootcamp project. Add it to the
single template for lab5; keep Storage public access and shared-key controls
unchanged. The user approved removal of only the three failed lab5 skill records
stuck in Creating; their first cleanup was verified. A diagnostic retry recreated
only the failed triage record, which needs the same approved cleanup after RBAC
recovery. No skill content/version used by an agent is overwritten or deleted.

### Final Extension Result

The skill Blob Contributor role recovery and Function publication succeeded.
Both lab5-support-agent and lab5-support-agent-copilot are active version 1;
all three skills are version 1. The managed-harness preview flag is scoped to
the provisioning process and restored. Existing-project endpoint bindings match
the installed azd scaffold. Server-sorted skill references no longer cause
duplicate agent versions.

The final data-plane phase completed successfully using the original hook's
successful bootcamp-core ARM outputs. It reused both agent versions and the
unchanged Function package, uploaded no changed knowledge containers, and
synchronized the authenticated MCP connection. No paid retrieval, MCP
initialization/tool-schema, call-ID read-back, skill-download or ingestion-wait
checks ran. Fifteen focused local lab5 tests pass, including default-off checks,
explicit opt-in and asynchronous knowledge provisioning.

BOOTCAMP_VERIFY_LAB5=true explicitly enables the slower live checks. Required
resource ownership, version pins, deployment/build completion and connection
configuration remain mandatory. Knowledge ingestion runs asynchronously by
default. Fresh Function deployments package the 40-call seed and lazily add
missing Table rows on first MCP use; this environment's 40 rows were already
seeded during earlier verification. Participant records are preserved.

Prior live evidence confirms all 23 required role tuples, unchanged four models,
100000 baseline tickets, KB/policy knowledge retrieval and the seven native
Function MCP tools. Support calls use Table/MCP only; no calls Search index
exists. The ordinary agent returned a grounded cited response. Copilot inference
was rate-limited on the existing 10-unit mini deployment; further smoke testing
was stopped at the user's instruction. No model capacity was increased.

Endpoints:

- Lab5 project: https://foundry-sir-prompts-a-lot-inwttxonoxogo.services.ai.azure.com/api/projects/lab5
- Calls MCP: https://lab5-support-calls-inwttxonoxogo.azurewebsites.net/runtime/webhooks/mcp
- Knowledge MCP: https://srch-inwttxonoxogo.search.windows.net/knowledgebases/lab5-support-knowledge/mcp?api-version=2026-11-01-preview

Knowledge indexes: lab5-support-kb-source-index and
lab5-support-policy-source-index. Function: lab5-support-calls-inwttxonoxogo.
Returned nonsecret deployment values are retained only in the session workspace.

Implementation published as commit b4d3790 on feat/integrated-lab5-provisioning:
https://github.com/MathieuRietman/foundry-bootcamp/pull/2
The PR is open and unmerged pending an approving review. Deployment context is
published separately to main; the shared notebook branch is not switched.

## 12. Lab5 Date-Time and Support Toolbox Addition

Requested: include bootcamp-date-time in lab5 and collect the three MCP services
in one support-toolbox. Reuse the existing clock app; create no additional app,
model, Storage or Search resource. Keep the confirmed tenant, subscription,
foundry-labxxx resource group and Sweden Central location.

Plan:

- Add a conditional lab5-bootcamp-date-time connection under lab5 in the existing
  foundry-core.bicep, targeting the existing clock MCP endpoint.
- Provision an owned immutable support-toolbox version containing knowledge-base,
  support-calls and bootcamp-date-time MCP tools and their existing connections.
- Create a version-specific authenticated toolbox connection with
  UserEntraToken and audience https://ai.azure.com.
- Connect both support agents to the same pinned toolbox endpoint. Keep Code
  Interpreter separate, all three skills pinned, read tools approval-free and
  create/update/delete explicitly approval-protected using toolbox-prefixed names.
- Preserve existing agent/toolbox versions and participant data. Reuse unchanged
  versions on subsequent deployments; do not overwrite unrelated connections.
- Keep expensive live retrieval, MCP and ingestion checks default-off. Validate
  focused local tests, Bicep/provider operations and deployment configuration.
- Publish code to the existing unmerged PR and context separately to main,
  without switching or cleaning the shared notebook branch.

Approval: user explicitly approved this three-MCP interpretation and attachment
to both agents. Additional app/model capacity: none.

Preparation proof: 20 focused lab5 tests pass; Bicep builds successfully with
existing schema/safe-access warnings. The preflight confirmed installed tooling
and authentication, but its ambient azd default resolves a different project.
Execution therefore uses only the explicit original ARM outputs, tenant,
subscription, project endpoint and per-project azd environment; it does not
change global Azure/azd defaults.

### Toolbox Validation Checklist

- [x] All validation checks pass
  - [x] Core validation: authenticated CLI, Bicep build, ARM validation and what-if.
  - [x] Azure Policy validation against the confirmed resource group.
  - [x] Resource/data-operation RBAC verification.
  - [x] Runtime check: existing Python clock and Python 3.13 Function; no Node app.

## 13. Lab5 Customer Support PII Guardrail

User requested customer-support-guardrail, deployed and tested, applicable only
to the two lab5 agents. Add an account RAI policy in the same Bicep template
without assigning it to the shared model deployments or bootcamp agents.
Attach its full ARM ID through rai_config on both lab5 agent definitions.

Use synchronous Blocking mode, Microsoft.DefaultV2 as the base, and enabled
blocking Completion controls for the native PII protection identifiers. This
prevents detected PII from reaching final output while allowing customer
identifiers in legitimate support input. Do not alter toolbox write approvals.

Read-only research confirmed the actual regional filter catalog, including
NameProtection, EmailProtection, PhoneNumberProtection, AddressProtection,
financial/government ID and credential-protection controls. Microsoft documents
rai_config on PromptAgentDefinition and requires checking policy existence
because invalid references can fail open.

Validation will include policy existence/configuration, attachment only to lab5,
unchanged shared deployment policies, and bounded synthetic-PII enforcement
tests. Do not use real customer data, log secrets, increase model capacity or
restart the unrelated expensive knowledge/call-seed smoke checks.

### Deployed Toolbox and Guardrail Result

Completed on 2026-11-29 in the confirmed tenant/subscription and foundry-labxxx.
The Incremental bootcamp-core deployment succeeded. Two provider-specific
deployment errors were recovered without deletions: connection names are shared
across projects, so the lab5 clock connection uses lab5-bootcamp-date-time;
the RAI policy update is serialized after the model chain and clock connection
to avoid account-level RequestConflict. Corrected provider validation and the
architecture regression pass.

support-toolbox version 1 contains all three MCP sources. Both agents use its
exact versioned endpoint and the private UserEntraToken connection support-toolbox-v1.
Native runtime discovery exposed all nine toolbox-prefixed tools. A direct
authenticated toolbox clock call succeeded. Code Interpreter and the three
Copilot skill version-1 references remain unchanged; writes require approval.

lab5-support-agent version 2 and lab5-support-agent-copilot version 3 are active
and contain the exact customer-support-guardrail ARM ID. The CLI ignored a
JSON-only rai_config on Copilot version 2; the supported azure.yaml
policies[].raiPolicyName mapping published the corrected version 3. Older
immutable versions were preserved. Native read-back verifies the current versions.
All 46 requested output PII controls are enabled and blocking synchronously.

Bounded synthetic enforcement tests passed on both current agents: READY
completed normally, while an artificial example.com email was blocked. The
ordinary agent returned incomplete_details.reason=content_filter without
disclosing the email; Copilot returned HTTP 400 content_filter with an explicit
personally_identifiable_information / Email detection at the output stage.
Copilot requires stored conversations and does not support tool_choice or
max_output_tokens overrides; only synthetic test content was submitted.
No real customer data was used and no model capacity was increased.

The default-fast integrated provisioning helper subsequently completed and
reused toolbox v1, ordinary agent v2 and Copilot v3 without new versions or
Function publication. Expensive knowledge retrieval, ingestion waits, all-call
read-back and skill-content downloads remained disabled. Fourteen final focused
tests passed; earlier toolbox/fail-closed cases and the serialization regression
also passed. Live verification again confirmed 23 required scoped role tuples,
100000 preserved baseline tickets, no calls Search index, and four unchanged
model deployments.

Toolbox MCP:
https://foundry-sir-prompts-a-lot-inwttxonoxogo.services.ai.azure.com/api/projects/lab5/toolboxes/support-toolbox/versions/1/mcp?api-version=v1
Implementation published as da8efaf in
https://github.com/MathieuRietman/foundry-bootcamp/pull/2.
The PR remains open and is not merged without an approving review.

## 14. Deployment-owned Continuous Evaluation and Consolidated Source

The user approved continuous evaluation only for the ordinary lab5 support
agent after the service rejected evaluation rules for the managed Copilot
harness. Deployment now requires the support evaluation ID, enabled rule ID,
judge deployment name and explicit Copilot unsupported status before publishing
outputs. It reuses unchanged assets and preserves earlier evaluation history.

A complete repository deployment with BOOTCAMP_VERIFY_LAB5=true succeeded on
2026-11-29 before the policy addition below. It verified both Blob knowledge
sources and vector coverage, native knowledge retrieval with references,
Functions MCP schemas, all 40 supplied support-call IDs and skill references.
Existing resources, participant records and all four model definitions and
capacities were preserved. Support v2, Copilot v3 and toolbox v1 were reused.

The real notebook H1 query completed on both agents. Copilot returned an internal
rate_limit_exceeded failure, then completed after one bounded 60-second retry.
The final dataset loops now handle both HTTP 429 exceptions and returned
rate-limit failures without counting failed responses as successes. Initial
two-turn tests remain outside this retry behavior; no approvals were submitted.

Support response resp_01bafe8add7f2847006b0c402c917c819083d543e8750f7408
was automatically graded by
continuousevalrun_67c6e8dd-3204-414a-96a3-9f8a4e55ca72:
coherence 4.0 and fluency 3.0, with no errored items. The enabled rule samples
100 percent, capped at two runs/hour, using bootcamp-judge. Copilot does not
receive automatic quality scores; the owned unused trial suite was clearly
labeled unsupported without deleting it.

The restored safety stash remains 24c4d7774d1b7d25eacc1b0074c423c9fea086ff.
All meaningful restored source changes are consolidated on
deployment/lab5-continuous-evaluation, including the user's root dependency
manifest/lock move and manual notebook/configuration edits. Ignored credentials,
environments, caches and session verification artifacts are excluded. Earlier
PRs 1 and 2 were merged by the user; the unpublished branch was aligned with
that main history without changing the staged source tree.

## 15. Resource-group Model Governance Policies

Both built-in assignments are now part of foundry-core.bicep, at the deployed
resource-group scope and before either Foundry account:

- foundry-model-eligibility: definition 8791d062-ba96-4c34-b604-8538f7e30ca0,
  Deny, denyPreviewModels=true and onlyAllowDirectFromAzure=true.
- foundry-approved-models: definition aafe3651-cb78-4f68-9f81-e7e41509110f,
  Deny, publishers OpenAI and Mistral AI, with no asset-ID exceptions.

These settings follow the user's foundry-lab003 test, except that the Open AI
publisher label was corrected to the canonical OpenAI identifier. The actual
Foundry deployment API reports OpenAI for the primary models, matching
Microsoft's documented policy example. Both exact assignments and their
parameters were read back in foundry-labxxx. They are unconditional when lab5
is skipped and do not grant additional participant permissions.

Provider validation and incremental what-if passed with no deletions. Focused
policy/scope/order and existing model-architecture regressions passed, alongside
the evaluation/hook tests, seven notebook tests, CLI traffic regressions, Ruff
and content-pack validation.

The policy-enhanced model updates were initially denied by the approved-models
policy. After the documented minimum 15-minute propagation window for the
corrected publisher, the entire repository deployment succeeded, including all
opt-in knowledge/MCP/seed/skill checks. Final ARM readback reports Succeeded and
both exact assignments remain Deny / Default. No policy was disabled, no
asset-ID exception was added, and existing resources, participant records and
all four model definitions/capacities were preserved.

The support evaluation ID, enabled rule, ordinary v2, Copilot v3 and toolbox v1
were reused. Consolidated source was published as 88f4094 in PR 3; this final
verification record completes its draft verification gate. At least one
approving review remains required before merge.
