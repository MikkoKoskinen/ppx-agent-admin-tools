# 0007 — Parallel runspaces: functions must not depend on script-scope variables

**Status:** Resolved · **First landed:** post-0.1.0

## Context

`Set-PPXCopilotCreditTenantPoolDraw` processes environments concurrently with
`ForEach-Object -Parallel`. Each parallel runspace starts empty, so the entry point captures the
private functions as source text (`(${function:Name}).ToString()`) and rebuilds them inside each
runspace with `[scriptblock]::Create(...)`. Re-dot-sourcing the `.ps1` files in each runspace
instead races on PowerShell's internal script-parse cache and intermittently throws
"same key already added".

## What we found

Every licensing call in a default (parallel) run failed with
`Invalid URI: The hostname could not be parsed.` — for every environment, both dry run and
`-Apply`. No Microsoft API change was involved.

`Get-PPXEnvironmentCreditAllocation.ps1` and `Set-PPXEnvironmentCreditAllocation.ps1` defined the
API base URL and api-version as `$script:` variables at the top of the file, **outside** the
function. `ToString()` on a function returns only the function body, so those assignments never
reached the parallel runspaces. There `$script:PPXLicensingApiBaseUri` was `$null`, and the request
URI became `/<environmentId>?api-version=` — a relative URI with no host.

`-WhatIf` / `-Confirm` runs were not affected: they use the sequential loop in the parent scope,
where the dot-sourced files had set the variables. `Get-PPXPowerPlatformToken` had the same
pattern (`$script:PPXPowerPlatformResourceUrl`), which would only have shown up on a mid-run token
refresh after an HTTP 401.

## Decision

- Constants a function needs (API base URLs, api-versions, resource URLs) are defined **inside**
  the function body, not at script scope in its `.ps1` file.
- Any function rebuilt in a parallel runspace must be self-contained: it may use only its
  parameters, its own locals, other functions that are also rebuilt in the runspace, and values
  passed in with `$using:`.
- A new private function used inside the parallel block must be added to the list of
  `$fn*Src` captures and rebuilt in the runspace (as done for `Confirm-PPXTenantPoolChange`).

## Consequences

The other tools (`agent-governance-baseline`, `agent-sharepoint-connections`,
`custom-connector-usage`) still use script-scope constants. That is safe today because none of them
use `ForEach-Object -Parallel`; if one adopts it, the same rule applies to every function it
rebuilds in the runspaces.

A test that rebuilds a function from its source text inside `ForEach-Object -Parallel` (with
`Invoke-RestMethod` stubbed) catches this class of bug without a live tenant.
