param([switch]$Unattended, [switch]$Worker)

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
    $setup = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\Setup'
    if ($setup.SystemSetupInProgress -eq 1 -or $setup.OOBEInProgress -eq 1) { return $false }
    $user = Get-LocalUser -Name $Configuration.rdpUser -ErrorAction SilentlyContinue
    if (-not $user -or -not $user.Enabled) { return $false }
    $rdp = Get-Service TermService -ErrorAction SilentlyContinue
    if (-not $rdp -or $rdp.Status -ne 'Running') { return $false }
    return [bool](Get-NetTCPConnection -State Listen -LocalPort $Configuration.rdpPort -ErrorAction SilentlyContinue)
}

function Get-RdpSystemSpecs {
    try {
        $cpu = (Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Measure-Object -Property NumberOfLogicalProcessors -Sum).Sum
        if (-not $cpu) { $cpu = (Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue).NumberOfCores }
        $cpuStr = if ($cpu) { "$cpu vCPU" } else { "" }

        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
        $ramGb = if ($os -and $os.TotalVisibleMemorySize) { [math]::Round($os.TotalVisibleMemorySize / 1MB, 1) } else { 0 }
        $ramStr = if ($ramGb -gt 0) { "$ramGb GB RAM" } else { "" }

        $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'" -ErrorAction SilentlyContinue
        $diskGb = if ($disk -and $disk.Size) { [math]::Round($disk.Size / 1GB, 0) } else { 0 }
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
    if (-not (Test-RdpWindowsSetupReady -Configuration $Configuration)) { return $false }
    try {
        $body = @{ ticket = $Configuration.notifyTicket; sshServiceReady = $SshServiceReady }
        $specs = Get-RdpSystemSpecs
        if ($specs) { $body.specs = $specs }
        $result = Invoke-RestMethod -Method Post -Uri $Configuration.notifyUrl -ContentType 'application/json' -Body (
            $body | ConvertTo-Json -Compress
        ) -TimeoutSec 20 -ErrorAction Stop
        if ($result.sent -eq $true) {
            [IO.File]::WriteAllText($Receipt, [DateTime]::UtcNow.ToString('o'))
            return $true
        }
    } catch {
        # Never include the exception request/response or notification ticket.
        Write-Output 'Laporan kesiapan belum terkirim; akan dicoba lagi.'
    }
    return $false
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
    $notified = Invoke-RdpReadyCallback -Configuration $Configuration -Receipt (Join-Path $Directory 'ready-reported.flag') -SshServiceReady ($Configuration.enableSsh -and $sshDone)
    if ($sshDone -and $notified) {
        Unregister-ScheduledTask -TaskName 'RdpInstaller-ConfigureAccess' -Confirm:$false -ErrorAction SilentlyContinue
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference = 'Stop'
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $directory = Join-Path $env:ProgramData 'RdpInstaller\Access'
    $configPath = Join-Path $directory 'configuration.json'
    try {
        if ($Worker) {
            $configuration = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
            Start-Transcript -Path (Join-Path $directory 'access.log') -Append | Out-Null
            try { Invoke-RdpAccessWorker -Configuration $configuration -Directory $directory }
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
            $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument (
                '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "' + $workerPath + '" -Worker'
            )
            $triggers = @(
                (New-ScheduledTaskTrigger -AtStartup)
                (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 2) -RepetitionDuration (New-TimeSpan -Days 7))
            )
            $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 20)
            Register-ScheduledTask -TaskName 'RdpInstaller-ConfigureAccess' -Action $action -Trigger $triggers -Settings $settings -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
            Write-Output 'Konfigurasi akses dijadwalkan setelah setup Windows selesai.'
        }
    } catch {
        Write-Error 'Setup akses Windows gagal. Periksa konfigurasi dan komponen OpenSSH pada VPS.'
        exit 1
    }
}
