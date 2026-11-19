param(
    [switch]$Unattended,
    [ValidateSet('Bootstrap','Setup','Router','Hermes')][string]$Mode = 'Bootstrap'
)

$AgentStackConfiguration = $null # RDP_AGENT_STACK_CONFIGURATION
$script:AgentRouterPort = 20128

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

function Restore-AgentHermes($Configuration, $Directory) {
    $marker = Join-Path $Directory 'hermes-configured.flag'
    if (Test-Path -LiteralPath $marker) { return }
    foreach ($file in $Configuration.hermesFiles) {
        if ($file.name -cnotin @('config.yaml','.env','auth.json')) { throw 'Nama file backup tidak valid.' }
        $destination = Join-Path $env:HERMES_HOME $file.name
        $previous = $destination + '.before-rdp-restore'
        if ((Test-Path -LiteralPath $destination) -and -not (Test-Path -LiteralPath $previous)) { Copy-Item -LiteralPath $destination -Destination $previous }
        [IO.File]::WriteAllBytes($destination, [Convert]::FromBase64String($file.base64))
    }
    [IO.File]::WriteAllText($marker, 'configured')
}

function Set-AgentRouterEnvironment($Directory) {
    $stored = [IO.File]::ReadAllText((Join-Path $Directory 'router-secrets.dpapi')) | ConvertTo-SecureString
    $settings = (New-Object Net.NetworkCredential('', $stored)).Password | ConvertFrom-Json
    foreach ($property in $settings.PSObject.Properties) { [Environment]::SetEnvironmentVariable($property.Name, [string]$property.Value, 'Process') }
    $env:DATA_DIR = Join-Path $env:APPDATA '9router'
    $env:HOSTNAME = '127.0.0.1'
    $env:PORT = [string]$script:AgentRouterPort
    $env:NODE_ENV = 'production'
    $env:AUTH_COOKIE_SECURE = 'false'
    $env:BASE_URL = 'http://127.0.0.1:' + $env:PORT
    $package = Join-Path $Directory 'router\node_modules\9router'
    $env:NODE_PATH = (Join-Path $env:DATA_DIR 'runtime\node_modules') + ';' + (Join-Path $package 'app\node_modules')
    return $package
}

function Start-AgentRouter($Directory) {
    $package = Set-AgentRouterEnvironment $Directory
    $appDirectory = Join-Path $package 'app'
    $entry = Join-Path $appDirectory 'custom-server.js'
    if (-not (Test-Path -LiteralPath $entry)) { $entry = Join-Path $appDirectory 'server.js' }
    return Start-AgentProcess (Join-Path $Directory 'node-v22.23.5-win-x64\node.exe') @('--max-old-space-size=1536',$entry) $appDirectory (Join-Path $Directory '9router')
}

