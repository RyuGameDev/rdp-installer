param([switch]$Unattended, [switch]$Worker, [switch]$Notify)

$RdpAccessConfiguration = $null # RDP_ACCESS_CONFIGURATION

function Install-RdpOpenSsh {
    param([string]$Directory)
    if (Get-Service sshd -ErrorAction SilentlyContinue) { return }
    try {
        Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' -ErrorAction Stop | Out-Null
        if (Get-Service sshd -ErrorAction SilentlyContinue) { return }
    } catch {
        Write-Output 'OpenSSH bawaan belum tersedia; mencoba paket Microsoft.'
    }
    # Some custom images remove Features on Demand. Use Microsoft's signed
    # portable MSI as a fallback; never execute an unsigned downloaded script.
    $installer = Join-Path $Directory 'OpenSSH-Win64.msi'
    $url = 'https://github.com/PowerShell/Win32-OpenSSH/releases/download/10.0.0.0p2-Preview/OpenSSH-Win64-v10.0.0.0.msi'
    try {
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $installer -TimeoutSec 180 -ErrorAction Stop
        $signature = Get-AuthenticodeSignature -LiteralPath $installer
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(?:^|,\s*)O=Microsoft Corporation(?:,|$)') {
            throw 'Signature OpenSSH tidak valid.'
        }
        $process = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -ArgumentList @(
            '/i', ('"{0}"' -f $installer), '/qn', '/norestart', 'ADDLOCAL=Server'
        ) -WindowStyle Hidden -Wait -PassThru
        if ($process.ExitCode -notin @(0, 3010)) { throw 'Instalasi OpenSSH gagal.' }
        if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) { throw 'Service OpenSSH belum tersedia.' }
    } finally {
        if (Test-Path -LiteralPath $installer) { Remove-Item -LiteralPath $installer -Force }
    }
}

