#Requires -Version 7.0

function Set-PPXCopilotCreditTenantPoolDraw {
    <#
    .SYNOPSIS
        Sets the Copilot Credit "Draw from the available capacity in my tenant" option (the TenantPool
        enforcement rule on the MCSMessages currency allocation) to $true or $false for all or
        selected Power Platform environments. Dry run by default; -Apply writes.
    .DESCRIPTION
        Third tool in the PPX collection and the first that writes. Same shape and approach as the
        other tools: delegated Az token -> Power Platform API -> shape -> CSV plus a .limitations.txt
        sidecar. See PPXCopilotCreditTenantPool.md (in this tool's folder) for the full design.

        Per environment:
          1. GET  https://api.powerplatform.com/licensing/allocationsByEnvironment/{id}
             -- the current MCSMessages allocation + enforcement rules.
          2. Resolve the minimal change: flip ONLY the TenantPool rule to -DrawFromTenantCapacity,
             carrying `allocated` and every other rule (Alert / PayGo / Deny) through unchanged. If
             the environment is already at the desired value, it is left alone (unless -Force).
          3. If -Apply: PATCH https://api.powerplatform.com/licensing/allocationsByEnvironment with
             that read-modify-write body. Without -Apply nothing is written -- the run is a dry run
             that still produces the full before/after report.

        An environment governed by a published environment-group rule for this setting cannot be
        changed (the API returns TenantPoolLockedByPolicy); it is recorded as
        "Skipped (locked by policy)" and the run continues. An environment with no allocation surface
        (HTTP 404) is recorded as "N/A (no allocation surface)" and never written -- UNLESS
        -CreateAllocationIfMissing is given, in which case a new MCSMessages allocation is created for
        it (allocated=0, Alert/PayGo/Deny disabled, TenantPool=-DrawFromTenantCapacity), reported as
        WouldCreateAllocation / CreatedAllocation. Confirmed against the live API: PATCHing a
        currency allocation for an environment that has never had one creates it (HTTP 200, upsert
        semantics) rather than 404ing.

        Runtime values default from the shared settings file (ppx.settings.psd1, section
        'CopilotCreditTenantPool', falling back to 'Common'); an explicit parameter overrides the
        file. The change intent -- -DrawFromTenantCapacity, -EnvironmentId / -AllEnvironments /
        -DefaultEnvironment / -InputCsv, -Apply -- is never taken from the settings file.

        Review-then-apply workflow: run once as a dry run (e.g. -AllEnvironments) to get the
        CopilotCreditTenantPool_<timestamp>.csv, delete every row you do NOT want changed (in Excel
        or any editor), then feed that trimmed file back with -InputCsv <file> -Apply. Only the
        environments still listed are touched. If you also want different values per environment,
        edit the DesiredValue column (TRUE / FALSE) and omit -DrawFromTenantCapacity.
    .PARAMETER DrawFromTenantCapacity
        The value to set. $true = the environment keeps drawing from unallocated tenant capacity
        after its own allocation is exhausted (or when it has none). $false = the environment is
        capped at its own allocation.

        Required UNLESS -InputCsv is given and every row in that file has a DesiredValue cell. When
        both are supplied, this parameter wins and is applied to every listed environment.
    .PARAMETER EnvironmentId
        One or more environment GUIDs to change. Exactly one of -EnvironmentId / -AllEnvironments /
        -DefaultEnvironment / -InputCsv must be given -- this tool never changes every environment
        implicitly.
    .PARAMETER AllEnvironments
        Target every environment in the tenant (from the Inventory API environment list).
    .PARAMETER DefaultEnvironment
        Target only the tenant's Default environment -- resolved automatically from the Inventory API
        environment list (properties.environmentType -eq 'Default'), so you don't need to look up or
        pass its GUID. A single-call way to change (or exclude from a broader sweep by process, e.g.
        run this separately) just the Default environment's tenant-pool draw setting, e.g. to
        permanently cap it at its own allocation while managing every other environment normally.
        Throws if the tenant has no environment flagged Default, or (unexpectedly) more than one.
    .PARAMETER InputCsv
        Path to a CSV whose 'EnvironmentId' column lists the environments to target -- typically a
        dry-run report (CopilotCreditTenantPool_<timestamp>.csv) trimmed to just the rows you want
        applied. Any other columns are ignored except an optional 'DesiredValue' column (TRUE /
        FALSE), which is used as the per-environment target value when -DrawFromTenantCapacity is
        omitted. Blank EnvironmentId rows are skipped; duplicates are de-duplicated (first wins).
        Mutually exclusive with -EnvironmentId / -AllEnvironments / -DefaultEnvironment.
    .PARAMETER Apply
        Actually write the change. Without it the run is a DRY RUN: every environment is read and the
        report is produced with WouldChange / WouldCreateAllocation / NoChange actions, but nothing
        is PATCHed.
    .PARAMETER Force
        Also PATCH environments already at the desired value (re-assert it). Default: such
        environments are reported as NoChange and skipped.
    .PARAMETER CreateAllocationIfMissing
        For an environment with no Copilot Credit allocation surface (licensing GET returns HTTP 404):
        instead of reporting "N/A (no allocation surface)" and skipping it, create a new MCSMessages
        allocation for it -- allocated=0, TenantPool=-DrawFromTenantCapacity, Alert/PayGo/Deny all
        disabled -- via the same PATCH endpoint (confirmed to upsert: it creates the record rather than
        404ing). Reported as WouldCreateAllocation (dry run) / CreatedAllocation (-Apply). Default:
        $false, so a run never silently starts allocating credits to environments that have none today.
    .PARAMETER TenantId
        Entra tenant ID. Required -- here, or Common.TenantId / CopilotCreditTenantPool.TenantId in
        ppx.settings.psd1. No tenant is ever baked into the repo.
    .PARAMETER Top
        Inventory API page size for the environment list (rows per request, 1-1000). Does not cap the
        total -- skipToken paging retrieves everything. Only relevant with -AllEnvironments.
    .PARAMETER MaxPages
        Cap on Inventory API pages for the environment list. 0 (default) = retrieve everything. A
        small value gives a quick partial pull while testing; the environment list is then flagged
        INCOMPLETE.
    .PARAMETER ThrottleLimit
        How many target environments are read/planned/PATCHed concurrently. Default 5. The licensing
        API has no bulk endpoint -- every environment still needs its own GET and (with -Apply) PATCH
        call, so this is what actually speeds up a large -AllEnvironments run. Higher values finish
        faster but raise the chance of HTTP 429 throttling from the licensing API (already retried
        with backoff, so a 429 costs time, not correctness). Requires PowerShell 7+
        (ForEach-Object -Parallel). Ignored when -WhatIf or -Confirm is given -- those always run
        sequentially, one environment at a time, because $PSCmdlet.ShouldProcess cannot write a
        "What if:" line or show a confirmation prompt from inside a parallel runspace.
    .PARAMETER UseDeviceAuthentication
        Device-code sign-in instead of the interactive browser prompt (needed under the VS Code
        debugger).
    .PARAMETER OutputPath
        Folder to auto-name a timestamped CSV into, or a full path ending in .csv. Defaults to the
        settings file, then the repo-root reports\ folder (git-ignored).
    .PARAMETER ExportReport
        Whether to write the CSV + sidecar. Defaults to $true; $false returns the rows in memory only.
    .EXAMPLE
        Set-PPXCopilotCreditTenantPoolDraw -DrawFromTenantCapacity $false -AllEnvironments
        DRY RUN across every environment: reports which environments would have tenant-pool draw
        turned off. Nothing is written.
    .EXAMPLE
        Set-PPXCopilotCreditTenantPoolDraw -DrawFromTenantCapacity $false -AllEnvironments -Apply
        Turns OFF "Draw from the available capacity in my tenant" for every environment in the tenant.
    .EXAMPLE
        Set-PPXCopilotCreditTenantPoolDraw -DrawFromTenantCapacity $false -DefaultEnvironment -Apply
        Single-line call that turns OFF tenant-pool draw for just the tenant's Default environment --
        its GUID is resolved automatically, nothing else is touched.
    .EXAMPLE
        Set-PPXCopilotCreditTenantPoolDraw -DrawFromTenantCapacity $true -EnvironmentId 11111111-1111-1111-1111-111111111111,22222222-2222-2222-2222-222222222222 -Apply
        Turns the option back ON for two named environments.
    .EXAMPLE
        Set-PPXCopilotCreditTenantPoolDraw -DrawFromTenantCapacity $false -AllEnvironments -Apply -Confirm
        Same as the tenant-wide apply, but prompts for confirmation per environment.
    .EXAMPLE
        # 1. dry run -> review -> trim the CSV to the rows you want, then:
        Set-PPXCopilotCreditTenantPoolDraw -DrawFromTenantCapacity $false -InputCsv .\reports\CopilotCreditTenantPool_20260909-140000.csv -Apply
        Applies the change only to the environments still listed in the (edited) dry-run report.
    .EXAMPLE
        Set-PPXCopilotCreditTenantPoolDraw -InputCsv .\targets.csv -Apply
        Per-environment values taken from each row's DesiredValue column (TRUE / FALSE).
    .EXAMPLE
        Set-PPXCopilotCreditTenantPoolDraw -DrawFromTenantCapacity $false -AllEnvironments -CreateAllocationIfMissing
        DRY RUN including environments with no allocation surface today: those rows show
        WouldCreateAllocation instead of N/A (no allocation surface). Nothing is written yet -- as
        with every other example above, -Apply is a separate, required switch for this (or any) call
        to actually write anything; add it to make the change real:
        Set-PPXCopilotCreditTenantPoolDraw -DrawFromTenantCapacity $false -AllEnvironments -CreateAllocationIfMissing -Apply
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    param(
        [bool] $DrawFromTenantCapacity,

        [string[]] $EnvironmentId,

        [switch] $AllEnvironments,

        [switch] $DefaultEnvironment,

        [string] $InputCsv,

        [switch] $Apply,

        [switch] $Force,

        [switch] $CreateAllocationIfMissing,

        [string] $TenantId,

        [int] $Top,

        [int] $MaxPages,

        [int] $ThrottleLimit,

        [switch] $UseDeviceAuthentication,

        [string] $OutputPath,

        [bool] $ExportReport = $true
    )

    . (Join-Path $PSScriptRoot '..\_shared\Get-PPXSettings.ps1')

    $privatePath = Join-Path $PSScriptRoot 'private'
    Get-ChildItem -Path $privatePath -Filter '*.ps1' | ForEach-Object { . $_.FullName }

    # Captured as source TEXT (not ScriptBlock objects -- ForEach-Object -Parallel's $using: scope
    # explicitly rejects passed-in scriptblock variables) so each parallel runspace below can
    # reconstruct these functions locally via [scriptblock]::Create(...) without re-dot-sourcing the
    # .ps1 files concurrently, which races on PowerShell's internal script-parse cache and can throw
    # spurious "same key already added" errors under load.
    $fnGetAllocationSrc = (${function:Get-PPXEnvironmentCreditAllocation}).ToString()
    $fnResolveChangeSrc = (${function:Resolve-PPXTenantPoolChange}).ToString()
    $fnSetAllocationSrc = (${function:Set-PPXEnvironmentCreditAllocation}).ToString()
    $fnConvertRowSrc    = (${function:ConvertTo-PPXTenantPoolRow}).ToString()
    $fnNestedValueSrc   = (${function:Get-PPXNestedValue}).ToString()
    $fnTokenSrc         = (${function:Get-PPXPowerPlatformToken}).ToString()
    $fnConfirmSrc       = (${function:Confirm-PPXTenantPoolChange}).ToString()

    # Fall back to the shared settings file for any parameter not passed explicitly.
    $settings = Get-PPXSettings -Section 'CopilotCreditTenantPool'
    if (-not $PSBoundParameters.ContainsKey('TenantId') -and $settings.TenantId) { $TenantId = $settings.TenantId }
    if (-not $PSBoundParameters.ContainsKey('Top') -and $settings.Top) { $Top = $settings.Top }
    if (-not $PSBoundParameters.ContainsKey('MaxPages') -and $settings.MaxPages) { $MaxPages = $settings.MaxPages }
    if (-not $PSBoundParameters.ContainsKey('ThrottleLimit') -and $settings.ThrottleLimit) { $ThrottleLimit = $settings.ThrottleLimit }
    if (-not $ThrottleLimit -or $ThrottleLimit -lt 1) { $ThrottleLimit = 5 }
    if (-not $PSBoundParameters.ContainsKey('UseDeviceAuthentication') -and $settings.UseDeviceAuthentication) {
        $UseDeviceAuthentication = [bool] $settings.UseDeviceAuthentication
    }
    if (-not $PSBoundParameters.ContainsKey('OutputPath') -and $settings.OutputPath) { $OutputPath = $settings.OutputPath }
    # ExportReport defaults to $true, so an explicit $false in settings must win over that default.
    if (-not $PSBoundParameters.ContainsKey('ExportReport') -and $settings.ContainsKey('ExportReport')) {
        $ExportReport = [bool] $settings.ExportReport
    }

    # --- target selection guard ---------------------------------------------------------------
    $targetModes = @()
    if ($AllEnvironments)          { $targetModes += '-AllEnvironments' }
    if ($EnvironmentId)            { $targetModes += '-EnvironmentId' }
    if ($DefaultEnvironment)       { $targetModes += '-DefaultEnvironment' }
    if ($PSBoundParameters.ContainsKey('InputCsv') -and $InputCsv) { $targetModes += '-InputCsv' }

    if ($targetModes.Count -gt 1) {
        throw "Specify exactly one of -EnvironmentId, -AllEnvironments, -DefaultEnvironment, or -InputCsv (got: $($targetModes -join ', '))."
    }
    if ($targetModes.Count -eq 0) {
        throw @'
No target environments. This tool never changes every environment implicitly -- choose one:

  -EnvironmentId <guid>[,<guid>...]   change only the listed environment(s)
  -AllEnvironments                    change every environment in the tenant
  -DefaultEnvironment                 change only the tenant's Default environment (auto-resolved)
  -InputCsv <path>                    change only the environments listed in a CSV
                                      (e.g. a dry-run report trimmed to the rows you want)

Add -Apply to actually write. Without -Apply the run is a DRY RUN (reads + report only).
'@
    }

    # -DrawFromTenantCapacity is required unless -InputCsv supplies a per-row DesiredValue for
    # every target (validated below, after the CSV is read).
    $desiredBound = $PSBoundParameters.ContainsKey('DrawFromTenantCapacity')
    if (-not $desiredBound -and $targetModes -notcontains '-InputCsv') {
        throw 'Specify -DrawFromTenantCapacity $true or $false (only optional when -InputCsv provides a DesiredValue column for every row).'
    }

    if (-not $TenantId) {
        throw @'
No tenant ID configured. This tool never ships with a tenant baked in -- set your own:

  1. Copy  ppx.settings.example.psd1  to  ppx.settings.psd1  (repo root; git-ignored), then
     set  Common.TenantId  to your Entra tenant ID.
  -- or --
  2. Pass it explicitly:  Set-PPXCopilotCreditTenantPoolDraw ... -TenantId <guid>
'@
    }

    $mode = if ($Apply) { 'Apply' } else { 'DryRun' }

    # Per-environment desired value. When -DrawFromTenantCapacity is bound it applies to every
    # target; otherwise each value comes from the input CSV's DesiredValue column ($perRowDesired,
    # populated below).
    $perRowDesired = @{}
    $desiredLabel  = if ($desiredBound) { "$([bool] $DrawFromTenantCapacity)" } else { "per-environment (input CSV 'DesiredValue' column)" }

    Write-Host ("Mode: {0}. Desired 'Draw from the available capacity in my tenant' (MCSMessages TenantPool rule): {1}." -f $mode, $desiredLabel)
    if (-not $Apply) {
        Write-Warning 'DRY RUN -- no changes will be written. Re-run the same command with -Apply to make changes.'
    }

    # One delegated token for every call below; the factory is passed down so a long multi-environment
    # run can refresh on a 401. It must stay a plain scriptblock (NOT .GetNewClosure()) so it can
    # still see the dot-sourced Get-PPXPowerPlatformToken; $TenantId / $UseDeviceAuthentication
    # resolve by dynamic scope when it is invoked from a sub-function of this one.
    $tokenFactory = { Get-PPXPowerPlatformToken -TenantId $TenantId -UseDeviceAuthentication:$UseDeviceAuthentication }
    $token = & $tokenFactory

    # --- environment list (Inventory API) -- names/detail + the -AllEnvironments target set ---
    $paging = @{}
    if ($Top) { $paging['Top'] = $Top }
    if ($MaxPages) { $paging['MaxPages'] = $MaxPages }

    Write-Host '..listing environments (Inventory API).'
    $orderby = [ordered]@{ '$type' = 'orderby'; FieldNamesAscDesc = [ordered]@{ 'tostring(properties.createdAt)' = 'desc'; 'name' = 'asc' } }
    $envClauses = @(
        [ordered]@{ '$type' = 'where'; FieldName = 'type'; Operator = '=='; Values = @("'microsoft.powerplatform/environments'") }
        $orderby
    )
    $envInventory = Connect-PPXInventoryApi -Clauses $envClauses -AccessToken $token -TokenFactory $tokenFactory @paging
    $environments = @($envInventory.data)
    Write-Host "  $($environments.Count) environment(s) in tenant."

    $detailById = @{}
    foreach ($e in $environments) {
        $id = [string] (Get-PPXNestedValue $e 'name' -Default '')
        if ($id) { $detailById[$id] = $e }
    }

    # --- resolve the target list -----------------------------------------------------------------
    $targetsSource = ''
    if ($AllEnvironments) {
        $targets = @($detailById.Keys)
        $targetsSource = '-AllEnvironments (tenant inventory)'
        if ($envInventory.resultTruncated) {
            Write-Warning 'Environment list is INCOMPLETE (Inventory paging truncated). Some environments will be missed. Re-run without -MaxPages.'
        }
    }
    elseif ($DefaultEnvironment) {
        $defaultIds = @($detailById.Keys | Where-Object {
                (Get-PPXNestedValue $detailById[$_] 'properties.environmentType' -Default '') -eq 'Default'
            })
        if ($defaultIds.Count -eq 0) {
            throw 'No environment in this tenant is flagged as the Default environment (properties.environmentType -eq ''Default'') -- nothing to target.'
        }
        if ($defaultIds.Count -gt 1) {
            throw "Expected exactly one Default environment but found $($defaultIds.Count): $($defaultIds -join ', '). Use -EnvironmentId to target one explicitly."
        }
        $targets = @($defaultIds)
        $targetsSource = '-DefaultEnvironment (auto-resolved)'
        $defName = [string] (Get-PPXNestedValue $detailById[$defaultIds[0]] 'properties.displayName' -Default $defaultIds[0])
        Write-Host "  Default environment resolved: '$defName' ($($defaultIds[0]))."
    }
    elseif ($targetModes -contains '-InputCsv') {
        if (-not (Test-Path -LiteralPath $InputCsv)) { throw "Input CSV not found: $InputCsv" }
        $csvTargets = @(Import-PPXTargetCsv -Path $InputCsv)
        $targets = @($csvTargets | ForEach-Object { $_.EnvironmentId })
        foreach ($ct in $csvTargets) {
            if ($null -ne $ct.DesiredValue) { $perRowDesired[$ct.EnvironmentId] = [bool] $ct.DesiredValue }
        }
        $targetsSource = "-InputCsv $InputCsv"
        Write-Host "  $($targets.Count) environment(s) listed in $InputCsv$(if ($perRowDesired.Count) { "; $($perRowDesired.Count) with a per-row DesiredValue" })."
        foreach ($t in $targets) {
            if (-not $detailById.ContainsKey($t)) {
                Write-Warning "Environment $t (from CSV) not found in the tenant inventory; the licensing call will still be attempted."
            }
        }
    }
    else {
        $targets = @($EnvironmentId | ForEach-Object { "$_".Trim() } | Where-Object { $_ } | Select-Object -Unique)
        $targetsSource = '-EnvironmentId'
        foreach ($t in $targets) {
            if (-not $detailById.ContainsKey($t)) {
                Write-Warning "Environment $t not found in the tenant inventory; the licensing call will still be attempted."
            }
        }
    }

    # Now that any CSV is read, finish the "desired value is required" check.
    if (-not $desiredBound) {
        $missingDesired = @($targets | Where-Object { -not $perRowDesired.ContainsKey($_) })
        if ($missingDesired.Count -gt 0) {
            throw ("-DrawFromTenantCapacity was not given and the input CSV has no usable DesiredValue (TRUE/FALSE) for {0} of {1} environment(s), e.g. {2}. Add -DrawFromTenantCapacity `$true|`$false, or fill the DesiredValue column for every row." -f `
                $missingDesired.Count, $targets.Count, ($missingDesired | Select-Object -First 3) -join ', ')
        }
    }

    if ($targets.Count -eq 0) {
        Write-Warning 'No target environments resolved. Nothing to do.'
        return @()
    }

    # --- environment-group "Draw from tenant credit pool" rule ---------------------------------
    # A published group rule makes the environment-level TenantPool value read-only. Look it up
    # once per distinct group of the targets (one policy-list call + one call per group), so the
    # report shows it and governed environments are skipped up front -- in dry runs too.
    $groupRules = @{}
    $targetGroupIds = @($targets | ForEach-Object {
            if ($detailById.ContainsKey($_)) { [string] (Get-PPXNestedValue $detailById[$_] 'properties.environmentGroupId' -Default '') }
        } | Where-Object { $_ } | Select-Object -Unique)
    if ($targetGroupIds.Count -gt 0) {
        Write-Host '..reading environment-group rules (rule-based policies API).'
        $groupRules = Get-PPXGroupTenantPoolRule -GroupId $targetGroupIds -AccessToken $token -TokenFactory $tokenFactory
        $governedGroups = @($groupRules.Values | Where-Object { $_.Governed -eq $true }).Count
        $unknownGroups  = @($groupRules.Values | Where-Object { $null -eq $_.Governed }).Count
        Write-Host ("  {0} environment group(s); {1} with a published 'Draw from tenant credit pool' rule{2}." -f `
                $targetGroupIds.Count, $governedGroups, $(if ($unknownGroups) { "; $unknownGroups could not be read (GroupRuleGoverned = Unknown)" }))
    }

    # --- per-environment: read -> plan -> (apply) ---------------------------------------------
    # Every environment's GET/plan/PATCH is independent, so by default they run concurrently
    # (-ThrottleLimit, default 5) instead of one at a time -- the licensing API has no bulk
    # endpoint, so this client-side concurrency is what actually speeds up a large
    # -AllEnvironments run. EXCEPTION: $PSCmdlet.ShouldProcess throws a cross-thread
    # MethodInvocationException ("WriteObject ... cannot be called from outside ...") when it needs
    # to actually write a "What if:" line or show a confirmation prompt from inside a
    # ForEach-Object -Parallel runspace -- a documented PowerShell limitation, not something this
    # tool can work around while still using ShouldProcess per environment. So -WhatIf and -Confirm
    # fall back to the original fully sequential loop, where per-item ShouldProcess has always
    # worked; both are about careful, reviewed control rather than throughput, so losing
    # concurrency there is the right trade.
    $needsSequential = $WhatIfPreference -or $PSBoundParameters.ContainsKey('Confirm')

    Write-Host "..$($targets.Count) target environment(s); $mode $(if ($needsSequential) { '(sequential -- -WhatIf/-Confirm)' } else { "(ThrottleLimit=$ThrottleLimit)" })."

    if ($needsSequential) {
        $rows   = [System.Collections.Generic.List[object]]::new()
        $errors = @{}
        $i = 0
        foreach ($envId in $targets) {
            $i++
            $detail  = if ($detailById.ContainsKey($envId)) { $detailById[$envId] } else { $null }
            $envName = [string] (Get-PPXNestedValue $detail 'properties.displayName' -Default $envId)
            $rowDesired = if ($desiredBound) { [bool] $DrawFromTenantCapacity } else { [bool] $perRowDesired[$envId] }
            $groupId    = [string] (Get-PPXNestedValue $detail 'properties.environmentGroupId' -Default '')
            $groupRule  = if ($groupId -and $groupRules.ContainsKey($groupId)) { $groupRules[$groupId] } else { $null }
            Write-Progress -Activity "Copilot Credit tenant-pool draw ($mode)" -Status "$i / $($targets.Count) : $envName" -PercentComplete (($i / [Math]::Max($targets.Count, 1)) * 100)

            try {
                $current = Get-PPXEnvironmentCreditAllocation -EnvironmentId $envId -AccessToken $token -TokenFactory $tokenFactory
            }
            catch {
                $errors[$envId] = $_.Exception.Message
                $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $null `
                            -Action 'Error (read)' -Detail $_.Exception.Message -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                Write-Warning "  $envName : read failed -- $($_.Exception.Message)"
                continue
            }

            if ($null -eq $current -and -not $CreateAllocationIfMissing) {
                $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $null `
                            -Action 'N/A (no allocation surface)' `
                            -Detail 'Licensing GET returned HTTP 404 -- no Copilot Credit allocation surface for this environment. Pass -CreateAllocationIfMissing to create one.' `
                            -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                continue
            }

            $plan = Resolve-PPXTenantPoolChange -CurrentAllocation $current -EnvironmentId $envId -DesiredValue $rowDesired -Force:$Force

            # A published environment-group rule manages this setting: never PATCH (the API would
            # reject it with TenantPoolLockedByPolicy), in dry run and -Apply alike. -Force does
            # not override this.
            if ($groupRule -and $groupRule.Governed -eq $true) {
                $groupValue = if ($null -ne $groupRule.Value) { "$($groupRule.Value)" } else { 'unknown' }
                if ($plan.Action -eq 'NoChange' -or "$($plan.BeforeValue)" -eq "$rowDesired") {
                    $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                                -Action 'NoChange' -Detail "Already at the desired value. Managed by environment group rule (DrawFromTenantCreditPool=$groupValue)." `
                                -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                    continue
                }
                $plan.AfterValue = $plan.BeforeValue
                $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                            -Action 'Skipped (locked by policy)' `
                            -Detail "This environment is part of environment group $groupId, whose published rule 'Cost controls - Draw from tenant credit pool' (DrawFromTenantCreditPool=$groupValue) manages this setting. Change the group rule, or remove the environment from the group." `
                            -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                Write-Warning "  $envName : managed by environment-group rule (DrawFromTenantCreditPool=$groupValue) -- skipped."
                continue
            }

            if ($plan.Action -eq 'NoChange') {
                $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                            -Action 'NoChange' -Detail 'Already at the desired value.' -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                continue
            }

            if (-not $Apply) {
                $would = if ($plan.Action -eq 'Create') { 'WouldCreateAllocation' } else { 'WouldChange' }
                $note  = if ($plan.Action -eq 'Create') {
                    "No MCSMessages allocation exists; -Apply would create one with allocated=0 and TenantPool=$rowDesired."
                } else { '' }
                $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                            -Action $would -Detail $note -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                continue
            }

            $target = "environment '$envName' ($envId): 'Draw from tenant capacity' $($plan.BeforeValue) -> $rowDesired (allocated + Alert/PayGo/Deny unchanged)"
            if (-not $PSCmdlet.ShouldProcess($target, 'PATCH licensing/allocationsByEnvironment')) {
                $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                            -Action 'Skipped (declined)' -Detail '-WhatIf / declined at the confirmation prompt.' `
                            -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                continue
            }

            try {
                $null = Set-PPXEnvironmentCreditAllocation -Body $plan.PatchBody -AccessToken $token -TokenFactory $tokenFactory
            }
            catch {
                $msg = $_.Exception.Message
                if ($msg -like 'LOCKED_BY_POLICY:*') {
                    $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                                -Action 'Skipped (locked by policy)' -Detail $msg -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                    Write-Warning "  $envName : locked by an environment-group policy -- skipped."
                }
                else {
                    $errors[$envId] = $msg
                    $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                                -Action 'Error (write)' -Detail $msg -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                    Write-Warning "  $envName : write failed -- $msg"
                }
                continue
            }

            # Read back so TenantPoolDraw_After is what the service holds, not what we intended.
            $verify = Confirm-PPXTenantPoolChange -EnvironmentId $envId -DesiredValue $rowDesired -AccessToken $token -TokenFactory $tokenFactory
            $plan.AfterValue = $verify.AfterValue
            $done = if ($plan.Action -eq 'Create') { 'CreatedAllocation' } else { 'Changed' }
            $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                        -Action $done -Detail $verify.Detail -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
            if ($verify.Status -eq 'Verified') { Write-Host "  $envName : $done -- TenantPool=$($verify.AfterValue) (verified)" }
            else { Write-Warning "  $envName : $done -- $($verify.Detail)" }
        }
        Write-Progress -Activity "Copilot Credit tenant-pool draw ($mode)" -Completed
        $rowArray = $rows.ToArray()
    }
    else {
        # Rows/errors are collected into thread-safe collections since multiple runspaces write to
        # them at once. Neither -WhatIf nor -Confirm reaches this branch (see $needsSequential
        # above), so there is nothing for ShouldProcess to gate here -- -Apply alone never prompts
        # (ConfirmImpact = 'Medium' < the default ConfirmPreference), so the write proceeds directly.
        $concurrentRows   = [System.Collections.Concurrent.ConcurrentBag[object]]::new()
        $concurrentErrors = [System.Collections.Concurrent.ConcurrentDictionary[string, string]]::new()

        $targets | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
            $envId = $_

            # Each parallel runspace starts clean -- reconstruct this tool's private functions from
            # source text captured in the parent scope (see the $fn*Src variables above;
            # re-dot-sourcing the .ps1 files here instead would race on PowerShell's internal
            # script-parse cache and intermittently throw "same key already added" errors).
            ${function:Get-PPXEnvironmentCreditAllocation} = [scriptblock]::Create($using:fnGetAllocationSrc)
            ${function:Resolve-PPXTenantPoolChange}         = [scriptblock]::Create($using:fnResolveChangeSrc)
            ${function:Set-PPXEnvironmentCreditAllocation}  = [scriptblock]::Create($using:fnSetAllocationSrc)
            ${function:ConvertTo-PPXTenantPoolRow}          = [scriptblock]::Create($using:fnConvertRowSrc)
            ${function:Get-PPXNestedValue}                  = [scriptblock]::Create($using:fnNestedValueSrc)
            ${function:Get-PPXPowerPlatformToken}           = [scriptblock]::Create($using:fnTokenSrc)
            ${function:Confirm-PPXTenantPoolChange}         = [scriptblock]::Create($using:fnConfirmSrc)

            $detailById   = $using:detailById
            $groupRules   = $using:groupRules
            $mode         = $using:mode
            $Apply        = $using:Apply
            $Force        = $using:Force
            $CreateAllocationIfMissing = $using:CreateAllocationIfMissing
            $desiredBound = $using:desiredBound
            $DrawFromTenantCapacity    = $using:DrawFromTenantCapacity
            $perRowDesired = $using:perRowDesired
            $token         = $using:token
            $TenantId      = $using:TenantId
            $UseDeviceAuthentication  = $using:UseDeviceAuthentication
            $rows   = $using:concurrentRows
            $errors = $using:concurrentErrors

            # Rebuilt per-branch: the outer $tokenFactory closure resolves $TenantId /
            # $UseDeviceAuthentication by dynamic scope, which does not cross into a parallel
            # runspace.
            $tokenFactory = { Get-PPXPowerPlatformToken -TenantId $TenantId -UseDeviceAuthentication:$UseDeviceAuthentication }

            $detail  = if ($detailById.ContainsKey($envId)) { $detailById[$envId] } else { $null }
            $envName = [string] (Get-PPXNestedValue $detail 'properties.displayName' -Default $envId)
            $rowDesired = if ($desiredBound) { [bool] $DrawFromTenantCapacity } else { [bool] $perRowDesired[$envId] }
            $groupId    = [string] (Get-PPXNestedValue $detail 'properties.environmentGroupId' -Default '')
            $groupRule  = if ($groupId -and $groupRules.ContainsKey($groupId)) { $groupRules[$groupId] } else { $null }
            Write-Host "  $envName : starting."

            try {
                $current = Get-PPXEnvironmentCreditAllocation -EnvironmentId $envId -AccessToken $token -TokenFactory $tokenFactory
            }
            catch {
                $errors[$envId] = $_.Exception.Message
                $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $null `
                            -Action 'Error (read)' -Detail $_.Exception.Message -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                Write-Warning "  $envName : read failed -- $($_.Exception.Message)"
                return
            }

            if ($null -eq $current -and -not $CreateAllocationIfMissing) {
                $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $null `
                            -Action 'N/A (no allocation surface)' `
                            -Detail 'Licensing GET returned HTTP 404 -- no Copilot Credit allocation surface for this environment. Pass -CreateAllocationIfMissing to create one.' `
                            -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                return
            }

            $plan = Resolve-PPXTenantPoolChange -CurrentAllocation $current -EnvironmentId $envId -DesiredValue $rowDesired -Force:$Force

            # A published environment-group rule manages this setting: never PATCH (the API would
            # reject it with TenantPoolLockedByPolicy), in dry run and -Apply alike. -Force does
            # not override this.
            if ($groupRule -and $groupRule.Governed -eq $true) {
                $groupValue = if ($null -ne $groupRule.Value) { "$($groupRule.Value)" } else { 'unknown' }
                if ($plan.Action -eq 'NoChange' -or "$($plan.BeforeValue)" -eq "$rowDesired") {
                    $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                                -Action 'NoChange' -Detail "Already at the desired value. Managed by environment group rule (DrawFromTenantCreditPool=$groupValue)." `
                                -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                    return
                }
                $plan.AfterValue = $plan.BeforeValue
                $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                            -Action 'Skipped (locked by policy)' `
                            -Detail "This environment is part of environment group $groupId, whose published rule 'Cost controls - Draw from tenant credit pool' (DrawFromTenantCreditPool=$groupValue) manages this setting. Change the group rule, or remove the environment from the group." `
                            -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                Write-Warning "  $envName : managed by environment-group rule (DrawFromTenantCreditPool=$groupValue) -- skipped."
                return
            }

            if ($plan.Action -eq 'NoChange') {
                $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                            -Action 'NoChange' -Detail 'Already at the desired value.' -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                return
            }

            if (-not $Apply) {
                $would = if ($plan.Action -eq 'Create') { 'WouldCreateAllocation' } else { 'WouldChange' }
                $note  = if ($plan.Action -eq 'Create') {
                    "No MCSMessages allocation exists; -Apply would create one with allocated=0 and TenantPool=$rowDesired."
                } else { '' }
                $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                            -Action $would -Detail $note -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                return
            }

            try {
                $null = Set-PPXEnvironmentCreditAllocation -Body $plan.PatchBody -AccessToken $token -TokenFactory $tokenFactory
            }
            catch {
                $msg = $_.Exception.Message
                if ($msg -like 'LOCKED_BY_POLICY:*') {
                    $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                                -Action 'Skipped (locked by policy)' -Detail $msg -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                    Write-Warning "  $envName : locked by an environment-group policy -- skipped."
                }
                else {
                    $errors[$envId] = $msg
                    $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                                -Action 'Error (write)' -Detail $msg -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
                    Write-Warning "  $envName : write failed -- $msg"
                }
                return
            }

            # Read back so TenantPoolDraw_After is what the service holds, not what we intended.
            $verify = Confirm-PPXTenantPoolChange -EnvironmentId $envId -DesiredValue $rowDesired -AccessToken $token -TokenFactory $tokenFactory
            $plan.AfterValue = $verify.AfterValue
            $done = if ($plan.Action -eq 'Create') { 'CreatedAllocation' } else { 'Changed' }
            $rows.Add((ConvertTo-PPXTenantPoolRow -EnvironmentId $envId -EnvironmentDetail $detail -Plan $plan `
                        -Action $done -Detail $verify.Detail -Mode $mode -DesiredValue $rowDesired -GroupRule $groupRule))
            if ($verify.Status -eq 'Verified') { Write-Host "  $envName : $done -- TenantPool=$($verify.AfterValue) (verified)" }
            else { Write-Warning "  $envName : $done -- $($verify.Detail)" }
        }

        $rowArray = @($concurrentRows)
        $errors   = @{}
        foreach ($key in $concurrentErrors.Keys) { $errors[$key] = $concurrentErrors[$key] }
    }

    $summary  = $rowArray | Group-Object Action | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Count)" }
    Write-Host ("Done. {0} row(s): {1}" -f $rowArray.Count, ($summary -join ', '))

    if ($ExportReport) {
        $exportParams = @{
            Rows                 = $rowArray
            Mode                 = $mode
            DesiredValue         = $desiredLabel
            TargetsSource        = $targetsSource
            EnvironmentsTargeted = $targets.Count
            EnvironmentsTotal    = $environments.Count
            Errors               = $errors
        }
        if ($OutputPath) { $exportParams['Path'] = $OutputPath }

        $result = Export-PPXReport @exportParams
        Write-Host "Report: $($result.CsvPath) ($($result.RowCount) row(s))."
        Write-Host "Run summary + known limitations: $($result.LimitationsPath)"
        if (-not $Apply) { Write-Warning 'This was a DRY RUN. Re-run with -Apply to write the changes listed as WouldChange / WouldCreateAllocation.' }
        return $result.Rows
    }

    Write-Host "ExportReport is `$false -- nothing written to disk. Returning $($rowArray.Count) row(s)."
    return $rowArray
}
