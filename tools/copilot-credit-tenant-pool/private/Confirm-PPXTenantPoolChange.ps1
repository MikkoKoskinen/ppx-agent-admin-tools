function Confirm-PPXTenantPoolChange {
    <#
    .SYNOPSIS
        Read-back verification after a successful PATCH: re-GETs the environment's allocation and
        reports the TenantPool value the API now returns.
    .DESCRIPTION
        Used only on the -Apply path, right after Set-PPXEnvironmentCreditAllocation succeeds, so
        `TenantPoolDraw_After` in the report is the value the service actually returns rather than
        the value the run intended to write.

        The effective value is derived with Resolve-PPXTenantPoolChange (same rules as the "before"
        read, including the platform default of True when no TenantPool rule exists). If the first
        read-back does not match -DesiredValue, it waits -RetryDelaySeconds and reads once more.

        A read-back that still does not match is NOT treated as an error: the licensing API can take
        up to ~15 minutes to replicate a write, so the PATCH (which the API accepted) may simply not
        be visible yet. It is reported as 'NotYetVisible' with a 'Pending (read-back: <value>)' label
        so the operator knows to confirm later with a dry run.

        Never throws. Returns a PSCustomObject:
          Status      'Verified' | 'NotYetVisible' | 'ReadFailed'
          AfterValue  'True' / 'False' when verified; 'Pending (read-back: <value>)' when not yet
                      visible; 'Unverified' when the read-back GET failed.
          Detail      Human-readable note for the report row.
    .PARAMETER EnvironmentId
        Environment GUID.
    .PARAMETER DesiredValue
        The TenantPool value that was just written.
    .PARAMETER AccessToken
        Bearer token for https://api.powerplatform.com.
    .PARAMETER TokenFactory
        Optional scriptblock returning a fresh token (passed through to the GET for 401 refresh).
    .PARAMETER RetryDelaySeconds
        Wait before the single re-read when the first read-back does not match. Default 3.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $EnvironmentId,

        [Parameter(Mandatory)] [bool] $DesiredValue,

        [Parameter(Mandatory)] [string] $AccessToken,

        [scriptblock] $TokenFactory,

        [int] $RetryDelaySeconds = 3
    )

    $attempt = 0
    while ($true) {
        $attempt++
        try {
            $readBack = Get-PPXEnvironmentCreditAllocation -EnvironmentId $EnvironmentId -AccessToken $AccessToken -TokenFactory $TokenFactory
        }
        catch {
            return [PSCustomObject]@{
                Status     = 'ReadFailed'
                AfterValue = 'Unverified'
                Detail     = "PATCH accepted, but the read-back GET failed: $($_.Exception.Message) -- re-run as a dry run to confirm."
            }
        }

        if ($null -eq $readBack) {
            $matched = $false
            $after   = 'none (HTTP 404)'
        }
        else {
            # Only BeforeValue/BeforeLabel are used: the effective value the service now returns.
            $actual  = Resolve-PPXTenantPoolChange -CurrentAllocation $readBack -EnvironmentId $EnvironmentId -DesiredValue $DesiredValue
            $after   = $actual.BeforeLabel
            # Only an explicit rule counts: we just wrote one, so a 'Default (True) - ...' label
            # (no TenantPool rule visible yet) means the write has not replicated yet.
            $matched = ($after -in @('True', 'False')) -and ($actual.BeforeValue -eq $DesiredValue)
        }

        if ($matched) {
            return [PSCustomObject]@{
                Status     = 'Verified'
                AfterValue = $after
                Detail     = 'Verified by read-back.'
            }
        }

        if ($attempt -ge 2) {
            return [PSCustomObject]@{
                Status     = 'NotYetVisible'
                AfterValue = "Pending (read-back: $after)"
                Detail     = "PATCH accepted, but the read-back still shows $after (expected $DesiredValue). The licensing API can take up to ~15 minutes to replicate -- re-run as a dry run later to confirm."
            }
        }

        Write-Verbose "Read-back for $EnvironmentId shows $after (expected $DesiredValue); re-reading in ${RetryDelaySeconds}s."
        Start-Sleep -Seconds $RetryDelaySeconds
    }
}
