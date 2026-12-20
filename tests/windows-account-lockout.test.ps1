# Mock both native commands. This test never changes Windows account policies.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\configure_windows_policy.ps1')

function Assert-Lockout($condition, $message) { if (-not $condition) { throw $message } }
function Assert-PolicyRejected([scriptblock]$action) {
    try { & $action } catch { return }
    throw 'Expected policy failure.'
}
$dir = Join-Path ([IO.Path]::GetTempPath()) ('rdp-lockout-test-' + [guid]::NewGuid().ToString('N'))
$path = Join-Path $dir 'backup.json'
$script:threshold = 12
$script:changes = @()
$script:product = 1
$script:ignoreWrite = $false
$script:exports = @()
function Get-CimInstance { @{ProductType=$script:product} }
function Invoke-RdpPolicyCommand($Name, $Arguments) {
    if ($Name -eq 'secedit.exe') {
        Assert-Lockout ($Arguments[0] -eq '/export' -and $Arguments[1] -eq '/cfg') 'Unexpected security policy operation.'
        $script:exports += $Arguments[2]
        [IO.File]::WriteAllLines($Arguments[2], @('[System Access]', 'MinimumPasswordLength = 8', "LockoutBadCount = $script:threshold", 'LockoutDuration = 10'), [Text.Encoding]::Unicode)
        return
    }
    Assert-Lockout ($Name -eq 'net.exe' -and $Arguments.Count -eq 2 -and $Arguments[0] -eq 'accounts') 'Unexpected command.'
    Assert-Lockout ($Arguments[1] -match '^/lockoutthreshold:([0-9]+)$') 'Unexpected option.'
    $number = [int]$Matches[1]
    Assert-Lockout ([IO.File]::Exists($path)) 'Missing backup before write.'
    $script:changes += $number
    if (-not $script:ignoreWrite) { $script:threshold = $number }
}
try {
    Assert-PolicyRejected { Set-RdpWindowsPolicy -BackupPath $path }
    Assert-Lockout ($exports.Count -eq 0 -and $changes.Count -eq 0) 'Unselected lockout policy was accessed.'
    Set-RdpWindowsPolicy -BackupPath $path -DisableAccountLockout
    $original = Get-Content -LiteralPath $path -Raw
    Assert-Lockout (($original | ConvertFrom-Json).LockoutThreshold -eq 12 -and $threshold -eq 0) 'Missing original threshold or wrong new value.'
    Set-RdpWindowsPolicy -BackupPath $path -DisableAccountLockout
    Assert-Lockout ((Get-Content -LiteralPath $path -Raw) -eq $original -and $changes.Count -eq 1) 'Reapplying overwrote the backup or wrote twice.'
    Set-RdpWindowsPolicy -BackupPath $path -Restore
    Assert-Lockout ($threshold -eq 12 -and ($changes -join ',') -eq '0,12') 'Original threshold not restored.'
    Write-Output 'PASS opt-in, backup, idempotence and restore.'

    [IO.File]::WriteAllText($path, '{"Version":1,"Entries":[]}')
    Set-RdpWindowsPolicy -BackupPath $path -Restore
    foreach ($bad in @('0','-1','1000','"10 /domain"','true','[12]')) {
        [IO.File]::WriteAllText($path, '{"Version":1,"Entries":[],"LockoutThreshold":' + $bad + '}')
        Assert-PolicyRejected { Set-RdpWindowsPolicy -BackupPath $path -Restore }
    }
    [IO.File]::Delete($path)
    $script:threshold = 'invalid'
    Assert-PolicyRejected { Set-RdpWindowsPolicy -BackupPath $path -DisableAccountLockout }
    $script:threshold = 10
    $script:product = 2
    Assert-PolicyRejected { Set-RdpWindowsPolicy -BackupPath $path -DisableAccountLockout }
    Assert-Lockout ($changes.Count -eq 2) 'Unexpected security policy write.'
    $script:product = 3
    $script:ignoreWrite = $true
    Assert-PolicyRejected { Set-RdpWindowsPolicy -BackupPath $path -DisableAccountLockout }
    Assert-Lockout ($changes.Count -eq 3 -and $threshold -eq 10) 'Unverified change reported as success.'
    foreach ($file in $exports) { Assert-Lockout (-not [IO.File]::Exists($file)) 'Temporary export left behind.' }
    Write-Output 'PASS legacy and malformed backups, unsupported hosts, verification failures and cleanup.'
} finally {
    [IO.File]::Delete($path)
    if ([IO.Directory]::Exists($dir)) { [IO.Directory]::Delete($dir) }
}
