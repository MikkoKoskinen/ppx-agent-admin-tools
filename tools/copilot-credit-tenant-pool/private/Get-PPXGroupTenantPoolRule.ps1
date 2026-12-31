function Get-PPXGroupTenantPoolRule {
    <#
    .SYNOPSIS
        Finds which environment groups have a published "Cost controls - Draw from tenant credit
        pool" rule, and the value that rule sets.
    .DESCRIPTION
        When an environment group's published rules include "Cost controls - Draw from tenant
        credit pool", the group decides the member environments' TenantPool setting. The
        environment-level value is then read-only (PPAC: "This environment is part of a group and
        this setting is managed there"), and a PATCH is rejected with TenantPoolLockedByPolicy.

        The licensing allocation GET carries no flag for this. The rule shows up in the
        rule-based policies API instead (see docs/decisions/0008-tenant-pool-group-rule-detection.md):

          1. GET /governance/ruleBasedPolicies
             -> every policy in the tenant WITH its ruleSets[]. A policy carries the rule when a
                rule set has id 'CostControlsDrawFromTenantCreditPool'; its value is
                inputs.DrawFromTenantCreditPool (bool).
          2. GET /governance/ruleBasedPolicies/environmentGroups/{groupId}/assignments
             -> the policy id(s) assigned to the group.

        A group is governed when any assigned policy carries the rule. The rule-set id is not
        documented by Microsoft; it was found by probing a live tenant. If it changes, groups
        simply read as not governed and the existing TenantPoolLockedByPolicy write error is
        still the fallback.

        Never throws. If the policy list cannot be read, every group comes back with
        Governed = $null (unknown) and an Error. If one group's assignments cannot be read, only
        that group is unknown.

        Runs once in the parent scope before the per-environment loop, so it is not rebuilt in
        the parallel runspaces. Constants still live inside the function (ADR-0007).
    .PARAMETER GroupId
        Distinct environment group IDs to look up.
    .PARAMETER AccessToken
        Bearer token for https://api.powerplatform.com.
    .PARAMETER TokenFactory
        Optional scriptblock returning a fresh token, used to refresh once on HTTP 401.
    .PARAMETER MaxRetries
        Retry attempts on HTTP 429. Default 4.
    .OUTPUTS
        Hashtable: groupId -> PSCustomObject { GroupId; Governed ($true/$false/$null);
        Value ($true/$false/$null); PolicyId; Error }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]] $GroupId,

        [Parameter(Mandatory)] [string] $AccessToken,

        [scriptblock] $TokenFactory,

        [int] $MaxRetries = 4
    )

    $governanceApiBaseUri = 'https://api.powerplatform.com/governance/ruleBasedPolicies'
    $governanceApiVersion = '2024-10-01'
    $ruleSetId            = 'CostControlsDrawFromTenantCreditPool'
    $inputName            = 'DrawFromTenantCreditPool'

    $headers = @{ Authorization = "Bearer $AccessToken" }
    $state   = @{ TokenRefreshed = $false }

    # GET with the same 429 / one-401-refresh handling as Get-PPXEnvironmentCreditAllocation.
    $invokeGet = {
        param([string] $Uri)
        $attempt = 0
        while ($true) {
            $attempt++
            try {
                return Invoke-RestMethod -Uri $Uri -Method Get -Headers $headers -ErrorAction Stop
            }
            catch {
                $status = $null
                try { $status = [int] $_.Exception.Response.StatusCode } catch { }

                if ($status -eq 429 -and $attempt -le $MaxRetries) {
                    $retryAfter = 5
                    try {
                        # PowerShell 7: Headers is HttpResponseHeaders (no string indexer); use the
                        # typed RetryAfter value (delta seconds or an HTTP date).
                        $ra = $_.Exception.Response.Headers.RetryAfter
                        if ($ra -and $ra.Delta) { $retryAfter = [int] [Math]::Max(1, [Math]::Ceiling($ra.Delta.TotalSeconds)) }
                        elseif ($ra -and $ra.Date) { $retryAfter = [int] [Math]::Max(1, [Math]::Ceiling(($ra.Date - [DateTimeOffset]::UtcNow).TotalSeconds)) }
                    }
                    catch { }
                    Write-Verbose "429 from governance API; retry $attempt/$MaxRetries after ${retryAfter}s."
                    Start-Sleep -Seconds $retryAfter
                    continue
                }
                if ($status -eq 401 -and $TokenFactory -and -not $state.TokenRefreshed) {
                    $state.TokenRefreshed = $true
                    Write-Verbose '401 from governance API; refreshing token and retrying.'
                    $headers['Authorization'] = "Bearer $(& $TokenFactory)"
                    continue
                }
                $detail = $_.ErrorDetails.Message
                throw "Governance API GET failed ($($_.Exception.Message)). $detail".Trim()
            }
        }
    }

    # Every .value item across all pages. Stops on a repeated nextLink and after $maxPages pages
    # (throws, so the caller marks the affected groups Unknown instead of hanging).
    $maxPages    = 100
    $getAllPages = {
        param([string] $Uri)
        $items = [System.Collections.Generic.List[object]]::new()
        $seen  = [System.Collections.Generic.HashSet[string]]::new()
        $pages = 0
        while ($Uri) {
            if (-not $seen.Add($Uri)) { throw "Governance API returned a repeated nextLink ($Uri)." }
            if (++$pages -gt $maxPages) { throw "Governance API paging exceeded $maxPages pages." }
            $page = & $invokeGet $Uri
            foreach ($item in @($page.value)) { if ($null -ne $item) { $items.Add($item) } }
            $next = $null
            foreach ($p in '@odata.nextLink', 'nextLink') {
                if ($page.PSObject.Properties[$p] -and $page.$p) { $next = [string] $page.$p; break }
            }
            $Uri = $next
        }
        , $items.ToArray()
    }

    $result   = @{}
    $groupIds = @($GroupId | Where-Object { $_ } | Select-Object -Unique)
    if ($groupIds.Count -eq 0) { return $result }

    # --- 1. policies that carry the rule -> value --------------------------------------------
    $rulePolicies = @{}
    try {
        $policies = & $getAllPages "${governanceApiBaseUri}?api-version=${governanceApiVersion}"
        foreach ($policy in @($policies)) {
            foreach ($rs in @($policy.ruleSets)) {
                if ($rs -and "$($rs.id)" -eq $ruleSetId) {
                    # A [bool] cast would turn the string "false" into $true; parse strings instead.
                    $value = $null
                    if ($rs.inputs -and $rs.inputs.PSObject.Properties[$inputName]) {
                        $raw = $rs.inputs.$inputName
                        if ($raw -is [bool]) { $value = $raw }
                        else {
                            $parsed = $false
                            if ([bool]::TryParse("$raw".Trim(), [ref] $parsed)) { $value = $parsed }
                        }
                    }
                    $rulePolicies["$($policy.id)"] = $value
                }
            }
        }
    }
    catch {
        $msg = "Could not list rule-based policies: $($_.Exception.Message)"
        Write-Warning $msg
        foreach ($g in $groupIds) {
            $result[$g] = [PSCustomObject]@{ GroupId = $g; Governed = $null; Value = $null; PolicyId = ''; Error = $msg }
        }
        return $result
    }

    # --- 2. per group: assigned policies --------------------------------------------------------
    foreach ($g in $groupIds) {
        try {
            $uri = "$governanceApiBaseUri/environmentGroups/$g/assignments?includeRuleSetCounts=true&api-version=$governanceApiVersion"
            $assignments = & $getAllPages $uri
            $hit = @($assignments | Where-Object { $_ -and $rulePolicies.ContainsKey("$($_.policyId)") } | Select-Object -First 1)
            if ($hit.Count -gt 0) {
                $policyId = "$($hit[0].policyId)"
                $result[$g] = [PSCustomObject]@{ GroupId = $g; Governed = $true; Value = $rulePolicies[$policyId]; PolicyId = $policyId; Error = '' }
            }
            else {
                $result[$g] = [PSCustomObject]@{ GroupId = $g; Governed = $false; Value = $null; PolicyId = ''; Error = '' }
            }
        }
        catch {
            $msg = "Could not read rule-based policy assignments for environment group ${g}: $($_.Exception.Message)"
            Write-Warning $msg
            $result[$g] = [PSCustomObject]@{ GroupId = $g; Governed = $null; Value = $null; PolicyId = ''; Error = $msg }
        }
    }

    return $result
}
