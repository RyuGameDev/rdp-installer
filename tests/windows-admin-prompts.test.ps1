# Entire registry is simulated. Only the temporary JSON backup touches disk.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\configure_windows_policy.ps1')

function Assert-Policy($Condition, $Message) { if (-not $Condition) { throw $Message } }
function Assert-Rejected([scriptblock]$Action) {
    try { & $Action } catch { return }
    throw 'Expected rejection.'
}
$file = Join-Path ([IO.Path]::GetTempPath()) ('rdp-uac-test-' + [guid]::NewGuid().ToString('N') + '.json')
$script:policyPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
$script:promptName = 'ConsentPromptBehaviorAdmin'
$script:current = 5
$script:writes = 0
function Test-Path($LiteralPath) {
    if ($LiteralPath -eq $file) { return [IO.File]::Exists($file) }
    Assert-Policy ($LiteralPath -eq $script:policyPath) 'Unexpected registry path.'
    return $true
}
function New-Item($Path, $ItemType, [switch]$Force) {
    Assert-Policy ($ItemType -eq 'Directory' -and $Path -eq (Split-Path -Parent $file)) 'Unexpected directory or registry creation.'
}
function Get-Item($LiteralPath) {
    Assert-Policy ($LiteralPath -eq $script:policyPath) 'Unrelated registry read.'
    $key = [pscustomobject]@{}
    $key | Add-Member ScriptMethod GetValueNames { if ($null -ne $script:current) { $script:promptName } }
    $key | Add-Member ScriptMethod GetValueKind { 'DWord' }
    $key | Add-Member ScriptMethod GetValue { $script:current }
    return $key
}
function New-ItemProperty($LiteralPath, $Name, $PropertyType, $Value, [switch]$Force) {
    Assert-Policy ($LiteralPath -eq $script:policyPath -and $Name -eq $script:promptName -and $PropertyType -eq 'DWord') 'Unexpected registry write.'
    Assert-Policy ([IO.File]::Exists($file)) 'No backup before change.'
    $script:writes++
    $script:current = $Value
}
function Get-ItemPropertyValue($LiteralPath, $Name) {
    Assert-Policy ($LiteralPath -eq $script:policyPath -and $Name -eq $script:promptName) 'Unexpected readback.'
    return $script:current
}
function Remove-ItemProperty($LiteralPath, $Name) {
    Assert-Policy ($LiteralPath -eq $script:policyPath -and $Name -eq $script:promptName) 'Unexpected removal.'
    $script:current = $null
}
function Invoke-RdpPolicyCommand { throw 'No native commands expected.' }
try {
    Assert-Rejected { Set-RdpWindowsPolicy -BackupPath $file }
    Assert-Rejected { Set-RdpWindowsPolicy -BackupPath $file -RestoreAdminPrompts }
    Assert-Policy ($writes -eq 0) 'Unexpected changes before opt-in.'
    Set-RdpWindowsPolicy -BackupPath $file -AutoApproveAdminPrompts
    $saved = [IO.File]::ReadAllText($file)
    Assert-Policy ($current -eq 0 -and ($saved | ConvertFrom-Json).Entries[0].Value -eq 5) 'Missing original policy.'
    Set-RdpWindowsPolicy -BackupPath $file -AutoApproveAdminPrompts
    Assert-Policy ([IO.File]::ReadAllText($file) -eq $saved) 'Original policy overwritten on rerun.'
    Set-RdpWindowsPolicy -BackupPath $file -Restore
    Assert-Policy ($current -eq 5) 'Full restore lost original value.'

    $mixed = $saved | ConvertFrom-Json
    $mixed | Add-Member NoteProperty LockoutThreshold 12
    $mixed.Entries += [pscustomobject]@{Path='HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl';Name='AutoReboot';Exists=$true;Kind='DWord';Value=1}
    $mixed | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $file
    $script:current = 0
    Set-RdpWindowsPolicy -BackupPath $file -RestoreAdminPrompts
    Assert-Policy ($current -eq 5) 'Targeted restore failed.'
    Assert-Rejected { Set-RdpWindowsPolicy -BackupPath $file -RestoreAdminPrompts -Restore }
    $before = $writes
    foreach ($bad in @('00', $false, -1, 6)) {
        $mixed.Entries[0].Value = $bad
        $mixed | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $file
        Assert-Rejected { Set-RdpWindowsPolicy -BackupPath $file -RestoreAdminPrompts }
    }
    $mixed.Entries[0].Value = 0
    $mixed | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $file
    Set-RdpWindowsPolicy -BackupPath $file -RestoreAdminPrompts
    Assert-Policy ($writes -eq $before -and $current -eq 5) 'Restore weakened the current policy.'

    [IO.File]::Delete($file)
    $script:current = $null
    Set-RdpWindowsPolicy -BackupPath $file -AutoApproveAdminPrompts
    Set-RdpWindowsPolicy -BackupPath $file -RestoreAdminPrompts
    Assert-Policy ($null -eq $current) 'Originally absent value not removed.'
    Write-Output 'PASS UAC opt-in, backup, repeat, full and isolated restore, malformed data and absent value.'
} finally {
    [IO.File]::Delete($file)
}
