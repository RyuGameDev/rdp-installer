$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\configure_agent_stack.ps1')
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$work = Join-Path $tempRoot ('rdp-agent-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    $env:HERMES_HOME = (New-Item -ItemType Directory -Path (Join-Path $work 'hermes')).FullName
    $profile = Join-Path $env:HERMES_HOME 'config.yaml'
    [IO.File]::WriteAllText($profile,'before')
    $data = @{hermesFiles=@(@{name='config.yaml';base64=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('restored'))})}
    Restore-AgentHermes $data $work
    if ([IO.File]::ReadAllText($profile) -ne 'restored' -or [IO.File]::ReadAllText($profile + '.before-rdp-restore') -ne 'before') { throw 'Original or restored configuration missing.' }
    [IO.File]::WriteAllText($profile,'edited by user')
    Restore-AgentHermes $data $work
    if ([IO.File]::ReadAllText($profile) -ne 'edited by user') { throw 'A retry overwrote user changes.' }
    Write-Output 'PASS: restore preserves the existing file and does not overwrite edits on retry.'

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
    foreach ($bot in @($false,$true)) {
        $script:names = @()
        Register-AgentUserTasks @{rdpUser='Fixture';rdpPassword='fixture-only';gatewayEnabled=$bot} $work
        if (($script:names -contains 'RdpInstaller-Hermes') -ne $bot -or $script:names -notcontains 'RdpInstaller-9router' -or $script:names -notcontains 'RdpInstaller-AgentSetup') { throw 'Incorrect optional gateway task.' }
    }
    Write-Output 'PASS: startup runs as the RDP user and registers the gateway only when selected.'
} finally {
    $resolved = (Resolve-Path -LiteralPath $work).Path
    if ([IO.Path]::GetDirectoryName($resolved).TrimEnd('\') -ne $tempRoot.TrimEnd('\') -or [IO.Path]::GetFileName($resolved) -notmatch '^rdp-agent-test-[a-f0-9]{32}$') { throw 'Unexpected test path' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
