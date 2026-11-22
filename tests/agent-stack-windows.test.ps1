$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\configure_agent_stack.ps1')
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$work = Join-Path $tempRoot ('rdp-agent-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    $env:HERMES_HOME = (New-Item -ItemType Directory -Path (Join-Path $work 'hermes')).FullName
    Set-AgentDashboardPassword $work
    $originalSecret = $env:HERMES_WEBUI_PASSWORD
    Set-AgentDashboardPassword $work
    if ($originalSecret.Length -lt 30 -or $env:HERMES_WEBUI_PASSWORD -ne $originalSecret -or [IO.File]::ReadAllText((Join-Path $work 'dashboard.dpapi')).Contains($originalSecret)) { throw 'Dashboard password storage failed.' }
    Write-Output 'PASS: dashboard password survives restart with user-scoped DPAPI.'
    [IO.File]::WriteAllText((Join-Path $work 'profile.zip'),'test-archive')
    $script:imports=0
    function Get-AgentPython { 'python.exe' }
    function Invoke-AgentProcess { param($Exe,$Arguments,$WorkingDirectory,$LogName) }
    function Invoke-AgentHermes {
        param($Arguments,$Directory,$LogName)
        if ($Arguments[0] -ne 'import' -or $Arguments[2] -ne '--force' -or -not [IO.File]::Exists($Arguments[1])) { throw 'Wrong native import.' }
        $script:imports++
        if ($script:imports -eq 1) { throw 'Simulate a failed native import' }
    }
    $data = @{hasBackup=$true}
    try { Restore-AgentHermes $data $work $work } catch { }
    if (Test-Path -LiteralPath (Join-Path $work 'hermes-configured.flag')) { throw 'Failed restore was marked ready.' }
    Restore-AgentHermes $data $work $work
    Restore-AgentHermes $data $work $work
    if ($script:imports -ne 2 -or [IO.File]::Exists((Join-Path $work 'restore.zip'))) { throw 'Restore retry or cleanup failed.' }
    Write-Output 'PASS: native import can retry and runs only once after success.'

    function Invoke-WebRequest { param($Uri,$OutFile,$TimeoutSec,[switch]$UseBasicParsing) [IO.File]::WriteAllText($OutFile,'damaged') }
    $download = Join-Path $work 'installer-fixture.txt'
    $failed = $false
    try { Get-AgentDownload 'https://invalid.example/' $download ('0'*64) } catch { $failed = $true }
    if (-not $failed -or (Test-Path -LiteralPath $download)) { throw 'Damaged installer accepted.' }
    Write-Output 'PASS: a checksum mismatch stops setup and removes the invalid download.'

    # Only inspect task definitions. No registrations, permissions or Windows accounts change.
    $account = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $script:names = @()
    function Protect-AgentDirectory { param($Path,$UserSid) if ($UserSid -ne $account.Value) { throw 'Unexpected account' } }
    function Get-ItemProperty { @{SystemSetupInProgress=0;OOBEInProgress=0} }
    function Get-LocalUser { param($Name) [pscustomobject]@{SID=$account;Enabled=$true} }
    function Set-Acl { param($LiteralPath,$AclObject) }
    function Get-NetFirewallRule { param($Name,$ErrorAction) }
    function New-NetFirewallRule { param($Name,$DisplayName,$Direction,$Action,$Protocol,$LocalPort,$Profile) $script:rules++ }
    function New-ScheduledTaskSettingsSet { return 'test settings' }
    function New-ScheduledTaskTrigger { return 'test trigger' }
    function New-ScheduledTaskAction { param($Execute,$Argument) return $Argument }
    function Register-ScheduledTask {
        param($TaskName,$Action,$Trigger,$Settings,$User,$Password,$RunLevel,[switch]$Force)
        if ($User -ne ($env:COMPUTERNAME + '\Fixture') -or $Password -ne 'fixture-only' -or $RunLevel -ne 'Limited') { throw 'Tasks must use the RDP account at limited privilege.' }
        if ($Action -match 'fixture-only') { throw 'Password in task arguments.' }
        $script:names += $TaskName
    }
    [IO.File]::WriteAllText((Join-Path $work 'configuration.json'),'{}')
    foreach ($access in @('direct','tunnel')) {
        $script:names = @()
        $script:rules = 0
        Register-AgentUserTasks @{rdpUser='Fixture';rdpPassword='fixture-only';access=$access;port=8787} $work
        if (($script:names -contains 'RdpInstaller-Hermes-Tunnel') -ne ($access -eq 'tunnel') -or $script:names -notcontains 'RdpInstaller-Hermes-WebUI' -or $script:names -notcontains 'RdpInstaller-AgentSetup' -or $script:rules -ne [int]($access -eq 'direct')) { throw 'Incorrect startup tasks or firewall.' }
    }
    Write-Output 'PASS: WebUI runs as the RDP user; only direct access opens an inbound port.'
} finally {
    $resolved = (Resolve-Path -LiteralPath $work).Path
    if ([IO.Path]::GetDirectoryName($resolved).TrimEnd('\') -ne $tempRoot.TrimEnd('\') -or [IO.Path]::GetFileName($resolved) -notmatch '^rdp-agent-test-[a-f0-9]{32}$') { throw 'Unexpected test path' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