function New-RdpSshConfig {
    param([string]$Username, [int]$Port, [string]$BinaryDirectory)
    if ($Username -notmatch '^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,19}$' -or $Port -lt 1 -or $Port -gt 65535) {
        throw 'User atau port SSH tidak valid.'
    }
    $sftp = (Join-Path $BinaryDirectory 'sftp-server.exe').Replace('\', '/')
    return @(
        '# Managed by RDP Installer. Uses the existing Windows RDP account.'
        "Port $Port"
        'PasswordAuthentication yes'
        'PubkeyAuthentication yes'
        'PermitEmptyPasswords no'
        'MaxAuthTries 3'
        ('AllowUsers ' + $Username.ToLowerInvariant())
        ('Subsystem sftp "' + $sftp + '"')
        'Match Group administrators'
        '    AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys'
    ) -join "`r`n"
}

function Enable-RdpSshAccess {
    param($Configuration, [string]$Directory)
    Install-RdpOpenSsh -Directory $Directory
    $service = Get-CimInstance Win32_Service -Filter "Name='sshd'"
    $servicePath = [Environment]::ExpandEnvironmentVariables($service.PathName)
    $match = [regex]::Match($servicePath, '^(?:"([^"]+)"|(.+?\.exe))(?:\s|$)')
    if (-not $match.Success) { throw 'Lokasi service OpenSSH tidak valid.' }
    $executable = if ($match.Groups[1].Success) { $match.Groups[1].Value } else { $match.Groups[2].Value }
    $binaryDirectory = Split-Path -Parent $executable
    $keygen = Join-Path $binaryDirectory 'ssh-keygen.exe'
    & $keygen -A
    if ($LASTEXITCODE -ne 0) { throw 'Pembuatan host key gagal.' }

    $configFile = Join-Path $env:ProgramData 'ssh\sshd_config'
    if ((Test-Path -LiteralPath $configFile) -and -not (Test-Path -LiteralPath ($configFile + '.rdp-backup'))) {
        Copy-Item -LiteralPath $configFile -Destination ($configFile + '.rdp-backup')
    }
    $content = New-RdpSshConfig -Username $Configuration.rdpUser -Port $Configuration.windowsSshPort -BinaryDirectory $binaryDirectory
    [IO.File]::WriteAllText($configFile, $content + "`r`n", (New-Object Text.UTF8Encoding($false)))
    & $executable -t -f $configFile
    if ($LASTEXITCODE -ne 0) {
        if (Test-Path -LiteralPath ($configFile + '.rdp-backup')) {
            Copy-Item -LiteralPath ($configFile + '.rdp-backup') -Destination $configFile -Force
        }
        throw 'Validasi konfigurasi SSH gagal.'
    }

    $rule = 'RdpInstaller-OpenSSH'
    if (Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue) {
        Remove-NetFirewallRule -Name $rule
    }
    New-NetFirewallRule -Name $rule -DisplayName 'RDP Installer OpenSSH' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort $Configuration.windowsSshPort -Profile Any | Out-Null
    if (Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue) {
        Disable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' | Out-Null
    }
    Set-Service -Name sshd -StartupType Automatic
    & "$env:SystemRoot\System32\sc.exe" failure sshd reset= 86400 actions= restart/5000/restart/15000/restart/60000 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Konfigurasi pemulihan service SSH gagal.' }
    & "$env:SystemRoot\System32\sc.exe" failureflag sshd 1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Konfigurasi pemulihan service SSH gagal.' }
    $shellKey = 'HKLM:\SOFTWARE\OpenSSH'
    if (-not (Test-Path -LiteralPath $shellKey)) { New-Item -Path $shellKey -Force | Out-Null }
    New-ItemProperty -LiteralPath $shellKey -Name DefaultShell -PropertyType String -Value "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Force | Out-Null
    Restart-Service sshd -ErrorAction Stop
    (Get-Service sshd).WaitForStatus('Running', [TimeSpan]::FromSeconds(30))
    Write-Output 'SSH dikonfigurasi dengan akun RDP, startup otomatis, dan pemulihan service.'
}

function Test-RdpWindowsSetupReady {
    param($Configuration)
    $setup = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\Setup' -ErrorAction SilentlyContinue
    if (-not $setup -or $setup.SystemSetupInProgress -eq 1 -or $setup.OOBEInProgress -eq 1) { return $false }
    $user = Get-LocalUser -Name $Configuration.rdpUser -ErrorAction SilentlyContinue
    if (-not $user -or -not $user.Enabled) { return $false }
    $rdp = Get-Service TermService -ErrorAction SilentlyContinue
    if (-not $rdp -or $rdp.Status -ne 'Running') { return $false }
    $listeners = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()
    return $listeners.Port -contains [int]$Configuration.rdpPort
}

function Get-RdpSystemSpecs {
    try {
        $cpuStr = "$([Environment]::ProcessorCount) vCPU"
        $os = Get-CimInstance Win32_OperatingSystem -OperationTimeoutSec 3 -ErrorAction SilentlyContinue
        $ramGb = if ($os -and $os.TotalVisibleMemorySize) { [math]::Round($os.TotalVisibleMemorySize / 1MB, 1) } else { 0 }
        $ramStr = if ($ramGb -gt 0) { "$ramGb GB RAM" } else { "" }

        $disk = [IO.DriveInfo]::new($env:SystemDrive)
        $diskGb = if ($disk.IsReady) { [math]::Round($disk.TotalSize / 1GB, 0) } else { 0 }
        $diskStr = if ($diskGb -gt 0) { "$diskGb GB" } else { "" }

        return [PSCustomObject]@{
            cpu = $cpuStr
            ram = $ramStr
            disk = $diskStr
        }
    } catch {
        return $null
    }
}

function Invoke-RdpReadyCallback {
    param($Configuration, [string]$Receipt, [bool]$SshServiceReady = $false)
    if (Test-Path -LiteralPath $Receipt) { return $true }
    if (-not $Configuration.notifyTicket) { return $true }
    if (-not (Test-RdpWindowsSetupReady -Configuration $Configuration)) { return $null }
    try {
        $body = @{ ticket = $Configuration.notifyTicket; sshServiceReady = $SshServiceReady }
        $specs = Get-RdpSystemSpecs
        if ($specs) { $body.specs = $specs }
        $result = Invoke-RestMethod -UseBasicParsing -Method Post -Uri $Configuration.notifyUrl -ContentType 'application/json' -Body (
            $body | ConvertTo-Json -Compress
        ) -TimeoutSec 20 -ErrorAction Stop
        if ($result.sent -is [bool] -and $result.sent) {
            [IO.File]::WriteAllText($Receipt, [DateTime]::UtcNow.ToString('o'))
            return $true
        }
    } catch {
        # Never include the exception request/response or notification ticket.
        Write-Host 'Laporan kesiapan belum terkirim. Akan dicoba lagi.'
    }
    return $false
}

function Invoke-RdpNotificationWorker {
    param($Configuration, [string]$Directory)
    $receipt = Join-Path $Directory 'ready-reported.flag'
    $sshMarker = Join-Path $Directory 'ssh-configured.flag'
    $failures = 0
    # Poll locally during setup. Limit actual network retries in each run.
    for ($check = 0; $check -lt 12; $check++) {
        $sshReady = $Configuration.enableSsh -and (Test-Path -LiteralPath $sshMarker) -and
            (Get-Service sshd -ErrorAction SilentlyContinue).Status -eq 'Running'
        $sent = Invoke-RdpReadyCallback -Configuration $Configuration -Receipt $receipt -SshServiceReady $sshReady
        if ($sent -eq $true) {
            Unregister-ScheduledTask -TaskName 'RdpInstaller-NotifyReady' -Confirm:$false -ErrorAction SilentlyContinue
            return
        }
        if ($null -ne $sent) {
            $failures++
            if ($failures -ge 3) { return }
        }
        if ($check -lt 11) { Start-Sleep -Seconds 5 }
    }
}

function Invoke-RdpAccessWorker {
    param($Configuration, [string]$Directory)
    if (-not (Test-RdpWindowsSetupReady -Configuration $Configuration)) { return }
    $sshDone = -not $Configuration.enableSsh
    if ($Configuration.enableSsh) {
        try {
            $marker = Join-Path $Directory 'ssh-configured.flag'
            if (-not (Test-Path -LiteralPath $marker)) {
                Enable-RdpSshAccess -Configuration $Configuration -Directory $Directory
                [IO.File]::WriteAllText($marker, 'configured')
            } elseif ((Get-Service sshd).Status -ne 'Running') {
                Start-Service sshd -ErrorAction Stop
            }
            $sshDone = (Get-Service sshd).Status -eq 'Running'
        } catch {
            Write-Output 'Konfigurasi SSH belum berhasil; tugas akan mencoba lagi.'
        }
    }
    if ($sshDone) {
        Unregister-ScheduledTask -TaskName 'RdpInstaller-ConfigureAccess' -Confirm:$false -ErrorAction SilentlyContinue
    }
}

function Register-RdpAccessTask {
    param([string]$Name, [string]$WorkerPath, [string]$Mode)
    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument (
        '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "' + $WorkerPath + '" -' + $Mode
    )
    $triggers = @(
        (New-ScheduledTaskTrigger -AtStartup)
        (New-ScheduledTaskTrigger -AtLogOn)
        (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1) -RepetitionDuration (New-TimeSpan -Days 7))
    )
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 20)
    Register-ScheduledTask -TaskName $Name -Action $action -Trigger $triggers -Settings $settings -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
    Start-ScheduledTask -TaskName $Name -ErrorAction SilentlyContinue
}

