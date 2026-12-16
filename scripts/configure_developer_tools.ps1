# Runs on the installed Windows VPS. The only embedded data are the account name and tool IDs.
param([switch]$Register, [ValidateSet('Install','Machine','Bootstrap','Library')][string]$Mode = 'Install')
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$taskName = 'RdpInstaller-DeveloperTools'
$machineTaskName = 'RdpInstaller-DeveloperToolsMachine'
$bootstrapName = 'RdpInstaller-RegisterDeveloperTools'
$machineTools = @('git','vscode','go','php')

function New-DevTaskSettings {
    New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 6) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
}

function Register-DevMachineTask($Config) {
    if (-not ($machineTools | Where-Object { $_ -in $Config.tools })) { return }
    $triggers = @(
        (New-ScheduledTaskTrigger -AtStartup)
        (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1))
    )
    Register-ScheduledTask -TaskName $machineTaskName -Action (New-DevAction 'Machine') -Trigger $triggers -Settings (New-DevTaskSettings) -User SYSTEM -RunLevel Highest -Force | Out-Null
    Start-ScheduledTask -TaskName $machineTaskName -ErrorAction SilentlyContinue
}

function Register-DevUserTask($Config) {
    $user = Get-LocalUser -Name $Config.user -ErrorAction SilentlyContinue
    if (-not $user -or -not $user.Enabled) { return $false }
    $account = "$env:COMPUTERNAME\$($user.Name)"
    $action = New-DevAction 'Install'
    $trigger = @(
        (New-ScheduledTaskTrigger -AtLogOn -User $account)
        (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1))
    )
    $principal = New-ScheduledTaskPrincipal -UserId $user.SID.Value -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings (New-DevTaskSettings) -Force | Out-Null
    # If setup finished after the first sign-in, the user may already have a token.
    Start-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    return $true
}

function New-DevAction($ActionMode) {
    New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument (
        '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "' + $PSCommandPath + '" -Mode ' + $ActionMode)
}

function Invoke-DevCommand($Command, [string[]]$Arguments, [int[]]$SuccessCodes = @(0)) {
    & $Command @Arguments | Out-Host
    if ($LASTEXITCODE -notin $SuccessCodes) { throw "$Command berhenti dengan kode $LASTEXITCODE." }
}

