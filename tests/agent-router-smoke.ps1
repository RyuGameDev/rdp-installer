param([Parameter(Mandatory=$true)][string]$RuntimeDirectory)
# Optional integration check with the published package and pinned Node unpacked in a staging directory.
# Uses a temporary user profile, loopback port, dummy data and the same Windows worker as the installer.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\configure_agent_stack.ps1')
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$work = Join-Path $tempRoot ('rdp-router-smoke-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    $env:USERPROFILE = Join-Path $work 'profile'
    $env:APPDATA = Join-Path $env:USERPROFILE 'Roaming'
    $env:LOCALAPPDATA = Join-Path $env:USERPROFILE 'Local'
    New-Item -ItemType Directory -Force -Path $env:APPDATA,$env:LOCALAPPDATA | Out-Null
    $runtime = 'node-v22.23.5-win-x64'
    $nodeFolder = New-Item -ItemType Directory -Path (Join-Path $work $runtime)
    Copy-Item -LiteralPath (Join-Path $RuntimeDirectory ($runtime + '\node.exe')) -Destination $nodeFolder.FullName
    Copy-Item -LiteralPath (Join-Path $RuntimeDirectory 'router') -Destination $work -Recurse
    $localPort = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
    $localPort.Start()
    $script:AgentRouterPort = $localPort.LocalEndpoint.Port
    $localPort.Stop()
    $password = 'only-for-local-test-' + [guid]::NewGuid().ToString('N')
    Save-AgentRouterSecrets $work $password
    if ([IO.File]::ReadAllText((Join-Path $work 'router-secrets.dpapi')).Contains($password)) { throw 'Plaintext dashboard password in service configuration.' }
    $backup = @{settings=@{requireLogin=$true};providerConnections=@();apiKeys=@(@{id='fixture';name='test';key='dummy-key';access=@{restricted=$true;allow=@('sample/model')}});password=$password}
    $configuration = @{rdpPassword=$password;routerBackup=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($backup | ConvertTo-Json -Depth 10 -Compress)))}
    Restore-AgentRouter $configuration $work
    $server = Start-AgentRouter $work
    try {
        $loggedIn = $false
        for ($i=0; $i -lt 30; $i++) {
            if ($server.HasExited) { throw '9router quit before the restart check.' }
            try {
                $login = Invoke-RestMethod -Method Post -Uri ($env:BASE_URL + '/api/auth/login') -ContentType 'application/json' -Body (@{password=$password} | ConvertTo-Json) -SessionVariable cookies -TimeoutSec 3
                if ($login.success) { $loggedIn = $true; break }
            } catch { }
            Start-Sleep -Seconds 1
        }
        if (-not $loggedIn) { throw 'Login failed after restarting 9router.' }
        $data = Invoke-RestMethod -Method Get -Uri ($env:BASE_URL + '/api/settings/database') -Headers @{'x-9r-password'=$password} -WebSession $cookies -TimeoutSec 10
        if ($data.apiKeys.Count -ne 1 -or -not $data.apiKeys[0].access.restricted -or $data.apiKeys[0].access.allow[0] -ne 'sample/model') { throw 'Restored API key restrictions did not survive restart.' }
    } finally {
        if (-not $server.HasExited) { $server.Kill(); $server.WaitForExit() }
        $server.Dispose()
    }
    Write-Output 'PASS: published 9router authenticated, imported, restarted and exported the restricted test key.'
} catch {
    $errLog = Join-Path $work '9router.err.log'
    if (Test-Path -LiteralPath $errLog) {
        Get-Content -LiteralPath $errLog -Tail 8 | ForEach-Object { $_.Substring(0,[Math]::Min(200,$_.Length)) }
    }
    throw
} finally {
    $resolved = (Resolve-Path -LiteralPath $work).Path
    if ([IO.Path]::GetDirectoryName($resolved).TrimEnd('\') -ne $tempRoot.TrimEnd('\') -or [IO.Path]::GetFileName($resolved) -notmatch '^rdp-router-smoke-[a-f0-9]{32}$') { throw 'Unexpected test path' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
