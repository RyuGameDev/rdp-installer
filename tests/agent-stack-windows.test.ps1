param([string]$Cloudflared)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\configure_agent_stack.ps1')
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$work = Join-Path $tempRoot ('rdp-agent-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    $savedLocalData = $env:LOCALAPPDATA
    try {
        $env:LOCALAPPDATA = $null
        if ((Get-AgentStateDirectory $work $true) -ne $work -or $env:LOCALAPPDATA) { throw 'SYSTEM bootstrap unexpectedly requires a user profile.' }
        $env:LOCALAPPDATA = $work
        if ((Get-AgentStateDirectory $work $false) -ne (Join-Path $work 'RdpInstaller\AgentStack')) { throw 'User worker must use its own profile directory.' }
    } finally { $env:LOCALAPPDATA = $savedLocalData }
    Write-Output 'PASS: first boot runs before LOCALAPPDATA exists, and user tasks use their own profile.'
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
    $id1 = [guid]::NewGuid().ToString()
    $id2 = [guid]::NewGuid().ToString()
    foreach ($modePair in @('direct/direct','direct/tunnel','tunnel/direct','tunnel/tunnel','tunnel/separate')) {
        $dashboardAccess, $webAccess = $modePair.Split('/')
        $webId = $id1
        if ($webAccess -eq 'separate') { $webId=$id2; $webAccess='tunnel' }
        $config = @{rdpUser='Fixture';rdpPassword='fixture-only';access=$webAccess;port=8787;tunnel=@{hostname='chat.example.com';credentials=@{TunnelID=$webId}}
            dashboard=@{access=$dashboardAccess;port=9119;tunnel=@{hostname='admin.example.com';credentials=@{TunnelID=$id1}}}}
        $script:names=@(); $script:rules=0
        Register-AgentUserTasks $config $work
        $expectedTunnelCount = @(@(if ($webAccess -eq 'tunnel') { $webId }; if ($dashboardAccess -eq 'tunnel') { $id1 }) | Select-Object -Unique).Count
        if (@($script:names -like 'RdpInstaller-Hermes-Tunnel-*').Count -ne $expectedTunnelCount -or
            $script:names -notcontains 'RdpInstaller-Hermes-WebUI' -or $script:names -notcontains 'RdpInstaller-Hermes-Dashboard' -or
            $script:names -notcontains 'RdpInstaller-AgentSetup' -or $script:rules -ne ([int]($webAccess -eq 'direct') + [int]($dashboardAccess -eq 'direct'))) { throw "Wrong tasks or firewall for $modePair" }
        $routes = @{}
        foreach ($plan in @(Get-AgentTunnelPlans $config)) {
            $path = Write-AgentTunnelConfiguration $work $plan
            $cf = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
            if ($cf.ingress[-1].service -ne 'http_status:404' -or $cf.tunnel -ne $plan.id) { throw 'Tunnel config has no fallback or wrong ID' }
            if ($Cloudflared) {
                & $Cloudflared tunnel --config $path ingress validate | Out-Null
                if ($LASTEXITCODE) { throw 'cloudflared rejected generated ingress' }
            }
            foreach ($route in $cf.ingress) {
                if ($route.hostname) { $routes.Add($route.hostname,$route.service) }
                if ($Cloudflared) {
                    $hostName = if ($route.hostname) { $route.hostname } else { 'other.example.com' }
                    $result = & $Cloudflared tunnel --config $path ingress rule ('https://' + $hostName)
                    if ($LASTEXITCODE -or (($result -join ' ') -notmatch [regex]::Escape($route.service))) { throw "Wrong cloudflared rule for $hostName" }
                }
            }
        }
        if (($routes['admin.example.com'] -eq 'http://127.0.0.1:9119') -ne ($dashboardAccess -eq 'tunnel') -or
            ($routes['chat.example.com'] -eq 'http://127.0.0.1:8787') -ne ($webAccess -eq 'tunnel')) { throw "Wrong origin for $modePair" }
    }
    Write-Output 'PASS: both applications run as the RDP user in all four mode combinations and two separate tunnels.'
    foreach ($access in @('direct','tunnel')) {
        $proxy = New-DashboardProxyConfig @{access=$access;url='https://admin.example.com';port=9119} $work 50421 '198.51.100.22'
        $server = $proxy.apps.http.servers.dashboard
        if (-not $proxy.admin.disabled -or $server.routes[1].handle[0].status_code -ne 403 -or $server.routes[0].handle[0].upstreams[0].dial -ne '127.0.0.1:50421') { throw 'Wrong proxy policy' }
        if ($access -eq 'direct' -and ($server.listen[0] -ne '0.0.0.0:9119' -or $server.routes[0].match[0].remote_ip.ranges[0] -ne '198.51.100.22' -or -not $proxy.apps.tls)) { throw 'Direct mode must check the peer IP and use TLS' }
        if ($access -eq 'tunnel' -and ($server.listen[0] -ne '127.0.0.1:9119' -or $server.trusted_proxies.ranges[0] -ne '127.0.0.1/32' -or $server.client_ip_headers[0] -ne 'CF-Connecting-IP')) { throw 'Tunnel must use the local connector only' }
    }
    Write-Output 'PASS: native dashboard proxy checks the admin address and sends requests to the private native listener.'
} finally {
    $resolved = (Resolve-Path -LiteralPath $work).Path
    if ([IO.Path]::GetDirectoryName($resolved).TrimEnd('\') -ne $tempRoot.TrimEnd('\') -or [IO.Path]::GetFileName($resolved) -notmatch '^rdp-agent-test-[a-f0-9]{32}$') { throw 'Unexpected test path' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
