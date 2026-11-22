param(
    [switch]$Unattended,
    [ValidateSet('Bootstrap','Setup','WebUI','Tunnel','Access','CodexLogin','GoogleLogin')][string]$Mode = 'Bootstrap'
)

$AgentStackConfiguration = $null # RDP_AGENT_STACK_CONFIGURATION

function Write-AgentJson($Path, $Value) {
    [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 100 -Compress), (New-Object Text.UTF8Encoding($false)))
}

function Set-AgentStatus($Directory, $State, $Phase) {
    Write-AgentJson (Join-Path $Directory 'status.json') @{state=$State;phase=$Phase;updatedAt=[DateTime]::UtcNow.ToString('o')}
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
    . (Join-Path $installRoot 'scripts\desktop-update\runtime.ps1')
    $command = @(Get-HermesRuntimeCommand -InstallRoot $installRoot)
    if ([IO.Path]::GetExtension($command[0]) -ne '.exe') { throw 'Hermes memerlukan launcher executable resmi.' }
    Invoke-AgentProcess $command[0] (@($command | Select-Object -Skip 1) + $Arguments) $installRoot (Join-Path $Directory $LogName)
}

function Get-AgentPython {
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

function Set-AgentDashboardPassword($Directory) {
    $secretFile = Join-Path $Directory 'dashboard.dpapi'
    if (-not [IO.File]::Exists($secretFile)) {
        $bytes = New-Object byte[] 24
        $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
        $secret = ConvertTo-SecureString ([Convert]::ToBase64String($bytes)) -AsPlainText -Force
        [IO.File]::WriteAllText($secretFile, (ConvertFrom-SecureString $secret))
    }
    $secret = ConvertTo-SecureString ([IO.File]::ReadAllText($secretFile))
    $env:HERMES_WEBUI_PASSWORD = (New-Object Net.NetworkCredential('', $secret)).Password
}

function Set-DashboardTls($Directory, $Address) {
    $tool = Join-Path $Directory 'hermes_tls.py'
    [IO.File]::WriteAllText($tool,@'
# RDP_TLS_PYTHON
'@)
    # Activate the pinned Agent's managed Python packages for cryptography.
    $program = "import os,runpy,sys;sys.path.insert(0,os.environ['HERMES_WEBUI_AGENT_DIR']);import hermes_bootstrap;sys.argv=sys.argv[1:];runpy.run_path(sys.argv[0],run_name='__main__')"
    Invoke-AgentProcess (Get-AgentPython) @('-c',$program,$tool,$Directory,$Address) $Directory (Join-Path $Directory 'tls')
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
    $settings = @{access=$Configuration.access;port=$Configuration.port;ip=$Configuration.ip;webRoot=$webRoot}
    $desktop = [Environment]::GetFolderPath('DesktopDirectory','Create')
    if ($Configuration.access -eq 'tunnel') {
        Set-AgentStatus $Directory 'installing' 'cloudflared'
        Get-AgentDownload 'https://github.com/cloudflare/cloudflared/releases/download/2026.11.1/cloudflared-windows-amd64.exe' (Join-Path $Directory 'cloudflared.exe') '341deda3db5ec498a0482254d6c38c0b7cf01a30c37bb5dd95d2216d08955e35'
        $credsPath = Join-Path $Directory 'tunnel.json'
        Write-AgentJson $credsPath $Configuration.tunnel.credentials
        $id = $Configuration.tunnel.credentials.TunnelID
        $cfConfig = Join-Path $Directory 'cloudflared.yml'
        Write-AgentJson $cfConfig @{tunnel=$id;'credentials-file'=$credsPath;ingress=@(@{hostname=$Configuration.tunnel.hostname;service=('http://127.0.0.1:' + $Configuration.port)},@{service='http_status:404'})}
        Invoke-AgentProcess (Join-Path $Directory 'cloudflared.exe') @('tunnel','--config',$cfConfig,'ingress','validate') $Directory (Join-Path $Directory 'tunnel-validate')
        $url = 'https://' + $Configuration.tunnel.hostname
    } else {
        Set-DashboardTls $Directory $Configuration.ip
        $url = 'https://' + $Configuration.ip + ':' + $Configuration.port
    }
    Write-AgentJson (Join-Path $Directory 'webui.json') $settings
    [IO.File]::WriteAllText((Join-Path $desktop 'Hermes WebUI.url'), "[InternetShortcut]" + [Environment]::NewLine + 'URL=' + $url)
    # Only the RDP owner can decrypt the dashboard password on this Windows installation.
    $worker = Join-Path $Bootstrap 'worker.ps1'
    $shell = New-Object -ComObject WScript.Shell
    foreach ($item in @(@{name='Akses Hermes';mode='Access'},@{name='Tambah akun Codex';mode='CodexLogin'},@{name='Tambah akun Antigravity';mode='GoogleLogin'})) {
        $link = $shell.CreateShortcut((Join-Path $desktop ($item.name + '.lnk')))
        $link.TargetPath = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        $link.Arguments = '-NoProfile -NoExit -File "' + $worker + '" -Mode ' + $item.mode
        $link.Save()
    }
    [IO.File]::WriteAllText((Join-Path $Directory 'dashboard-url.txt'),$url)
    [IO.File]::WriteAllText($marker,'configured')
    Set-AgentStatus $Directory 'configured' 'webui'
}

function Start-AgentWebUI($Directory) {
    $config = Get-Content -LiteralPath (Join-Path $Directory 'webui.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Set-AgentEnvironment
    Set-AgentDashboardPassword $Directory
    $env:HERMES_WEBUI_PORT = [string]$config.port
    $env:HERMES_WEBUI_HOST = '127.0.0.1'
    if ($config.access -eq 'direct') {
        Set-DashboardTls $Directory $config.ip
        $env:HERMES_WEBUI_HOST = '0.0.0.0'
    }
    $env:HERMES_WEBUI_PYTHON = Get-AgentPython
    $env:PYTHONPATH = Join-Path $Directory 'webui-libs'
    $env:HERMES_WEBUI_SSE_CHUNKED = '1'
    $process = Start-AgentProcess $env:HERMES_WEBUI_PYTHON @((Join-Path $config.webRoot 'server.py')) $config.webRoot (Join-Path $Directory 'webui')
    try {
        $scheme = if ($config.access -eq 'direct') { 'https' } else { 'http' }
        # Probe /health from the RDP user's Python. In direct mode trust only the local certificate.
        $probe = "import os,ssl,sys,urllib.request,json;ctx=ssl.create_default_context(cafile=os.environ['HERMES_WEBUI_TLS_CERT']) if sys.argv[1].startswith('https:') else None;r=urllib.request.urlopen(sys.argv[1],context=ctx,timeout=3);assert r.status == 200"
        $url = $scheme + '://127.0.0.1:' + $config.port + '/health'
        $ready = $false
        for ($i=0; $i -lt 45 -and -not $process.HasExited; $i++) {
            $listener = Get-NetTCPConnection -LocalPort $config.port -State Listen -OwningProcess $process.Id -ErrorAction SilentlyContinue
            if ($listener) {
                try { Invoke-AgentProcess $env:HERMES_WEBUI_PYTHON @('-c',$probe,$url) $Directory (Join-Path $Directory 'health'); $ready=$true; break } catch {}
            }
            Start-Sleep -Seconds 2
        }
        if (-not $ready) { throw 'Dashboard belum siap.' }
        Set-AgentStatus $Directory 'running' 'webui'
        $process.WaitForExit()
        throw 'Dashboard telah berhenti.'
    } finally { if (-not $process.HasExited) { $process.Kill() }; $process.Dispose() }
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
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $triggers = @((New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 2)))
    $tasks = @(@{Name='Hermes-WebUI';Mode='WebUI'})
    if ($Configuration.access -eq 'tunnel') { $tasks += @{Name='Hermes-Tunnel';Mode='Tunnel'} }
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
    $directory = Join-Path $env:LOCALAPPDATA 'RdpInstaller\AgentStack'
    try {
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
            Write-Output 'Setup Hermes WebUI dijadwalkan setelah Windows selesai.'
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
            elseif ($Mode -eq 'Tunnel') {
                Invoke-AgentProcess (Join-Path $directory 'cloudflared.exe') @('tunnel','--config',(Join-Path $directory 'cloudflared.yml'),'run') $directory (Join-Path $directory 'cloudflared')
                throw 'Tunnel berhenti.'
            } elseif ($Mode -eq 'Access') {
                Set-AgentDashboardPassword $directory
                Write-Host ('Dashboard: ' + [IO.File]::ReadAllText((Join-Path $directory 'dashboard-url.txt')))
                Write-Host ('Password dashboard: ' + $env:HERMES_WEBUI_PASSWORD)
                $fingerprint = Join-Path $directory 'tls.out.log'
                if ([IO.File]::Exists($fingerprint)) { Write-Host ('SHA-256 sertifikat: ' + [IO.File]::ReadAllText($fingerprint).Trim()) }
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
        if (Test-Path -LiteralPath $directory) {
            if ($Mode -eq 'Setup' -and (Test-Path -LiteralPath (Join-Path $directory 'status.json'))) {
                $lastStatus = Get-Content -LiteralPath (Join-Path $directory 'status.json') -Raw | ConvertFrom-Json
                Set-AgentStatus $directory 'retrying' $lastStatus.phase
            }
            Write-AgentJson (Join-Path $directory ($Mode.ToLowerInvariant() + '-error.json')) @{state='retrying';phase=$Mode;updatedAt=[DateTime]::UtcNow.ToString('o')}
        }
        Write-Error 'Setup/service belum berhasil. Periksa log lokal AgentStack; tugas akan mencoba lagi.'
        exit 1
    }
}