function Update-DevPath {
    foreach ($name in @('NVM_HOME','NVM_SYMLINK','ChocolateyInstall')) {
        $value = [Environment]::GetEnvironmentVariable($name,'User')
        if (-not $value) { $value = [Environment]::GetEnvironmentVariable($name,'Machine') }
        if ($value) { [Environment]::SetEnvironmentVariable($name,$value,'Process') }
    }
    $env:Path = [Environment]::ExpandEnvironmentVariables(
        [Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [Environment]::GetEnvironmentVariable('Path','User'))
}

function Get-DevChocolatey {
    $choco = Join-Path $env:ProgramData 'chocolatey\bin\choco.exe'
    if (Test-Path -LiteralPath $choco) { return $choco }
    # A failed bootstrap affects every Chocolatey package. Retry in the next worker.
    if ($script:bootstrapAttempted) { throw 'Chocolatey belum tersedia.' }
    $script:bootstrapAttempted = $true
    # SHA512 published in the Chocolatey Community feed for the bootstrap package.
    $version = '2.7.5'
    $digest = 'C2j3yz9DVctC6QhP7F74Qe1FScJ/5WpZXJaY0acjfFxspD8lrUFpEPM7sPMmXP7jK1NYW8J7soq8swX5NihyQQ=='
    $expected = [BitConverter]::ToString([Convert]::FromBase64String($digest)).Replace('-','')
    $root = [IO.Path]::GetTempPath()
    $work = Join-Path $root ('rdp-dev-' + [guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($work) | Out-Null
    try {
        $zip = Join-Path $work 'chocolatey.zip'
        Invoke-WebRequest -UseBasicParsing -Uri "https://community.chocolatey.org/api/v2/package/chocolatey/$version" -OutFile $zip -TimeoutSec 90
        if ((Get-FileHash -LiteralPath $zip -Algorithm SHA512).Hash -ne $expected) { throw 'Checksum bootstrap Chocolatey tidak cocok.' }
        Expand-Archive -LiteralPath $zip -DestinationPath $work -Force
        # Chocolatey loads a DLL from this temporary directory. The child must exit
        # before Windows can remove the directory or install the first selected tool.
        $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        Invoke-DevCommand $powershell @('-NoProfile','-NonInteractive','-ExecutionPolicy','RemoteSigned','-File',(Join-Path $work 'tools\chocolateyInstall.ps1'))
        Update-DevPath
        if (-not (Test-Path -LiteralPath $choco)) { throw 'Chocolatey belum tersedia.' }
        $packageDir = Join-Path $env:ProgramData 'chocolatey\lib\chocolatey'
        [IO.Directory]::CreateDirectory($packageDir) | Out-Null
        Copy-Item -LiteralPath $zip -Destination (Join-Path $packageDir 'chocolatey.nupkg') -Force
        return $choco
    } finally {
        $resolved = (Resolve-Path -LiteralPath $work).Path
        if ($resolved -eq [IO.Path]::GetFullPath($work) -and (Split-Path $resolved -Leaf) -match '^rdp-dev-[0-9a-f]{32}$') {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}

function Install-DevPackage($Package) {
    $choco = Get-DevChocolatey
    Invoke-DevCommand $choco @('install',$Package,'--yes','--no-progress','--source=https://community.chocolatey.org/api/v2/') @(0,3010)
    Update-DevPath
}

function Install-DevChatGPT {
    if (Get-AppxPackage -Name 'OpenAI.ChatGPT*') { return }
    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $winget) {
        $package = Get-AppxPackage -Name Microsoft.DesktopAppInstaller | Select-Object -First 1
        if (-not $package) {
            try { Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe } catch {}
            $package = Get-AppxPackage -Name Microsoft.DesktopAppInstaller | Select-Object -First 1
        }
        if ($package) { $winget = Get-Command (Join-Path $package.InstallLocation 'winget.exe') -ErrorAction SilentlyContinue }
    }
    if (-not $winget) { throw 'ChatGPT memerlukan App Installer (WinGet). Coba lagi setelah WinGet tersedia.' }
    Invoke-DevCommand $winget.Source @('install','--id','9NT1R1C2HH7J','--exact','--source','msstore','--silent','--disable-interactivity','--accept-source-agreements','--accept-package-agreements')
    if (-not (Get-AppxPackage -Name 'OpenAI.ChatGPT*')) { throw 'Pemasangan ChatGPT belum terkonfirmasi di profil Windows ini.' }
}

function Install-DevNode {
    Install-DevPackage 'nvm.install'
    $lts = Invoke-RestMethod -Uri 'https://nodejs.org/dist/index.json' -TimeoutSec 60 | ForEach-Object { $_ } |
        Where-Object { $_.lts -and $_.version -match '^v\d+\.\d+\.\d+$' } | Select-Object -First 1
    if (-not $lts) { throw 'Versi Node.js LTS belum tersedia.' }
    $version = $lts.version.Substring(1)
    Invoke-DevCommand 'nvm.exe' @('install',$version)
    Invoke-DevCommand 'nvm.exe' @('use',$version)
    Update-DevPath
    $nodeVersion = & node.exe --version
    if ($LASTEXITCODE -ne 0 -or $nodeVersion -ne $lts.version) { throw 'Versi Node.js LTS belum aktif.' }
    $npm = Get-Command -Name npm.exe,npm.cmd -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $npm) { throw 'npm belum tersedia untuk Node.js aktif.' }
    Invoke-DevCommand $npm.Source @('--version')
}

function Install-DevPython {
    Install-DevPackage 'uv'
    Invoke-DevCommand 'uv.exe' @('python','install','--default','3.13')
    $bin = & uv.exe python dir --bin
    if ($LASTEXITCODE -ne 0 -or -not $bin) { throw 'Direktori Python dari uv belum ditemukan.' }
    $userPath = [Environment]::GetEnvironmentVariable('Path','User')
    if ($bin -notin ($userPath -split ';')) { [Environment]::SetEnvironmentVariable('Path', "$bin;$userPath", 'User') }
    Invoke-DevCommand (Join-Path $bin 'python.exe') @('--version')
}

function Install-DevTool($Id) {
    switch ($Id) {
        'vscode'      { Install-DevPackage 'vscode.install' }
        'antigravity' { Install-DevPackage 'antigravity-ide' }
        'chatgpt'     { Install-DevChatGPT }
        'node'        { Install-DevNode }
        'python'      { Install-DevPython }
        'rust' {
            Install-DevPackage 'visualstudio2022-workload-vctools'
            Install-DevPackage 'rustup.install'
            Invoke-DevCommand 'rustup.exe' @('default','stable')
            Invoke-DevCommand 'rustc.exe' @('--version')
            Invoke-DevCommand 'cargo.exe' @('--version')
        }
        'go'  { Install-DevPackage 'golang'; Invoke-DevCommand 'go.exe' @('version') }
        'php' {
            Install-DevPackage 'vcredist140'
            Install-DevPackage 'php'
            Invoke-DevCommand 'php.exe' @('--version')
        }
        'git' { Install-DevPackage 'git.install'; Invoke-DevCommand 'git.exe' @('--version') }
        default { throw 'Pilihan developer tools tidak dikenal.' }
    }
}

function Install-DevSelection($Config, $Directory, [switch]$Machine) {
    $failed = $false
    # The interactive pass also recovers incomplete machine installs. Keep large
    # builds and Store operations behind the CLI tools needed for first use.
    $order = $machineTools
    if (-not $Machine) { $order += @('node','python','antigravity','chatgpt','rust') }
    foreach ($id in $order) {
        if ($id -notin $Config.tools) { continue }
        $marker = Join-Path $Directory ($id + '.done')
        if (Test-Path -LiteralPath $marker) { continue }
        try {
            if ($id -eq 'chatgpt' -and (Get-CimInstance Win32_OperatingSystem).ProductType -ne 1) {
                Write-Host 'Dilewati: ChatGPT Desktop memerlukan Windows 10/11 dengan Microsoft Store.'
                continue
            }
            Write-Host "[$(Get-Date -Format HH:mm:ss)] Memasang $id..."
            Install-DevTool $id | Out-Host
            [IO.File]::WriteAllText($marker, [DateTime]::UtcNow.ToString('o'))
            Write-Host "[$(Get-Date -Format HH:mm:ss)] Siap: $id"
        } catch {
            $failed = $true
            Write-Host "[$(Get-Date -Format HH:mm:ss)] Gagal: $id. $($_.Exception.Message)"
        }
    }
    return (-not $failed)
}

function New-DevStatusShortcut($LogPath) {
    try {
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut((Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'Status developer tools.lnk'))
        $shortcut.TargetPath = "$env:SystemRoot\System32\notepad.exe"
        $shortcut.Arguments = '"' + $LogPath + '"'
        $shortcut.Save()
    } catch {
        Write-Warning "Shortcut belum tersedia. Lihat $LogPath."
    }
}

function Open-DevInstallLock($Directory) {
    # Both tasks share Chocolatey, the transcript and completion markers.
    $path = Join-Path $Directory 'install.lock'
    $deadline = [DateTime]::UtcNow.AddMinutes(20)
    while ($true) {
        try { return [IO.File]::Open($path, 'OpenOrCreate', 'ReadWrite', 'None') }
        catch [IO.IOException] {
            if ([DateTime]::UtcNow -ge $deadline) { throw }
            Start-Sleep -Seconds 3
        }
    }
}

if ($Mode -eq 'Library') { return }
$config = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('@@DEVELOPER_SELECTION@@')) | ConvertFrom-Json
if ($Register -or $Mode -eq 'Bootstrap') {
    if ($Register) {
        try { Register-DevMachineTask $config }
        catch { Write-Warning 'Pemasangan paket sistem akan dilanjutkan saat login RDP.' }
    }
    $registered = $false
    try { $registered = Register-DevUserTask $config }
    catch { Write-Warning 'Tugas pengguna belum terdaftar. Windows akan mencoba lagi.' }
    if ($registered) {
        Unregister-ScheduledTask -TaskName $bootstrapName -Confirm:$false -ErrorAction SilentlyContinue
    } elseif ($Register) {
        # Setup may run before Windows creates the RDP account.
        $triggers = @((New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -AtLogOn),
            (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1) -RepetitionDuration (New-TimeSpan -Days 1)))
        Register-ScheduledTask -TaskName $bootstrapName -Action (New-DevAction 'Bootstrap') -Trigger $triggers -User SYSTEM -RunLevel Highest -Force | Out-Null
    }
    return
}
$machine = $Mode -eq 'Machine'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if ($machine) {
    if (-not $identity.IsSystem) { throw 'Paket sistem harus dijalankan oleh tugas Windows Installer.' }
} elseif ($identity.User.Value -ne (Get-LocalUser -Name $config.user).SID.Value) {
    throw 'Akun Windows tidak sesuai dengan akun RDP yang dipilih.'
}
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$directory = Join-Path $env:ProgramData 'RdpInstaller\DeveloperTools'
[IO.Directory]::CreateDirectory($directory) | Out-Null
$log = Join-Path $directory 'setup.log'
if (-not $machine) { New-DevStatusShortcut $log }
$lock = Open-DevInstallLock $directory
try {
    Start-Transcript -Path $log -Append | Out-Null
    try {
        Update-DevPath
        $done = Install-DevSelection $config $directory -Machine:$machine
        if (-not $done) { Write-Host 'Paket yang gagal akan dicoba lagi secara otomatis.' }
    } finally { Stop-Transcript | Out-Null }
} finally { $lock.Dispose() }
if (-not $done) { exit 1 }
$completedTask = if ($machine) { $machineTaskName } else { $taskName }
Disable-ScheduledTask -TaskName $completedTask | Out-Null
