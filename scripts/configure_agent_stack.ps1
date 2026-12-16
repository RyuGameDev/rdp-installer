param(
    [switch]$Unattended,
    [ValidateSet('Bootstrap','Setup','WebUI','Dashboard','Tunnel','Access','DashboardIP','CodexLogin','GoogleLogin')][string]$Mode = 'Bootstrap',
    [guid]$TunnelId = [guid]::Empty
)

$AgentStackConfiguration = $null # RDP_AGENT_STACK_CONFIGURATION

function Write-AgentJson($Path, $Value) {
    [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 100 -Compress), (New-Object Text.UTF8Encoding($false)))
}

function Set-AgentStatus($Directory, $State, $Phase, $File = 'status.json') {
    Write-AgentJson (Join-Path $Directory $File) @{state=$State;phase=$Phase;updatedAt=[DateTime]::UtcNow.ToString('o')}
}

function Get-AgentStateDirectory($Bootstrap, [bool]$SystemPhase) {
    if ($SystemPhase) { return $Bootstrap }
    if (-not $env:LOCALAPPDATA) { $env:LOCALAPPDATA = [Environment]::GetFolderPath('LocalApplicationData') }
    if (-not $env:LOCALAPPDATA) { throw 'Folder profil akun RDP belum tersedia.' }
    return Join-Path $env:LOCALAPPDATA 'RdpInstaller\AgentStack'
}

