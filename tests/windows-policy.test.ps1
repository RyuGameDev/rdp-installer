$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\configure_windows_policy.ps1')
function Assert-True($Condition, $Message) { if (-not $Condition) { throw $Message } }

$id = [Guid]::NewGuid().ToString('N')
$testKey = 'HKCU:\Software\RdpInstallerTests\' + $id
$directory = Join-Path ([IO.Path]::GetTempPath()) ('rdp-policy-test-' + $id)
$backup = Join-Path $directory 'backup.json'
$updateKey = $testKey + '\Update'
$crashKey = $testKey + '\Crash'
try {
    New-Item -Path $updateKey -Force | Out-Null
    New-ItemProperty -LiteralPath $updateKey -Name NoAutoUpdate -PropertyType DWord -Value 0 -Force | Out-Null
    New-ItemProperty -LiteralPath $updateKey -Name Unrelated -PropertyType DWord -Value 77 -Force | Out-Null
    $parameters = @{ BackupPath=$backup; UpdateKey=$updateKey; CrashKey=$crashKey }
    $failed = $false
    try { Set-RdpWindowsPolicy @parameters -Updates $false -Crash $false } catch { $failed = $true }
    Assert-True $failed 'Empty options unexpectedly applied settings'
    Assert-True (-not (Test-Path -LiteralPath $backup)) 'Empty options wrote a backup'

    Set-RdpWindowsPolicy @parameters -Updates $true -Crash $false
    Assert-True ((Get-ItemPropertyValue -LiteralPath $updateKey -Name NoAutoUpdate) -eq 1) 'Update policy not applied'
    Assert-True ((Get-ItemPropertyValue -LiteralPath $updateKey -Name Unrelated) -eq 77) 'Unrelated setting changed'
    Assert-True (-not (Test-Path -LiteralPath $crashKey)) 'Unselected crash policy touched'
    $firstBackup = Get-Content -LiteralPath $backup -Raw
    Set-RdpWindowsPolicy @parameters -Updates $true -Crash $false
    Assert-True ((Get-Content -LiteralPath $backup -Raw) -eq $firstBackup) 'Original backup overwritten on rerun'

    Set-RdpWindowsPolicy @parameters -Updates $false -Crash $true
    Assert-True ((Get-ItemPropertyValue -LiteralPath $crashKey -Name AutoReboot) -eq 0) 'Crash policy not applied'
    Assert-True (@((Get-Content -LiteralPath $backup -Raw | ConvertFrom-Json).Entries).Count -eq 2) 'Incremental backup incomplete'
    Set-RdpWindowsPolicy @parameters -Restore
    Assert-True ((Get-ItemPropertyValue -LiteralPath $updateKey -Name NoAutoUpdate) -eq 0) 'Original update value not restored'
    Assert-True (-not ((Get-Item -LiteralPath $crashKey).GetValueNames() -contains 'AutoReboot')) 'Originally absent value not removed'
    Assert-True ((Get-ItemPropertyValue -LiteralPath $updateKey -Name Unrelated) -eq 77) 'Restore changed unrelated value'
    Write-Host 'PASS: selected policies only, no-op rejected, original backup preserved, restore of present and absent values.'

    '{"Version":1,"Entries":[{"Path":"HKCU:\\Software\\NotOurPolicy","Name":"Unrelated","Exists":false}]}' | Set-Content -LiteralPath $backup
    $failed = $false
    try { Set-RdpWindowsPolicy @parameters -Restore } catch { $failed = $true }
    Assert-True $failed 'Unexpected backup target accepted'
    Write-Host 'PASS: backup cannot redirect restoration to unrelated registry keys.'
} finally {
    if ($testKey -ne ('HKCU:\Software\RdpInstallerTests\' + $id)) { throw 'Unexpected registry test path' }
    if (Test-Path -LiteralPath $testKey) { Remove-Item -LiteralPath $testKey -Recurse -Force }
    $resolved = [IO.Path]::GetFullPath($directory)
    $tempParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if (-not $resolved.StartsWith($tempParent, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unexpected test folder' }
    if (Test-Path -LiteralPath $resolved) { Remove-Item -LiteralPath $resolved -Recurse -Force }
}
