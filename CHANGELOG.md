# Changelog

Technical change history for the PPX Agent Admin Tools repository. For usage and an overview, read
[README.md](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/README.md); for settings and authentication, [SETTINGS.md](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/SETTINGS.md). For the reasoning
behind non-obvious decisions and bug investigations, see the decision records indexed in [README.md § Decisions](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/README.md#decisions) (files under `docs/decisions/`).

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project aims to
follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

## [0.5.0] — 2026-12-31

This release officially covers **Agent Governance Baseline** (from 0.1.0) and **Copilot Credit —
Tenant Pool Draw**, both production-tested. **Custom Connector Usage** and **Agent SharePoint
Connections** ship in the same tag as previews (Experimental) — included, but not part of what this
release considers ready for use. There is no separate pre-release package. See the status table in
[README.md](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/README.md#tools).

### Added

- **Copilot Credit — Tenant Pool Draw**: detects environments whose environment group has a
published "Cost controls - Draw from tenant credit pool" rule, which manages the setting for them.
New `Get-PPXGroupTenantPoolRule` reads the rule-based policies API once per run
(`GET governance/ruleBasedPolicies` plus each target group's `assignments`) and finds the rule set
`CostControlsDrawFromTenantCreditPool`. Two new CSV columns, `GroupRuleGoverned` (`True` / `False` /
`Unknown`) and `GroupRuleValue`. A governed environment whose value differs from the request is now
`Skipped (locked by policy)` in dry runs too, with no `PATCH` sent (before, only `-Apply` found out,
from the `TenantPoolLockedByPolicy` write error, which is still handled as a fallback). The run
summary counts governed and unchecked environments. Confirmed live in a tenant-wide dry run. The
rule-set id is undocumented; see
[ADR-0008](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/docs/decisions/0008-tenant-pool-group-rule-detection.md).
- **Agent SharePoint Connections** (new tool, first version, experimental): `Get-PPXAgentSharePointConnections`
lists Copilot Studio agents that use SharePoint as a knowledge source, with the SharePoint URLs, one
row per source. Agents and environments come from the Inventory API (whole tenant, or only the
environments given in `-EnvironmentId`); the knowledge sources themselves are read per environment
from the Dataverse `botcomponents` table because neither the Inventory API nor any Power Platform
REST API exposes them. Confirmed working on a first live run after fixing a token-callback scoping bug
(`GetNewClosure()` hid the dot-sourced `Get-PPXAccessToken`).
- **Copilot Credit — Tenant Pool Draw**: new `-DefaultEnvironment` switch on
`Set-PPXCopilotCreditTenantPoolDraw` — a fourth targeting mode alongside `-EnvironmentId` /
`-AllEnvironments` / `-InputCsv` that auto-resolves the tenant's Default environment
(`properties.environmentType -eq 'Default'`) from the Inventory API, so a single command line can
change (e.g. permanently cap at its own allocation) just that one environment without looking up its
GUID. Throws if the tenant has no environment flagged `Default`, or more than one.
- **Copilot Credit — Tenant Pool Draw**: new `-CreateAllocationIfMissing` switch on
`Set-PPXCopilotCreditTenantPoolDraw`. An environment with no Copilot Credit allocation surface at all
(licensing `GET` returns HTTP 404) was previously always reported `N/A (no allocation surface)` and
skipped. With this switch, such an environment instead gets a fresh `MCSMessages` allocation created
(`allocated = 0`, `Alert`/`PayGo`/`Deny` disabled, `TenantPool` set to the requested value), reported
as `WouldCreateAllocation` / `CreatedAllocation` — the same labels already used for the "allocation
record exists but has no `MCSMessages` entry" case. Confirmed live: `PATCH
licensing/allocationsByEnvironment` has upsert semantics — it creates the record (HTTP 200) rather
than 404ing when none exists. Off by default.
- **Copilot Credit — Tenant Pool Draw**: new `-ThrottleLimit` parameter (default `5`, also settable
via `CopilotCreditTenantPool.ThrottleLimit`) on `Set-PPXCopilotCreditTenantPoolDraw`. The licensing
API has no bulk/batch endpoint — every environment still needs its own `GET` and (with `-Apply`)
`PATCH` — so the per-environment read/plan/apply steps now run concurrently (via
`ForEach-Object -Parallel`) instead of one at a time, which is what actually speeds up a large
`-AllEnvironments` run (e.g. 200+ environments). Per-environment error isolation and the dry-run /
`-Apply` report are unchanged; only the ordering of rows in the CSV is no longer deterministic.
`-WhatIf` and `-Confirm` always fall back to the original one-environment-at-a-time loop (PowerShell
cannot show a `What if:` line or confirmation prompt from inside a parallel runspace), so
`-ThrottleLimit` only has an effect on a plain `-Apply` run.
- **Copilot Credit — Tenant Pool Draw**: read-back verification after `-Apply`. After each accepted
`PATCH`, the new `Confirm-PPXTenantPoolChange` reads the environment again (one re-read after
3 seconds if needed) and `TenantPoolDraw_After` now records the value the API returns instead of the
value the run meant to write. Because the licensing API can take up to ~15 minutes to replicate, a
read-back that still shows the old value is reported as `Pending (read-back: …)` rather than as an
error; a failed read-back gives `Unverified`. The `.limitations.txt` run summary adds a read-back
tally (verified / not yet visible / could not be read). Adds one `GET` per changed environment only.

### Changed

- **Agent Governance Baseline**: the tool README's status line now matches the root README
(*Production tested*) and no longer lists owner resolution as missing — `OwnerName` / `OwnerUPN` /
`OwnerAccountStatus` are resolved via Microsoft Graph since 0.1.0. Only `PremiumConnectorCount` and
`HasZeroDlpCoverage` remain blank.
- **BREAKING**: **Copilot Credit — Tenant Pool Draw** now requires **PowerShell 7.0+**
(`ForEach-Object -Parallel`, used for the new concurrent processing). Windows PowerShell 5.1 is no
longer supported by this tool.

- **Copilot Credit — Tenant Pool Draw** status promoted from *Dev in Progress* to
*Production tested*, based on dry runs against a real 20+ environment tenant (all `Action` outcomes
observed) and the `-CreateAllocationIfMissing` dry-run path and underlying PATCH upsert behaviour both
confirmed live. `-Apply` itself (via this cmdlet) and the `TenantPoolLockedByPolicy` path remain
unexercised in production — see the tool's own README status note.
- **Copilot Credit — Tenant Pool Draw**: a tenant-wide `-AllEnvironments -Apply` run with concurrent
processing has now completed against a live 25-environment tenant (3 `Changed`, 19 `NoChange`,
3 `N/A (no allocation surface)`, no errors). Status notes in the tool's README and solution document
updated; `-Apply` with `-CreateAllocationIfMissing`, the new read-back step, and the
`TenantPoolLockedByPolicy` path remain unexercised live.

### Fixed

- **Copilot Credit — Tenant Pool Draw**: on HTTP 429 the server's `Retry-After` was never used, so
every retry waited the default 5 seconds. PowerShell 7's response headers have no string indexer,
so the value now comes from the typed `Headers.RetryAfter` (seconds or a date). Fixed in the
licensing GET and PATCH and in the new group-rule lookup.
- **Copilot Credit — Tenant Pool Draw**: the post-PATCH read-back counted a `Default (True) - …`
label (no `TenantPool` rule visible yet) as verified. It is now `Pending (read-back: …)`, so the
read-back tally adds up.
- **Copilot Credit — Tenant Pool Draw**: every licensing call in a default (concurrent) run failed
with `Invalid URI: The hostname could not be parsed.`, so every environment was reported
`Error (read)`. The API URL and api-version were `$script:` variables set at the top of the
`Get-/Set-PPXEnvironmentCreditAllocation.ps1` files, outside the functions; the
`ForEach-Object -Parallel` runspaces rebuild only the function bodies, so the URL was empty there.
The constants now live inside the functions. The same fix is applied to
`Get-PPXPowerPlatformToken` (token resource URL), which would otherwise have failed on a mid-run
401 token refresh. `-WhatIf` / `-Confirm` runs (sequential) were not affected. See
[ADR-0007](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/docs/decisions/0007-parallel-runspaces-and-script-scope.md).
- **Copilot Credit — Tenant Pool Draw**: the console no longer prints the target-count line twice,
and the printed report and `.limitations.txt` paths are now clean absolute paths (previously
`...\private\..\..\..\reports\...`; a relative `-OutputPath` now resolves against the current
PowerShell location).

### Removed

- Duplicate copies of ADR-0001 … ADR-0006 in the `docs/` root. They were identical to the files in
`docs/decisions/`, which is where every link points. The CHANGELOG intro link to the decision
records, which pointed at a non-existent `docs/decisions/README.md`, now points to the index in
`README.md`.

## [0.1.0] — 2026-09-13

First tagged release. This release officially covers **Agent Governance Baseline**, which is
production-tested. **Custom Connector Usage** and **Copilot Credit — Tenant Pool Draw** ship in the
same tag but are early-stage previews (Experimental and Dev in Progress respectively) — not part of
what this release considers ready for use. See the status table in [README.md](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/README.md#tools).

### Added

- `Get-PPXAgentGovernanceBaseline` / `Connect-PPXInventoryApi`: authenticated query against the Power
Platform Inventory API. See
[ADR-0001](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/docs/decisions/0001-inventory-api-request-contract.md).
- Authentication via `Az.Accounts` (`Connect-AzAccount` + `Get-AzAccessToken`), including
device-code sign-in for the VS Code debugger. See
[ADR-0002](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/docs/decisions/0002-authentication-az-accounts.md).
- Shared settings system (`ppx.settings.psd1`, `tools/_shared/Get-PPXSettings.ps1`) with
parameter → tool section → `Common` → default precedence.
- **Owner identity resolution** (`Resolve-PPXOwnerIdentity.ps1`): batch-resolves `ownerId` via
Microsoft Graph, populating `OwnerName` / `OwnerUPN` / `OwnerAccountStatus`. See
[ADR-0004](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/docs/decisions/0004-owner-resolution-and-managed-agent-placeholder.md).
- gitleaks secret scanning (CI workflow + pre-commit hook) and a new `CONTRIBUTING.md`.
- Agent Governance Baseline: `-MaxPages`, `-OutputPath`, `-ExportReport` parameters.
- Agent Governance Baseline schema expanded from 46 to 51 confirmed columns against a live tenant
response, then trimmed to 43 after reviewing for low-value/redundant columns.
- `.vscode/launch.json` debug configuration and `Debug-GovernanceBaseline.ps1` harness.
- `.gitignore` rules for local settings files and debug harnesses.
- `README.md`, `SETTINGS.md`, this `CHANGELOG.md`.

### Added — Experimental / preview tools (not production-tested)

- **Copilot Credit: Tenant Pool Draw** (`Set-PPXCopilotCreditTenantPoolDraw`) — *Dev in Progress*:
sets the `TenantPool` draw option per environment or in bulk. Dry-run by default, `-InputCsv`
review-then-apply workflow, policy-lock detection. First PPX tool that writes.
- **Custom Connector Usage** (`Get-PPXCustomConnectorUsage`) — *Experimental*: tenant-wide report of
custom connectors per environment. See
[ADR-0005](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/docs/decisions/0005-custom-connector-usage-data-sources.md).

### Changed

- Agent Governance Baseline: environment join moved from a server-side Inventory API join to a
client-side join against a separate environment lookup. See
[ADR-0003](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/docs/decisions/0003-pagination-strategy.md).
- Per-tool solution descriptions moved from the repo root into each tool's own folder (e.g.
`PPXAgentGovernanceBaseline.md` → `tools/agent-governance-baseline/`). Section anchors and
cross-links updated; historical changelog entries keep the old paths.

### Fixed

- Token refresh in `Connect-PPXInventoryApi.ps1` now retries per page instead of once per run, so a
large-tenant pull spanning multiple token lifetimes no longer aborts partway through.
- Owner resolution no longer mislabels ids from successful Graph batches as `GraphError` after an
unrelated batch fails; failures are now tracked per chunk.
- A failed token refresh inside owner resolution now degrades just that batch to `GraphError` instead
of aborting the whole report.
- A Graph outage now warns once per run instead of once per 1000-id batch.
- Environment-lookup truncation is now recorded in the `.limitations.txt` sidecar, not just printed
as a console warning.
- Agent Governance Baseline: Microsoft Graph errors during owner resolution (token acquisition
failure, a mid-run token refresh failure, a failed `getByIds` batch) are now recorded in the
`.limitations.txt` sidecar too, not just printed as a console warning. `Resolve-PPXOwnerIdentity` now
returns `{ Lookup; Errors }` instead of the lookup dictionary alone.
- Whitespace-only `ownerId` / `environmentId` values are now treated as blank
(`[string]::IsNullOrWhiteSpace`), consistent with the resolvers.
- `Get-PPXSettings.ps1` no longer discards an explicit `$false` setting as "unset" (PowerShell
treats `$false -eq 0` as true, which previously matched the drop condition).
- Managed agents (e.g. `D365 Sales - Data Enrichment`) now get an explicit owner placeholder instead
of a blank or a misleading `NotFound`. See
[ADR-0004](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/docs/decisions/0004-owner-resolution-and-managed-agent-placeholder.md).
- `Get-PPXNestedValue.ps1` no longer throws on a genuinely-missing nested object (`[AllowNull()]` was
missing on a mandatory parameter).
- Large-tenant runs no longer silently cap at 1,000 rows or crash on token expiry mid-run. See
[ADR-0003](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/docs/decisions/0003-pagination-strategy.md).
- Custom Connector Usage: fixed runaway paging, added a non-progress guard, and added 401 retry
handling. See [ADR-0005](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/docs/decisions/0005-custom-connector-usage-data-sources.md).

### Documentation

- `README.md` reoriented as a general overview; `SETTINGS.md` rewritten with the settings model,
precedence order, and an authentication troubleshooting table.
- Stale references to `skipToken` paging, un-implemented owner resolution, and outdated column
counts corrected across `.ps1` help text and `PPXAgentGovernanceBaseline.md`.

### Known limitations (documented, not changed)

- Connector-tier resolution and the DLP-coverage flag are not implemented yet; those columns are
blank in every Agent Governance Baseline row for now.
- Offset-paging can silently skip a record if the agent set changes mid-run — accepted, because
`skipToken` doesn't work for this API/query. See
[ADR-0003](https://github.com/MikkoKoskinen/ppx-agent-admin-tools/blob/main/docs/decisions/0003-pagination-strategy.md).
- The connectivity API `$filter=environment eq '{id}'` contract is based on community reports, not
an official Microsoft sample; a full-coverage confirming run is still pending.
- `tools/_shared/` extraction of duplicated auth/paging code (currently copied per tool) is a
tracked follow-up.