function Register-RdpAccessTasks {
    param($Configuration, [string]$WorkerPath)
    try {
        if ($Configuration.notifyTicket) {
            Register-RdpAccessTask 'RdpInstaller-NotifyReady' $WorkerPath 'Notify'
        }
    } finally {
        if ($Configuration.enableSsh) {
            Register-RdpAccessTask 'RdpInstaller-ConfigureAccess' $WorkerPath 'Worker'
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $directory = Join-Path $env:ProgramData 'RdpInstaller\Access'
    $configPath = Join-Path $directory 'configuration.json'
    try {
        if ($Worker -or $Notify) {
            $configuration = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
            $logName = if ($Notify) { 'notification.log' } else { 'access.log' }
            Start-Transcript -Path (Join-Path $directory $logName) -Append | Out-Null
            try {
                if ($Notify) { Invoke-RdpNotificationWorker -Configuration $configuration -Directory $directory }
                else { Invoke-RdpAccessWorker -Configuration $configuration -Directory $directory }
            }
            finally { Stop-Transcript | Out-Null }
        } else {
            $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
            if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Jalankan sebagai Administrator.' }
            if (-not $RdpAccessConfiguration) { throw 'Konfigurasi akses installer belum disertakan.' }
            if (-not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force | Out-Null }
            $acl = New-Object Security.AccessControl.DirectorySecurity
            $acl.SetAccessRuleProtection($true, $false)
            foreach ($sid in @('S-1-5-18', 'S-1-5-32-544')) {
                $identity = New-Object Security.Principal.SecurityIdentifier($sid)
                $rule = New-Object Security.AccessControl.FileSystemAccessRule($identity, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
                $acl.AddAccessRule($rule)
            }
            Set-Acl -LiteralPath $directory -AclObject $acl
            $RdpAccessConfiguration | ConvertTo-Json -Compress | Set-Content -LiteralPath $configPath -Encoding UTF8
            $workerPath = Join-Path $directory 'configure_windows_access.ps1'
            if ([IO.Path]::GetFullPath($PSCommandPath) -ne [IO.Path]::GetFullPath($workerPath)) {
                Copy-Item -LiteralPath $PSCommandPath -Destination $workerPath -Force
            }
            Register-RdpAccessTasks -Configuration $RdpAccessConfiguration -WorkerPath $workerPath
            Write-Output 'Konfigurasi akses dijadwalkan setelah setup Windows selesai.'
        }
    } catch {
        Write-Error 'Setup akses Windows gagal. Periksa konfigurasi dan komponen OpenSSH pada VPS.'
        exit 1
    }
}