function Protect-AgentDirectory($Path, $UserSid = '') {
    New-Item -ItemType Directory -Path $Path -Force | Out-Null
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in @('S-1-5-18', 'S-1-5-32-544')) {
        $identity = New-Object Security.Principal.SecurityIdentifier($sid)
        $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($identity, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
    }
    if ($UserSid) {
        $identity = New-Object Security.Principal.SecurityIdentifier($UserSid)
        $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($identity, 'ReadAndExecute', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
    }
    Set-Acl -LiteralPath $Path -AclObject $acl
}

function Get-AgentDownload($Uri, $Path, $Hash, $Algorithm = 'SHA256') {
    if (Test-Path -LiteralPath $Path) {
        if ((Get-FileHash -LiteralPath $Path -Algorithm $Algorithm).Hash -eq $Hash) { return }
    }
    Invoke-WebRequest -UseBasicParsing -Uri $Uri -OutFile $Path -TimeoutSec 600
    if ((Get-FileHash -LiteralPath $Path -Algorithm $Algorithm).Hash -ne $Hash) {
        Remove-Item -LiteralPath $Path -Force
        throw 'Checksum unduhan tidak cocok.'
    }
}

# Windows CreateProcess quoting (not a shell command). Values stay single arguments.
function ConvertTo-AgentArgument([string]$Value) {
    return '"' + [regex]::Replace([regex]::Replace($Value, '(\\*)"', '$1$1\"'), '(\\+)$', '$1$1') + '"'
}

function Start-AgentProcess($Exe, [string[]]$Arguments, $WorkingDirectory, $LogName, [switch]$Wait) {
    $quoted = ($Arguments | ForEach-Object { ConvertTo-AgentArgument $_ }) -join ' '
    return Start-Process -FilePath $Exe -ArgumentList $quoted -WorkingDirectory $WorkingDirectory -WindowStyle Hidden -PassThru -Wait:$Wait `
        -RedirectStandardOutput ($LogName + '.out.log') -RedirectStandardError ($LogName + '.err.log')
}

function Invoke-AgentProcess($Exe, [string[]]$Arguments, $WorkingDirectory, $LogName) {
    $child = Start-AgentProcess $Exe $Arguments $WorkingDirectory $LogName -Wait
    if ($child.ExitCode -ne 0) { throw 'Proses setup belum berhasil; periksa log lokal.' }
}

function Invoke-AgentHermes([string[]]$Arguments, $Directory, $LogName = 'hermes-command') {
    $installRoot = Join-Path $env:HERMES_HOME 'hermes-agent'
    $hermesExe = Join-Path $env:HERMES_HOME 'bin\hermes.exe'
    if (Test-Path $hermesExe) {
        $command = @($hermesExe)
    } else {
        . (Join-Path $installRoot 'scripts\desktop-update\runtime.ps1')
        $command = @(Get-HermesRuntimeCommand -InstallRoot $installRoot)
    }
    if ([IO.Path]::GetExtension($command[0]) -ne '.exe') { throw 'Hermes memerlukan launcher executable resmi.' }
    Invoke-AgentProcess $command[0] (@($command | Select-Object -Skip 1) + $Arguments) $installRoot (Join-Path $Directory $LogName)
}

function Get-AgentPython {
    $hermesPy = (Get-ChildItem -Path (Join-Path $env:HERMES_HOME 'tools') -Recurse -Filter 'python.exe' -ErrorAction SilentlyContinue | Select-Object -First 1).FullName
    if ($hermesPy -and (Test-Path $hermesPy)) { return $hermesPy }
    . (Join-Path $env:HERMES_WEBUI_AGENT_DIR 'scripts\desktop-update\runtime.ps1')
    $command = @(Get-HermesRuntimeCommand -InstallRoot $env:HERMES_WEBUI_AGENT_DIR)
    if ((Split-Path -Leaf $command[0]) -notin @('python.exe','python3.exe')) { throw 'Interpreter Hermes tidak ditemukan.' }
    return $command[0]
}

function Set-AgentEnvironment {
    $env:HERMES_HOME = Join-Path $env:LOCALAPPDATA 'hermes'
    $env:HERMES_WEBUI_AGENT_DIR = Join-Path $env:HERMES_HOME 'hermes-agent'
    $env:HERMES_WEBUI_STATE_DIR = Join-Path $env:HERMES_HOME 'webui'
    $env:ANTIGRAVITY_COMMAND = Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe'
    $env:ANTIGRAVITY_ACCOUNTS_DIR = Join-Path $env:HERMES_HOME 'antigravity-accounts'
    $env:ANTIGRAVITY_ACCOUNTS_FILE = Join-Path $env:HERMES_HOME 'antigravity-accounts.json'
    $env:PATH = (Split-Path $env:ANTIGRAVITY_COMMAND) + ';' + (Join-Path $env:HERMES_HOME 'bin') + ';' + [Environment]::GetEnvironmentVariable('Path','User') + ';' + $env:PATH
    $env:PYTHONUTF8 = '1'
}

function Restore-AgentHermes($Configuration, $Directory, $Bootstrap) {
    $marker = Join-Path $Directory 'hermes-configured.flag'
    if (-not $Configuration.hasBackup -or (Test-Path -LiteralPath $marker)) { return }
    $temp = Join-Path $Directory 'restore.zip'
    try {
        [IO.File]::Copy((Join-Path $Bootstrap 'profile.zip'), $temp, $true)
        $tool = Join-Path $Directory 'hermes_profile.py'
        [IO.File]::WriteAllText($tool, @'
# RDP_PROFILE_PYTHON
'@)
        Invoke-AgentProcess (Get-AgentPython) @($tool,'complete',$temp,$env:HERMES_HOME) $Directory (Join-Path $Directory 'restore-prepare')
        Invoke-AgentHermes @('import',$temp,'--force') $Directory 'restore-profile'
        Invoke-AgentProcess (Get-AgentPython) @($tool,'relocate',$env:HERMES_HOME) $Directory (Join-Path $Directory 'restore-accounts')
        [IO.File]::WriteAllText($marker,'restored')
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

function Get-AgentSecret($Directory, $Name) {
    $secretFile = Join-Path $Directory $Name
    if (-not [IO.File]::Exists($secretFile)) {
        $bytes = New-Object byte[] 32
        $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
        $secret = ConvertTo-SecureString ([Convert]::ToBase64String($bytes)) -AsPlainText -Force
        [IO.File]::WriteAllText($secretFile, (ConvertFrom-SecureString $secret))
    }
    $secret = ConvertTo-SecureString ([IO.File]::ReadAllText($secretFile))
    return (New-Object Net.NetworkCredential('', $secret)).Password
}

function Set-AgentDashboardPassword($Directory) {
    $env:HERMES_WEBUI_PASSWORD = Get-AgentSecret $Directory 'dashboard.dpapi'
}

function Get-AgentUrl($App, $Address) {
    if ($App.access -eq 'tunnel') { return 'https://' + $App.tunnel.hostname }
    if ($App.hostname) { return 'https://' + $App.hostname }
    $suffix = if ($App.port -eq 443) { '' } else { ':' + $App.port }
    return 'https://' + $Address + $suffix
}

function Get-AgentTunnelPlans($Configuration) {
    $plans = [ordered]@{}
    foreach ($app in @($Configuration.dashboard, $Configuration)) {
        if (-not $app -or $app.access -ne 'tunnel') { continue }
        $id = ([guid]$app.tunnel.credentials.TunnelID).ToString()
        if (-not $plans.Contains($id)) {
            $plans[$id] = @{id=$id; credentials=$app.tunnel.credentials; routes=@()}
        }
        $plans[$id].routes += @{hostname=$app.tunnel.hostname;service=('http://127.0.0.1:' + $app.port)}
    }
    return $plans.Values
}

function Write-AgentTunnelConfiguration($Directory, $Plan) {
    $credsPath = Join-Path $Directory ('tunnel-' + $Plan.id + '.json')
    Write-AgentJson $credsPath $Plan.credentials
    $path = Join-Path $Directory ('cloudflared-' + $Plan.id + '.yml')
    Write-AgentJson $path @{tunnel=$Plan.id;'credentials-file'=$credsPath;protocol='http2';ingress=($Plan.routes + @{service='http_status:404'})}
    return $path
}

function Set-DashboardTls($Directory, $Address, $ExtraHosts=@()) {
    $tool = Join-Path $Directory 'hermes_tls.py'
    [IO.File]::WriteAllText($tool,@'
# RDP_TLS_PYTHON
'@)
    # Activate the pinned Agent's managed Python packages for cryptography.
    $program = "import os,runpy,sys;sys.path.insert(0,os.environ['HERMES_WEBUI_AGENT_DIR']);import hermes_bootstrap;sys.argv=sys.argv[1:];runpy.run_path(sys.argv[0],run_name='__main__')"
    $tlsArgs = @('-c',$program,$tool,$Directory,$Address) + @($ExtraHosts)
    Invoke-AgentProcess (Get-AgentPython) $tlsArgs $Directory (Join-Path $Directory 'tls')
    $env:HERMES_WEBUI_TLS_CERT = Join-Path $Directory 'dashboard.crt'
    $env:HERMES_WEBUI_TLS_KEY = Join-Path $Directory 'dashboard.key'
}

function Install-AgentStack($Configuration, $Directory, $Bootstrap) {
    $marker = Join-Path $Directory 'setup-complete.flag'
    if (Test-Path -LiteralPath $marker) { return }
    Set-AgentEnvironment
    Set-AgentStatus $Directory 'installing' 'hermes'
    $hermesMarker = Join-Path $Directory 'hermes-installed.flag'
    if (-not [IO.File]::Exists($hermesMarker)) {
        $installer = Join-Path $Directory 'hermes-install.ps1'
        $commit = 'ae2a81ccc00e9b7c06301523e5bb09608397149c'
        Get-AgentDownload ('https://raw.githubusercontent.com/NousResearch/hermes-agent/' + $commit + '/scripts/install.ps1') $installer '9bd2c1402427414a2ac9a3c3f33c66d78073ba81bb2d15634c13a52e9615d2d7'
        Invoke-AgentProcess "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" @('-NoProfile','-NonInteractive','-ExecutionPolicy','RemoteSigned','-File',$installer,'-NonInteractive','-Commit',$commit,'-HermesHome',$env:HERMES_HOME,'-InstallDir',$env:HERMES_WEBUI_AGENT_DIR,'-SkipBrowser','-SkipComputerUse') $Directory (Join-Path $Directory 'hermes-install')
        Invoke-AgentHermes @('--version') $Directory
        [IO.File]::WriteAllText($hermesMarker,'v0.23.2')
    }
    Set-AgentStatus $Directory 'restoring' 'profile'
    Restore-AgentHermes $Configuration $Directory $Bootstrap
    Set-AgentStatus $Directory 'installing' 'webui'
    $webCommit = 'ff60081cadd9587a6e7e48a1e9daf898b502a88a'
    $webRoot = Join-Path $Directory ('hermes-webui-' + $webCommit)
    $webLibs = Join-Path $Directory 'webui-libs'
    $webMarker = Join-Path $Directory 'webui-installed.flag'
    if (-not [IO.File]::Exists($webMarker)) {
        $archive = Join-Path $Directory 'webui.zip'
        Get-AgentDownload ('https://codeload.github.com/nesquena/hermes-webui/zip/' + $webCommit) $archive '0249b07d571186c8189d592efc0b2c0930da1e2ab5286d2f982b60eb136620c6'
        Expand-Archive -LiteralPath $archive -DestinationPath $Directory -Force
        # The Agent ships ruamel.yaml; the WebUI imports the PyYAML package separately.
        $yamlWheel = Join-Path $Directory 'pyyaml.zip'
        Get-AgentDownload 'https://files.pythonhosted.org/packages/23/20/bb6982b26a40bb43951265ba29d4c246ef0ff59c9fdcdf0ed04e0687de4d/pyyaml-6.0.3-cp314-cp314-win_amd64.whl' $yamlWheel '4a2e8cebe2ff6ab7d1050ecd59c25d4c8bd7e6f400f5f82b96557ac0abafd0ac'
        Expand-Archive -LiteralPath $yamlWheel -DestinationPath $webLibs -Force
        $env:PYTHONPATH = $webLibs
        $probe = "import os,sys;sys.path.insert(0,os.environ['HERMES_WEBUI_AGENT_DIR']);import hermes_bootstrap,yaml,cryptography"
        Invoke-AgentProcess (Get-AgentPython) @('-c',$probe) $webRoot (Join-Path $Directory 'webui-dependencies')
        [IO.File]::WriteAllText($webMarker,$webCommit)
    }
    Set-AgentStatus $Directory 'installing' 'oauth'
    $agyMarker = Join-Path $Directory 'antigravity-installed.flag'
    if (-not [IO.File]::Exists($agyMarker)) {
        [IO.Directory]::CreateDirectory((Split-Path $env:ANTIGRAVITY_COMMAND)) | Out-Null
        Get-AgentDownload 'https://storage.googleapis.com/antigravity-public/antigravity-cli/1.5.14-5302690847260672/windows-x64/cli_windows_x64.exe' $env:ANTIGRAVITY_COMMAND '785548b23242ec9112759bb4b525d94a3d4d2e9868e5cedb9ea34e5ce01dbb00abf5de66c41d8f4903e8a4379445f685483f999ece91867bfbd9d4812760d835' 'SHA512'
        Invoke-AgentHermes @('plugins','install','https://github.com/himanusia/hermes-antigravity-multiaccount','--ref','72612839f89496afd6a65ee58c8c2e9588e800dd','--enable','--force') $Directory 'antigravity-plugin'
        [IO.File]::WriteAllText($agyMarker,'installed')
    }
    Set-AgentDashboardPassword $Directory
    $isSharedDirect = ($Configuration.access -eq 'direct' -and $Configuration.dashboard -and $Configuration.dashboard.access -eq 'direct' -and $Configuration.port -eq $Configuration.dashboard.port)
    $settings = @{access=$Configuration.access;port=$Configuration.port;ip=$Configuration.ip;webRoot=$webRoot;isSharedDirect=$isSharedDirect}
    $desktop = [Environment]::GetFolderPath('DesktopDirectory','Create')
    $plans = @(Get-AgentTunnelPlans $Configuration)
    if ($plans.Count) {
        Set-AgentStatus $Directory 'installing' 'cloudflared'
        Get-AgentDownload 'https://github.com/cloudflare/cloudflared/releases/download/2026.11.1/cloudflared-windows-amd64.exe' (Join-Path $Directory 'cloudflared.exe') '341deda3db5ec498a0482254d6c38c0b7cf01a30c37bb5dd95d2216d08955e35'
        foreach ($plan in $plans) {
            $cfConfig = Write-AgentTunnelConfiguration $Directory $plan
            Invoke-AgentProcess (Join-Path $Directory 'cloudflared.exe') @('tunnel','--config',$cfConfig,'ingress','validate') $Directory (Join-Path $Directory ('tunnel-validate-' + $plan.id))
        }
    }
    if ($Configuration.access -eq 'direct' -or $Configuration.dashboard.access -eq 'direct') {
        $extra = @()
        if ($Configuration.hostname) { $extra += $Configuration.hostname }
        if ($Configuration.dashboard -and $Configuration.dashboard.hostname) { $extra += $Configuration.dashboard.hostname }
        Set-DashboardTls $Directory $Configuration.ip $extra
    }
    $url = Get-AgentUrl $Configuration $Configuration.ip
    Write-AgentJson (Join-Path $Directory 'webui.json') $settings
    [IO.File]::WriteAllText((Join-Path $desktop 'Hermes WebUI.url'), "[InternetShortcut]" + [Environment]::NewLine + 'URL=' + $url)
    [IO.File]::WriteAllText((Join-Path $Directory 'webui-url.txt'),$url)
    $links = @(@{name='Akses Hermes';mode='Access'},@{name='Tambah akun Codex';mode='CodexLogin'},@{name='Tambah akun Antigravity';mode='GoogleLogin'})
    if ($Configuration.dashboard) {
        $dashboard = $Configuration.dashboard
        $dashboardUrl = Get-AgentUrl $dashboard $Configuration.ip
        $dashObj = [ordered]@{access=$dashboard.access;port=$dashboard.port;url=$dashboardUrl;username=$Configuration.rdpUser}
        if ($isSharedDirect) {
            $dashObj.webuiPort = 8787
            $dashObj.webuiHostname = if ($Configuration.hostname) { $Configuration.hostname } else { ([uri](Get-AgentUrl $Configuration $Configuration.ip)).Host }
            $dashObj.ip = $Configuration.ip
        }
        Write-AgentJson (Join-Path $Directory 'native-dashboard.json') $dashObj
        [IO.File]::WriteAllText((Join-Path $Directory 'dashboard-admin-ip.txt'),$dashboard.adminIp)
        [IO.File]::WriteAllText((Join-Path $desktop 'Hermes Dashboard.url'), "[InternetShortcut]" + [Environment]::NewLine + 'URL=' + $dashboardUrl)
        $null = Get-AgentSecret $Directory 'native-password.dpapi'
        $null = Get-AgentSecret $Directory 'native-signing.dpapi'
        $links += @{name='Ubah IP admin Dashboard';mode='DashboardIP'}
    }
    # Only the RDP owner can decrypt the dashboard password on this Windows installation.
    $worker = Join-Path $Bootstrap 'worker.ps1'
    $shell = New-Object -ComObject WScript.Shell
    foreach ($item in $links) {
        $link = $shell.CreateShortcut((Join-Path $desktop ($item.name + '.lnk')))
        $link.TargetPath = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        $link.Arguments = '-NoProfile -NoExit -File "' + $worker + '" -Mode ' + $item.mode
        $link.Save()
    }
    [IO.File]::WriteAllText($marker,'configured')
    Set-AgentStatus $Directory 'configured' 'setup'
}

function Start-AgentWebUI($Directory) {
    Set-AgentStatus $Directory 'starting' 'webui' 'webui-status.json'
    $config = Get-Content -LiteralPath (Join-Path $Directory 'webui.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Set-AgentEnvironment
    Set-AgentDashboardPassword $Directory
    $isSharedDirect = [bool]$config.isSharedDirect
    $webuiPort = if ($isSharedDirect) { '8787' } else { [string]$config.port }
    $env:HERMES_WEBUI_PORT = $webuiPort
    $env:HERMES_WEBUI_HOST = '127.0.0.1'
    if ($config.access -eq 'direct' -and -not $isSharedDirect) {
        Set-DashboardTls $Directory $config.ip
        $env:HERMES_WEBUI_HOST = '0.0.0.0'
    } else {
        Remove-Item Env:HERMES_WEBUI_TLS_CERT,Env:HERMES_WEBUI_TLS_KEY -ErrorAction SilentlyContinue
    }
    $env:HERMES_WEBUI_PYTHON = Get-AgentPython
    $env:PYTHONPATH = Join-Path $Directory 'webui-libs'
    $env:HERMES_WEBUI_SSE_CHUNKED = '1'
    $process = Start-AgentProcess $env:HERMES_WEBUI_PYTHON @((Join-Path $config.webRoot 'server.py')) $config.webRoot (Join-Path $Directory 'webui')
    try {
        $scheme = if ($config.access -eq 'direct' -and -not $isSharedDirect) { 'https' } else { 'http' }
        # Probe /health from the RDP user's Python. In direct mode trust only the local certificate.
        $probe = "import os,ssl,sys,urllib.request,json;ctx=ssl.create_default_context(cafile=os.environ['HERMES_WEBUI_TLS_CERT']) if sys.argv[1].startswith('https:') else None;r=urllib.request.urlopen(sys.argv[1],context=ctx,timeout=3);assert r.status == 200"
        $url = $scheme + '://127.0.0.1:' + $webuiPort + '/health'
        $ready = $false
        for ($i=0; $i -lt 45 -and -not $process.HasExited; $i++) {
            $listener = Get-NetTCPConnection -LocalPort $webuiPort -State Listen -OwningProcess $process.Id -ErrorAction SilentlyContinue
            if ($listener) {
                try { Invoke-AgentProcess $env:HERMES_WEBUI_PYTHON @('-c',$probe,$url) $Directory (Join-Path $Directory 'health'); $ready=$true; break } catch {}
            }
            Start-Sleep -Seconds 2
        }
        if (-not $ready) { throw 'Dashboard belum siap.' }
        Set-AgentStatus $Directory 'running' 'webui' 'webui-status.json'
        $process.WaitForExit()
        throw 'Dashboard telah berhenti.'
    } finally { if (-not $process.HasExited) { $process.Kill() }; $process.Dispose() }
}

function New-DashboardProxyConfig($App, $Directory, $BackendPort, $AdminAddress) {
    $hostName = ([uri]$App.url).Host
    $match = @{host=@($hostName)}
    $server = @{automatic_https=@{disable=$true};protocols=@('h1','h2')}
    $apps = @{http=@{servers=@{dashboard=$server}}}
    $allowAll = (-not $AdminAddress -or $AdminAddress -in @('*','0.0.0.0','0.0.0.0/0','any','all'))
    if ($App.access -eq 'direct') {
        $server.listen = @('0.0.0.0:' + $App.port)
        $server.tls_connection_policies = @(@{default_sni=$hostName})
        $apps.tls = @{certificates=@{load_files=@(@{certificate=(Join-Path $Directory 'dashboard.crt');key=(Join-Path $Directory 'dashboard.key')})}}
        if (-not $allowAll) {
            $adminIp = [Net.IPAddress]::Parse($AdminAddress).ToString()
            $match.remote_ip = @{ranges=@($adminIp)}
        }
    } else {
        $server.listen = @('127.0.0.1:' + $App.port)
        $server.trusted_proxies = @{source='static';ranges=@('127.0.0.1/32')}
        $server.client_ip_headers = @('CF-Connecting-IP')
        if (-not $allowAll) {
            $adminIp = [Net.IPAddress]::Parse($AdminAddress).ToString()
            $match.client_ip = @{ranges=@($adminIp)}
        }
        $match.header = @{'X-Forwarded-Proto'=@('https')}
    }
    $reverse = @{handler='reverse_proxy';upstreams=@(@{dial=('127.0.0.1:' + $BackendPort)});headers=@{request=@{set=@{'X-Forwarded-Proto'=@('https')}}}}
    $routes = @(@{match=@($match);handle=@($reverse)})
    if ($App.webuiPort) {
        $webuiHosts = @()
        if ($App.webuiHostname) { $webuiHosts += $App.webuiHostname }
        if ($App.ip) { $webuiHosts += $App.ip }
        $webuiMatch = if ($webuiHosts.Count) { @{host=$webuiHosts} } else { @{} }
        $webuiReverse = @{handler='reverse_proxy';upstreams=@(@{dial=('127.0.0.1:' + $App.webuiPort)});headers=@{request=@{set=@{'X-Forwarded-Proto'=@('https')}}}}
        $routes += @{match=@($webuiMatch);handle=@($webuiReverse)}
    }
    $routes += @{handle=@(@{handler='static_response';status_code=403})}
    $server.routes = $routes
    return @{admin=@{disabled=$true;config=@{persist=$false}};apps=$apps}
}

function Start-NativeDashboard($Directory) {
    $config = Get-Content -LiteralPath (Join-Path $Directory 'native-dashboard.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Set-AgentEnvironment
    Set-AgentStatus $Directory 'starting' 'dashboard' 'dashboard-status.json'
    $caddyDir = Join-Path $Directory 'caddy-2.11.9'
    $caddy = Join-Path $caddyDir 'caddy.exe'
    if (-not [IO.File]::Exists($caddy)) {
        $archive = Join-Path $Directory 'caddy-2.11.9.zip'
        Get-AgentDownload 'https://github.com/caddyserver/caddy/releases/download/v2.11.9/caddy_2.11.9_windows_amd64.zip' $archive '98753d5d42650383d00619ac70917a217141f9e92314185bf6c1b8b439cfcfdf8393da0ebb4675c8cb3b23d29a19aabe99dc5aca64fa1bfc3a1ba22509b06871' 'SHA512'
        Expand-Archive -LiteralPath $archive -DestinationPath $caddyDir -Force
    }
    $ipPath = Join-Path $Directory 'dashboard-admin-ip.txt'
    $adminAddress = [IO.File]::ReadAllText($ipPath).Trim()
    $env:HERMES_DASHBOARD_PUBLIC_URL = $config.url
    $env:HERMES_DASHBOARD_BASIC_AUTH_USERNAME = $config.username
    $env:HERMES_DASHBOARD_BASIC_AUTH_PASSWORD = Get-AgentSecret $Directory 'native-password.dpapi'
    $env:HERMES_DASHBOARD_BASIC_AUTH_SECRET = Get-AgentSecret $Directory 'native-signing.dpapi'
    $readyPath = Join-Path $Directory 'native-port.json'
    $env:HERMES_DESKTOP_READY_FILE = $readyPath
    [IO.File]::Delete($readyPath)
    $installRoot = $env:HERMES_WEBUI_AGENT_DIR
    $hermesExe = Join-Path $env:HERMES_HOME 'bin\hermes.exe'
    if (Test-Path $hermesExe) {
        $cmd = @($hermesExe)
    } else {
        . (Join-Path $installRoot 'scripts\desktop-update\runtime.ps1')
        $cmd = @(Get-HermesRuntimeCommand -InstallRoot $installRoot)
    }
    $arguments = @($cmd | Select-Object -Skip 1) + @('dashboard','--no-open','--skip-build','--host','127.0.0.1','--port','0')
    $backend = Start-AgentProcess $cmd[0] $arguments $installRoot (Join-Path $Directory 'native-dashboard')
    Remove-Item Env:HERMES_DASHBOARD_BASIC_AUTH_PASSWORD,Env:HERMES_DASHBOARD_BASIC_AUTH_SECRET
    $proxy = $null
    try {
        $backendPort = 0
        for ($i=0; $i -lt 120 -and -not $backend.HasExited; $i++) {
            if ([IO.File]::Exists($readyPath)) {
                $backendPort = [int]((Get-Content -LiteralPath $readyPath -Raw | ConvertFrom-Json).port)
                if ($backendPort -gt 0) { break }
            }
            Start-Sleep -Seconds 2
        }
        if (-not $backendPort -or -not (Get-NetTCPConnection -LocalPort $backendPort -State Listen -ErrorAction SilentlyContinue)) { throw 'Hermes Dashboard belum mendengarkan.' }
        $baseUrl = 'http://127.0.0.1:' + $backendPort
        $health = Invoke-RestMethod -Uri ($baseUrl + '/api/health') -TimeoutSec 15
        $signIn = Invoke-RestMethod -Uri ($baseUrl + '/api/auth/providers') -TimeoutSec 15
        if (-not $health.ok -or -not $health.auth_required -or $signIn.providers.name -notcontains 'basic') { throw 'Login Hermes Dashboard belum aktif.' }
        $proxyConfig = Join-Path $Directory 'dashboard-proxy.json'
        Write-AgentJson $proxyConfig (New-DashboardProxyConfig $config $Directory $backendPort $adminAddress)
        $proxy = Start-AgentProcess $caddy @('run','--config',$proxyConfig) $Directory (Join-Path $Directory 'dashboard-proxy')
        $listening = $false
        for ($i=0; $i -lt 20 -and -not $proxy.HasExited; $i++) {
            if (Get-NetTCPConnection -LocalPort $config.port -State Listen -OwningProcess $proxy.Id -ErrorAction SilentlyContinue) { $listening=$true; break }
            Start-Sleep -Seconds 1
        }
        if (-not $listening) { throw 'Akses Hermes Dashboard belum aktif.' }
        Set-AgentStatus $Directory 'running' 'dashboard' 'dashboard-status.json'
        while (-not $backend.HasExited -and -not $proxy.HasExited -and [IO.File]::ReadAllText($ipPath).Trim() -eq $adminAddress) { Start-Sleep -Seconds 3 }
        throw 'Hermes Dashboard perlu dijalankan ulang.'
    } finally {
        foreach ($child in @($proxy,$backend)) {
            if ($null -ne $child) { if (-not $child.HasExited) { $child.Kill(); $child.WaitForExit() }; $child.Dispose() }
        }
        [IO.File]::Delete($readyPath)
    }
}

function Register-AgentUserTasks($Configuration, $Directory) {
    $setupState = Get-ItemProperty 'HKLM:\SYSTEM\Setup'
    if ($setupState.SystemSetupInProgress -or $setupState.OOBEInProgress) { return }
    $user = Get-LocalUser -Name $Configuration.rdpUser -ErrorAction SilentlyContinue
    if (-not $user -or -not $user.Enabled) { return }
    Protect-AgentDirectory $Directory $user.SID.Value
    # The user can delete their one-time input but cannot change the SYSTEM task's code or directory.
    foreach ($name in @('configuration.json','profile.zip')) {
        $inputPath = Join-Path $Directory $name
        if ([IO.File]::Exists($inputPath)) {
            $acl = Get-Acl -LiteralPath $inputPath
            $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($user.SID, 'Delete', 'Allow')))
            Set-Acl -LiteralPath $inputPath -AclObject $acl
        }
    }
    if ($Configuration.access -eq 'direct' -and -not (Get-NetFirewallRule -Name 'RdpInstaller-Hermes-WebUI' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name 'RdpInstaller-Hermes-WebUI' -DisplayName 'Hermes WebUI HTTPS' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Configuration.port -Profile Any | Out-Null
    }
    if ($Configuration.dashboard.access -eq 'direct' -and -not (Get-NetFirewallRule -Name 'RdpInstaller-Hermes-Dashboard' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name 'RdpInstaller-Hermes-Dashboard' -DisplayName 'Hermes Dashboard HTTPS' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Configuration.dashboard.port -Profile Any | Out-Null
    }
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $triggers = @((New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 2)))
    $tasks = @(@{Name='Hermes-WebUI';Mode='WebUI'})
    if ($Configuration.dashboard) { $tasks += @{Name='Hermes-Dashboard';Mode='Dashboard'} }
    foreach ($plan in @(Get-AgentTunnelPlans $Configuration)) {
        $tasks += @{Name=('Hermes-Tunnel-' + $plan.id);Mode=('Tunnel -TunnelId ' + $plan.id)}
    }
    $tasks += @{Name='AgentSetup';Mode='Setup'}
    foreach ($task in $tasks) {
        $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument ('-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "' + (Join-Path $Directory 'worker.ps1') + '" -Mode ' + $task.Mode)
        Register-ScheduledTask -TaskName ('RdpInstaller-' + $task.Name) -Action $action -Trigger $triggers -Settings $settings -User ($env:COMPUTERNAME + '\' + $Configuration.rdpUser) -Password $Configuration.rdpPassword -RunLevel Limited -Force | Out-Null
    }
    [IO.File]::WriteAllText((Join-Path $Directory 'tasks-created.flag'), 'registered')
}

if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference = 'Stop'
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $bootstrap = Join-Path $env:ProgramData 'RdpInstaller\AgentStack'
    $configPath = Join-Path $bootstrap 'configuration.json'
    $directory = $null
    try {
        $directory = Get-AgentStateDirectory $bootstrap ($Unattended -or $Mode -eq 'Bootstrap')
        if ($Unattended) {
            if (-not $AgentStackConfiguration) { throw 'Konfigurasi belum disertakan.' }
            Protect-AgentDirectory $bootstrap
            if ($AgentStackConfiguration.hasBackup) {
                $sourceZip = Join-Path (Split-Path -Parent $PSCommandPath) 'rdp-hermes-profile.zip'
                $stagedZip = Join-Path $bootstrap 'profile.zip'
                if ([IO.File]::Exists($sourceZip)) {
                    [IO.File]::Copy($sourceZip,$stagedZip,$true)
                    [IO.File]::Delete($sourceZip)
                } elseif (-not [IO.File]::Exists($stagedZip)) { throw 'Backup belum tersedia.' }
            }
            Write-AgentJson $configPath $AgentStackConfiguration
            # The scheduled worker contains no embedded secrets.
            $source = [IO.File]::ReadAllText($PSCommandPath)
            $source = [regex]::Replace($source, '(?ms)^\$AgentStackConfiguration = @''\r?\n.*?^''@ \| ConvertFrom-Json', '$AgentStackConfiguration = $null # RDP_AGENT_STACK_CONFIGURATION')
            $worker = Join-Path $bootstrap 'worker.ps1'
            [IO.File]::WriteAllText($worker, $source)
            $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument ('-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "' + $worker + '" -Mode Bootstrap')
            $triggers = @((New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 2)))
            Register-ScheduledTask -TaskName 'RdpInstaller-AgentBootstrap' -Action $action -Trigger $triggers -User SYSTEM -RunLevel Highest -Force | Out-Null
            Remove-Item -LiteralPath $PSCommandPath -Force
            Write-Output 'Setup aplikasi Hermes dijadwalkan setelah Windows selesai.'
        } elseif ($Mode -eq 'Bootstrap') {
            if (-not (Test-Path -LiteralPath (Join-Path $bootstrap 'tasks-created.flag'))) {
                Register-AgentUserTasks (Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json) $bootstrap
            } elseif (-not (Test-Path -LiteralPath $configPath)) {
                Unregister-ScheduledTask -TaskName 'RdpInstaller-AgentSetup' -Confirm:$false -ErrorAction SilentlyContinue
                Unregister-ScheduledTask -TaskName 'RdpInstaller-AgentBootstrap' -Confirm:$false
            }
        } elseif ($Mode -eq 'Setup') {
            New-Item -ItemType Directory -Path $directory -Force | Out-Null
            if (-not (Test-Path -LiteralPath (Join-Path $directory 'setup-complete.flag'))) {
                $env:HERMES_HOME = Join-Path $env:LOCALAPPDATA 'hermes'
                Install-AgentStack (Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json) $directory $bootstrap
            }
            $stagedZip = Join-Path $bootstrap 'profile.zip'
            if ([IO.File]::Exists($stagedZip)) { [IO.File]::Delete($stagedZip) }
            if (Test-Path -LiteralPath $configPath) { Remove-Item -LiteralPath $configPath -Force }
        } elseif (Test-Path -LiteralPath (Join-Path $directory 'setup-complete.flag')) {
            if ($Mode -eq 'WebUI') { Start-AgentWebUI $directory }
            elseif ($Mode -eq 'Dashboard') { Start-NativeDashboard $directory }
            elseif ($Mode -eq 'Tunnel') {
                $prefix = 'cloudflared-' + $TunnelId.ToString()
                Invoke-AgentProcess (Join-Path $directory 'cloudflared.exe') @('tunnel','--config',(Join-Path $directory ($prefix + '.yml')),'run') $directory (Join-Path $directory $prefix)
                throw 'Tunnel berhenti.'
            } elseif ($Mode -eq 'Access') {
                Set-AgentDashboardPassword $directory
                Write-Host ('Hermes WebUI: ' + [IO.File]::ReadAllText((Join-Path $directory 'webui-url.txt')))
                Write-Host ('Password WebUI: ' + $env:HERMES_WEBUI_PASSWORD)
                $dashboardPath = Join-Path $directory 'native-dashboard.json'
                if ([IO.File]::Exists($dashboardPath)) {
                    $dashboard = Get-Content -LiteralPath $dashboardPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    Write-Host ('Hermes Dashboard: ' + $dashboard.url)
                    Write-Host ('User Dashboard: ' + $dashboard.username)
                    Write-Host ('Password Dashboard: ' + (Get-AgentSecret $directory 'native-password.dpapi'))
                    Write-Host ('IP admin Dashboard: ' + [IO.File]::ReadAllText((Join-Path $directory 'dashboard-admin-ip.txt')))
                }
                foreach ($app in @('webui','dashboard')) {
                    $statusPath = Join-Path $directory ($app + '-status.json')
                    if ([IO.File]::Exists($statusPath)) { Write-Host ('Status lokal ' + $app + ': ' + (Get-Content -LiteralPath $statusPath -Raw | ConvertFrom-Json).state) }
                }
                $fingerprint = Join-Path $directory 'tls.out.log'
                if ([IO.File]::Exists($fingerprint)) { Write-Host ('SHA-256 sertifikat: ' + [IO.File]::ReadAllText($fingerprint).Trim()) }
            } elseif ($Mode -eq 'DashboardIP') {
                $rawInput = (Read-Host 'IP admin baru untuk Hermes Dashboard (masukkan 0.0.0.0 atau * untuk open semua IP)').Trim()
                if (-not $rawInput -or $rawInput -in @('*','0.0.0.0','0.0.0.0/0','any','all')) {
                    [IO.File]::WriteAllText((Join-Path $directory 'dashboard-admin-ip.txt'), '0.0.0.0')
                    Write-Host 'IP admin diatur ke open semua IP (0.0.0.0). Dashboard akan memuat perubahan secara otomatis.'
                } else {
                    $address = [Net.IPAddress]::Parse($rawInput)
                    $dashboard = Get-Content -LiteralPath (Join-Path $directory 'native-dashboard.json') -Raw -Encoding UTF8 | ConvertFrom-Json
                    if ($dashboard.access -eq 'direct' -and $address.AddressFamily -ne 'InterNetwork') { throw 'Mode IP VPS memerlukan IPv4 admin.' }
                    [IO.File]::WriteAllText((Join-Path $directory 'dashboard-admin-ip.txt'), $address.ToString())
                    Write-Host 'IP admin disimpan. Dashboard akan memuat perubahan secara otomatis.'
                }
            } else {
                Set-AgentEnvironment
                . (Join-Path $env:HERMES_WEBUI_AGENT_DIR 'scripts\desktop-update\runtime.ps1')
                $cmd = @(Get-HermesRuntimeCommand -InstallRoot $env:HERMES_WEBUI_AGENT_DIR)
                $provider = if ($Mode -eq 'CodexLogin') { 'openai-codex' } else { 'antigravity-subscription-directsdk' }
                $cliArgs = @($cmd | Select-Object -Skip 1) + @('auth','add',$provider)
                $launch = New-Object Diagnostics.ProcessStartInfo
                $launch.FileName = $cmd[0]
                $launch.WorkingDirectory = $directory
                $launch.UseShellExecute = $false
                if ($Mode -eq 'CodexLogin') { $cliArgs += @('--type','oauth') }
                else {
                    $label = (Read-Host 'Label akun Google (contoh pribadi atau kerja)').Trim()
                    if ($label -notmatch '^[a-zA-Z0-9_](?:[a-zA-Z0-9_-]{0,46}[a-zA-Z0-9_])?$' -or $label -match '^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])$') { throw 'Label akun tidak valid.' }
                    $cliArgs += @('--label',$label)
                    # The plugin sets HOME per label. The Windows Google CLI uses USERPROFILE.
                    $accountHome = Join-Path $env:ANTIGRAVITY_ACCOUNTS_DIR $label
                    [IO.Directory]::CreateDirectory($accountHome) | Out-Null
                    $launch.EnvironmentVariables['USERPROFILE'] = $accountHome
                }
                $launch.Arguments = ($cliArgs | ForEach-Object { ConvertTo-AgentArgument $_ }) -join ' '
                $loginProcess = [Diagnostics.Process]::Start($launch)
                try { $loginProcess.WaitForExit() } finally { $loginProcess.Dispose() }
            }
        }
    } catch {
        if ($directory -and (Test-Path -LiteralPath $directory)) {
            if ($Mode -eq 'Setup' -and (Test-Path -LiteralPath (Join-Path $directory 'status.json'))) {
                $lastStatus = Get-Content -LiteralPath (Join-Path $directory 'status.json') -Raw | ConvertFrom-Json
                Set-AgentStatus $directory 'retrying' $lastStatus.phase
            }
            if ($Mode -in @('WebUI','Dashboard')) { Set-AgentStatus $directory 'retrying' $Mode ($Mode.ToLowerInvariant() + '-status.json') }
            $logId = if ($Mode -eq 'Tunnel') { 'tunnel-' + $TunnelId.ToString() } else { $Mode.ToLowerInvariant() }
            Write-AgentJson (Join-Path $directory ($logId + '-error.json')) @{state='retrying';phase=$Mode;updatedAt=[DateTime]::UtcNow.ToString('o')}
        }
        Write-Error 'Setup/service belum berhasil. Periksa log lokal AgentStack; tugas akan mencoba lagi.'
        exit 1
    }
}