function Restore-AgentRouter($Configuration, $Directory) {
    $marker = Join-Path $Directory 'router-restored.flag'
    if (Test-Path -LiteralPath $marker) { return }
    $server = Start-AgentRouter $Directory
    try {
        $loggedIn = $false
        for ($attempt = 0; $attempt -lt 60; $attempt++) {
            if ($server.HasExited) { throw '9router berhenti sebelum restore.' }
            # Send the dashboard password and backup only to the process we started.
            $ownedListener = Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort $script:AgentRouterPort -State Listen -OwningProcess $server.Id -ErrorAction SilentlyContinue
            if (-not $ownedListener) { Start-Sleep -Seconds 2; continue }
            try {
                $login = Invoke-RestMethod -Method Post -Uri ($env:BASE_URL + '/api/auth/login') -ContentType 'application/json; charset=utf-8' `
                    -Body ([Text.Encoding]::UTF8.GetBytes((@{password=$Configuration.rdpPassword} | ConvertTo-Json -Compress))) -SessionVariable routerSession -TimeoutSec 5 -MaximumRedirection 0
                if ($login.success) { $loggedIn = $true; break }
            } catch { }
            Start-Sleep -Seconds 2
        }
        if (-not $loggedIn) { throw '9router belum siap menerima restore.' }
        if ($Configuration.routerBackup) {
            $body = [Convert]::FromBase64String($Configuration.routerBackup)
            $result = Invoke-RestMethod -Method Post -Uri ($env:BASE_URL + '/api/settings/database') -ContentType 'application/json; charset=utf-8' `
                -Body $body -WebSession $routerSession -TimeoutSec 60 -MaximumRedirection 0
            if (-not $result.success) { throw 'Restore 9router belum berhasil.' }
        }
        [IO.File]::WriteAllText($marker, 'initialized')
    } finally {
        if (-not $server.HasExited) { $server.Kill(); $server.WaitForExit() }
        $server.Dispose()
    }
}

function New-AgentSecret {
    $bytes = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    return [Convert]::ToBase64String($bytes)
}

function Save-AgentRouterSecrets($Directory, $DashboardPassword) {
    $path = Join-Path $Directory 'router-secrets.dpapi'
    if (Test-Path -LiteralPath $path) { return }
    $json = @{INITIAL_PASSWORD=$DashboardPassword;JWT_SECRET=(New-AgentSecret);API_KEY_SECRET=(New-AgentSecret);MACHINE_ID_SALT=(New-AgentSecret)} | ConvertTo-Json -Compress
    $secret = ConvertTo-SecureString -String $json -AsPlainText -Force
    [IO.File]::WriteAllText($path, (ConvertFrom-SecureString $secret))
}

function Install-AgentStack($Configuration, $Directory) {
    $marker = Join-Path $Directory 'setup-complete.flag'
    if (Test-Path -LiteralPath $marker) { return }
    Set-AgentStatus $Directory 'installing' 'node'
    $nodeArchive = Join-Path $Directory 'node.zip'
    $nodeDirectory = Join-Path $Directory 'node-v22.23.5-win-x64'
    $nodeMarker = Join-Path $Directory 'node-installed.flag'
    if (-not (Test-Path -LiteralPath $nodeMarker)) {
        Get-AgentDownload 'https://nodejs.org/dist/v22.23.5/node-v22.23.5-win-x64.zip' $nodeArchive '4a191082e9706866830379d577d2cc8a50c776fcd9436a8d061b063ed0d9a0e3'
        Expand-Archive -LiteralPath $nodeArchive -DestinationPath $Directory -Force
        if ((& (Join-Path $nodeDirectory 'node.exe') --version) -ne 'v22.23.5') { throw 'Runtime Node tidak sesuai.' }
        [IO.File]::WriteAllText($nodeMarker, 'v22.23.5')
    }
    $env:PATH = $nodeDirectory + ';' + $env:PATH
    $env:DATA_DIR = Join-Path $env:APPDATA '9router'
    $routerMarker = Join-Path $Directory 'router-installed.flag'
    Set-AgentStatus $Directory 'installing' '9router'
    if (-not (Test-Path -LiteralPath $routerMarker)) {
        $archive = Join-Path $Directory '9router-0.5.119.tgz'
        $hash = ([BitConverter]::ToString([Convert]::FromBase64String('3u78lwsp1+xAE0MffPE/tomgzOg01zmqWAWGlzH4lWxdePjDdH5vhER7YOJsKDjmrvR1IDPbd5Vct2zHXGgyew=='))).Replace('-','')
        Get-AgentDownload 'https://registry.npmjs.org/9router/-/9router-0.5.119.tgz' $archive $hash 'SHA512'
        Invoke-AgentProcess (Join-Path $nodeDirectory 'node.exe') @((Join-Path $nodeDirectory 'node_modules\npm\bin\npm-cli.js'),'install','--prefix',(Join-Path $Directory 'router'),'--no-audit','--no-fund',$archive) $Directory (Join-Path $Directory 'npm-install')
        $pkg = Get-Content -LiteralPath (Join-Path $Directory 'router\node_modules\9router\package.json') -Raw | ConvertFrom-Json
        if ($pkg.version -ne '0.5.119') { throw 'Versi 9router tidak sesuai.' }
        [IO.File]::WriteAllText($routerMarker, '0.5.119')
    }
    Save-AgentRouterSecrets $Directory $Configuration.rdpPassword
    Set-AgentStatus $Directory 'installing' 'hermes'
    $hermesMarker = Join-Path $Directory 'hermes-installed.flag'
    if (-not (Test-Path -LiteralPath $hermesMarker)) {
        $installer = Join-Path $Directory 'hermes-install.ps1'
        $commit = 'ae2a81ccc00e9b7c06301523e5bb09608397149c'
        Get-AgentDownload ('https://raw.githubusercontent.com/NousResearch/hermes-agent/' + $commit + '/scripts/install.ps1') $installer '9bd2c1402427414a2ac9a3c3f33c66d78073ba81bb2d15634c13a52e9615d2d7'
        Invoke-AgentProcess "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" @('-NoProfile','-NonInteractive','-ExecutionPolicy','RemoteSigned','-File',$installer,'-NonInteractive','-Commit',$commit,'-HermesHome',$env:HERMES_HOME,'-InstallDir',(Join-Path $env:HERMES_HOME 'hermes-agent'),'-SkipBrowser','-SkipComputerUse') $Directory (Join-Path $Directory 'hermes-install')
        Invoke-AgentHermes @('--version') $Directory
        [IO.File]::WriteAllText($hermesMarker, 'v0.23.2')
    }
    Set-AgentStatus $Directory 'configuring' 'hermes-profile'
    Restore-AgentHermes $Configuration $Directory
    Set-AgentStatus $Directory 'configuring' '9router-database'
    Restore-AgentRouter $Configuration $Directory
    $desktop = [Environment]::GetFolderPath('DesktopDirectory','Create')
    [IO.File]::WriteAllText((Join-Path $desktop '9router.url'), "[InternetShortcut]`r`nURL=http://127.0.0.1:20128/dashboard`r`n")
    $instructions = @'
Hermes + 9router

Buka shortcut 9router di desktop. Password awal dashboard sama dengan password RDP.
Jika belum punya backup, hubungkan provider dan buat API key di 9router.
Di PowerShell baru, jalankan hermes model untuk memilih provider dan model.
Untuk 9router, pilih endpoint kustom http://127.0.0.1:20128/v1 lalu isi API key dan ID model.
Jika memilih bot Telegram, buka bot itu dari akun yang diizinkan dan kirim /start.
Hentikan gateway lama bila memindahkan token bot yang sama.

Lihat status.json dan log di %LOCALAPPDATA%\RdpInstaller\AgentStack.
RdpInstaller-9router dan gateway opsional RdpInstaller-Hermes memakai akun RDP.
Jika password Windows berubah, perbarui password tugas di Task Scheduler.
'@
    [IO.File]::WriteAllText((Join-Path $desktop 'Hermes-9router-README.txt'), $instructions)
    Set-AgentStatus $Directory 'installed' 'applications'
    [IO.File]::WriteAllText($marker, 'installed')
}

function Register-AgentUserTasks($Configuration, $Directory) {
    $setupState = Get-ItemProperty 'HKLM:\SYSTEM\Setup'
    if ($setupState.SystemSetupInProgress -or $setupState.OOBEInProgress) { return }
    $user = Get-LocalUser -Name $Configuration.rdpUser -ErrorAction SilentlyContinue
    if (-not $user -or -not $user.Enabled) { return }
    Protect-AgentDirectory $Directory $user.SID.Value
    # The user can delete their one-time input but cannot change the SYSTEM task's code or directory.
    $inputPath = Join-Path $Directory 'configuration.json'
    $acl = Get-Acl -LiteralPath $inputPath
    $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($user.SID, 'Delete', 'Allow')))
    Set-Acl -LiteralPath $inputPath -AclObject $acl
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $triggers = @((New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 2)))
    $tasks = @(@{Name='9router';Mode='Router'})
    if ($Configuration.gatewayEnabled) { $tasks += @{Name='Hermes';Mode='Hermes'} }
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
            Write-Output 'Setup Hermes dan 9router dijadwalkan setelah Windows selesai.'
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
                Install-AgentStack (Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json) $directory
            }
            if (Test-Path -LiteralPath $configPath) { Remove-Item -LiteralPath $configPath -Force }
        } elseif (Test-Path -LiteralPath (Join-Path $directory 'setup-complete.flag')) {
            if ($Mode -eq 'Router') {
                $server = Start-AgentRouter $directory
                $server.WaitForExit()
                exit 1 # Scheduler retries even if the server exits cleanly.
            } else {
                $env:HERMES_HOME = Join-Path $env:LOCALAPPDATA 'hermes'
                Invoke-AgentHermes @('gateway','run') $directory 'hermes-gateway'
                exit 1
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
