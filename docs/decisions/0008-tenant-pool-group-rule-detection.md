# 0008 — Tenant Pool Draw: detecting the environment-group "Draw from tenant credit pool" rule

**Status:** Resolved · **First landed:** post-0.1.0

## Context

An environment group can publish the rule **"Cost controls - Draw from tenant credit pool"**. The
group then manages the "Draw from the available capacity in my tenant" setting (the `TenantPool`
enforcement rule) for every environment in it. The Power Platform admin center shows "This
environment is part of a group and this setting is managed there", and
`PATCH /licensing/allocationsByEnvironment` is rejected with `TenantPoolLockedByPolicy`.

`Set-PPXCopilotCreditTenantPoolDraw` only learned about this from that write error. So it happened
only with `-Apply`, and only when a change was attempted. A dry run showed `WouldChange` for an
environment that could not be changed, and the CSV never said which environments the group managed.

## What we found

We ran two read-only probes against a live tenant with two governed groups and two groups without
the rule, and compared what each API returns for them.

Ruled out:

- **Licensing allocation** (`GET /licensing/allocationsByEnvironment/{id}`): no lock flag and no
  `ruleData`. Governed and ungoverned environments look the same. The .NET SDK model
  (`AllocationEnforcementRule`: `Enabled`, `RuleType`, `RuleData`) has nothing more either.
- **Environment-group rule sets** (`GET /governance/environmentGroups/{groupId}/ruleSets`): returns
  sharing / solution-checker rule sets, but not the cost-control rule. The documented rule-set type
  enum has no cost-control value.
- **Environment-level policy assignments**
  (`GET /governance/ruleBasedPolicies/environments/{envId}/assignments`): the "Synced Environment
  Policy (from Environment Group)" copies hold only connector rules, and they don't line up with the
  governed groups.

Found:

- **`GET /governance/ruleBasedPolicies`** (api-version `2024-10-01`) lists every rule-based policy in
  the tenant **with its `ruleSets[]`**.
- **`GET /governance/ruleBasedPolicies/environmentGroups/{groupId}/assignments`** gives each group's
  assigned policy IDs.
- The policy assigned to each governed group has a rule set with id
  **`CostControlsDrawFromTenantCreditPool`** and `inputs = { "DrawFromTenantCreditPool": <bool> }`.
  The value matched what the admin center showed for both groups. No policy assigned to the two other
  groups has that rule set.

## Decision

- New `Get-PPXGroupTenantPoolRule` runs once, before the per-environment loop: one policy-list call,
  plus one assignments call for each distinct environment group of the targets. It is not run when
  no target is in a group.
- Two new CSV columns: `GroupRuleGoverned` (`True` / `False` / `Unknown`) and `GroupRuleValue`.
- For a governed environment whose current value differs from the request, the action is
  `Skipped (locked by policy)` in dry run and `-Apply` alike, and no `PATCH` is sent. This is the
  label the write error already used, so existing report filters keep working. `-Force` does not
  override it, because the API would reject the write anyway. An environment already at the
  requested value stays `NoChange`, with a note in `Detail`.
- The `TenantPoolLockedByPolicy` write-error handling stays in place as the fallback.

## Consequences

- `CostControlsDrawFromTenantCreditPool` is not documented by Microsoft. If it is renamed, governed
  groups read as `False` and the tool falls back to the old behaviour (write error on `-Apply`). If
  the governance calls fail, the affected rows read `Unknown`; the run still continues.
- A run now makes up to 1 + *(number of groups)* extra GET calls. This is negligible next to the
  per-environment licensing calls.
- The rule is read at the start of the run. A group rule published during the run is still caught
  by the write-error fallback.
- The probe used for this investigation (`Debug-TenantPoolGroupRules.ps1`) is a git-ignored debug
  harness, and its saved responses contain tenant data. Neither is committed.
