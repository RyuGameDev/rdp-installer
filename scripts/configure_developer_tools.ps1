# Runs only on the target Windows image. No login credentials or profile data.
param([switch]$Register, [ValidateSet('Machine','Library','ChatGPT')][string]$Mode = 'Machine')
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$machineTaskName = 'RdpInstaller-DeveloperToolsMachine'
$machineTools = @('git','vscode','go','php','node','python','antigravity','chatgpt','hermes','rust')
$toolRoot = Join-Path $env:ProgramFiles 'RdpInstaller'
$sharedBin = Join-Path $toolRoot 'bin'
$chatGPTFamily = 'OpenAI.Codex_2p2nqsd0c76g0'

function Register-DevMachineTask($Config) {
    if (-not ($machineTools | Where-Object { $_ -in $Config.tools })) { return }
    $triggers = @(
        (New-ScheduledTaskTrigger -AtStartup)
        (New-ScheduledTaskTrigger -AtLogOn)
        (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1))
    )
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 6) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument (
        '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "' + $PSCommandPath + '" -Mode Machine')
    Register-ScheduledTask -TaskName $machineTaskName -Action $action -Trigger $triggers -Settings $settings -User SYSTEM -RunLevel Highest -Force | Out-Null
    Start-ScheduledTask -TaskName $machineTaskName -ErrorAction SilentlyContinue
}

function Invoke-DevCommand($Command, [string[]]$Arguments, [int[]]$SuccessCodes = @(0)) {
    & $Command @Arguments | Out-Host
    if ($LASTEXITCODE -notin $SuccessCodes) { throw "$Command berhenti dengan kode $LASTEXITCODE." }
}

function Update-DevPath {
    # Test with the PATH inherited by a clean account, never SYSTEM's personal PATH.
    foreach ($name in @('NVM_HOME','NVM_SYMLINK','RUSTUP_HOME','ChocolateyInstall')) {
        $value = [Environment]::GetEnvironmentVariable($name,'Machine')
        if ($value) { [Environment]::SetEnvironmentVariable($name,$value,'Process') }
    }
    $env:Path = [Environment]::ExpandEnvironmentVariables([Environment]::GetEnvironmentVariable('Path','Machine'))
}

function Set-DevVariable($Name, $Value) {
    [Environment]::SetEnvironmentVariable($Name, $Value, 'Machine')
    [Environment]::SetEnvironmentVariable($Name, $Value, 'Process')
}

function Merge-DevPath([string]$Current, [string]$Directory) {
    $directory = $Directory.TrimEnd('\')
    if ($directory -notmatch '^[A-Za-z]:\\' -or $directory -match '[;%"]|\\(Users|systemprofile|ServiceProfiles|AppData)(\\|$)|\\\.\.?(\\|$)') {
        throw "Folder PATH sistem tidak valid: $directory"
    }
    foreach ($entry in ($Current -split ';')) {
        if ([Environment]::ExpandEnvironmentVariables($entry.Trim().Trim('"')).TrimEnd('\') -eq $directory) { return $Current }
    }
    $result = if ($Current) { $Current.TrimEnd(';') + ';' + $directory } else { $directory }
    if ($result.Length -ge 32767) { throw 'PATH sistem terlalu panjang.' }
    return $result
}

function Add-DevPath($Directory) {
    if (-not [IO.Directory]::Exists($Directory)) { throw "Folder belum tersedia: $Directory" }
    # Preserve unexpanded entries such as %SystemRoot% and the registry value type.
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\Session Manager\Environment', $true)
    try {
        $raw = $key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $new = Merge-DevPath $raw $Directory
        if ($new -cne $raw) { $key.SetValue('Path', $new, $key.GetValueKind('Path')) }
    } finally { $key.Dispose() }
    Update-DevPath
}

function Assert-DevCommand($Name, $Directory) {
    $cmd = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cmd -or ($Directory -and $cmd.Source -ne (Join-Path $Directory $Name))) {
        throw "$Name belum tersedia di PATH sistem yang diharapkan."
    }
    return $cmd.Source
}

function Publish-DevCommand($Directory, $Name) {
    if (-not [IO.File]::Exists((Join-Path $Directory $Name))) { throw "$Name hilang dari $Directory." }
    Add-DevPath $Directory
    Assert-DevCommand $Name $Directory | Out-Null
}

function Write-DevLauncher($Name, [string[]]$Lines) {
    [IO.Directory]::CreateDirectory($sharedBin) | Out-Null
    $launcher = Join-Path $sharedBin $Name
    [IO.File]::WriteAllLines($launcher, (@('@echo off','setlocal') + $Lines), [Text.Encoding]::ASCII)
    Publish-DevCommand $sharedBin $Name
}

function Get-DevFile($Uri, $Path, $Hash, $Algorithm = 'SHA256') {
    Invoke-WebRequest -UseBasicParsing -Uri $Uri -OutFile $Path -TimeoutSec 900
    if ($Hash -and (Get-FileHash -LiteralPath $Path -Algorithm $Algorithm).Hash -ne $Hash) {
        throw "Checksum $([IO.Path]::GetFileName($Path)) tidak cocok."
    }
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

# Microsoft Store 9PLM9XGG6VKS. Its package identity is OpenAI.Codex,
# including when the displayed application name is ChatGPT.
function Get-DevChatGPTProvisioning {
    Get-AppxProvisionedPackage -Online -ErrorAction Stop | Where-Object {
        $_.DisplayName -eq 'OpenAI.Codex' -and $_.PackageName -match '^OpenAI\.Codex_[^_]+_(x64|neutral)_[^_]*_2p2nqsd0c76g0$'
    } | Select-Object -First 1
}

function Test-DevChatGPTManifest($Manifest) {
    $id = $Manifest.Package.Identity
    if ($id.Name -ne 'OpenAI.Codex' -or $id.ProcessorArchitecture -ne 'x64' -or
        $id.Publisher -ne 'CN=50BDFD77-8903-4850-9FFE-6E8522F64D5B' -or
        $Manifest.Package.Applications.Application.Id -notcontains 'App') {
        throw 'MSIX tidak cocok dengan produk ChatGPT 9PLM9XGG6VKS.'
    }
}

function Install-DevChatGPT($Work) {
    $app = Get-DevChatGPTProvisioning
    if (-not $app) {
        $msix = Join-Path $Work 'ChatGPT.msix'
        $license = Join-Path $Work 'ChatGPT-License.xml'
        # Official, rolling Store-signed build. Windows validates the package
        # signature and offline license when provisioning the online image.
        Get-DevFile 'https://persistent.oaistatic.com/codex-app-prod/ChatGPT-x64.msix' $msix
        Get-DevFile 'https://persistent.oaistatic.com/codex-app-prod/ChatGPT-License.xml' $license
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive = [IO.Compression.ZipFile]::OpenRead($msix)
        try {
            $stream = $archive.GetEntry('AppxManifest.xml').Open()
            try {
                $manifest = New-Object System.Xml.XmlDocument
                $manifest.XmlResolver = $null
                $manifest.Load($stream)
                Test-DevChatGPTManifest $manifest
            } finally { $stream.Dispose() }
        } finally { $archive.Dispose() }
        Add-AppxProvisionedPackage -Online -PackagePath $msix -LicensePath $license -Regions all -ErrorAction Stop | Out-Null
        $app = Get-DevChatGPTProvisioning
    }
    if (-not $app) { throw 'ChatGPT belum tersedia untuk semua akun Windows.' }
    Write-DevLauncher 'chatgpt.cmd' @(
        '"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "%SystemRoot%\System32\rdp-developer-tools.ps1" -Mode ChatGPT'
    )
}

function Start-DevChatGPT {
    # A user who was already signed in during provisioning need not wait
    # until next sign-in to register the provisioned app for this profile.
    $app = Get-AppxPackage -Name OpenAI.Codex | Where-Object PackageFamilyName -eq $chatGPTFamily
    if (-not $app) {
        Add-AppxPackage -RegisterByFamilyName -MainPackage $chatGPTFamily -ErrorAction Stop
        $app = Get-AppxPackage -Name OpenAI.Codex | Where-Object PackageFamilyName -eq $chatGPTFamily
    }
    if (-not $app) { throw 'Masuk ulang ke Windows untuk mendaftarkan ChatGPT.' }
    Start-Process -FilePath "$env:SystemRoot\explorer.exe" -ArgumentList ("shell:AppsFolder\" + $chatGPTFamily + '!App')
}

function Install-DevNode($Work) {
    # The current nvm.install package uses LOCALAPPDATA. Use the official
    # standalone NVM distribution with an administrator-managed symlink.
    $root = Join-Path $toolRoot 'nvm'
    $link = Join-Path $toolRoot 'nodejs'
    $archive = Join-Path $Work 'nvm.zip'
    Get-DevFile 'https://github.com/nvm-windows/nvm/releases/download/1.2.2/nvm-noinstall.zip' $archive '74232ea51c060ecd44ecf2cebee314ed9e3f6da56e1f9484d8d46c4e8bb6ae0e'
    Expand-Archive -LiteralPath $archive -DestinationPath $root -Force
    $settings = @("root: $root", "path: $link", 'arch: 64', 'proxy: none')
    [IO.File]::WriteAllLines((Join-Path $root 'settings.txt'),$settings,[Text.UTF8Encoding]::new($false))
    Set-DevVariable 'NVM_HOME' $root
    Set-DevVariable 'NVM_SYMLINK' $link
    Publish-DevCommand $root 'nvm.exe'
    $lts = Invoke-RestMethod -Uri 'https://nodejs.org/dist/index.json' -TimeoutSec 60 | ForEach-Object { $_ } |
        Where-Object { $_.lts -and $_.version -match '^v\d+\.\d+\.\d+$' } | Select-Object -First 1
    if (-not $lts) { throw 'Versi Node.js LTS belum tersedia.' }
    $version = $lts.version.Substring(1)
    Invoke-DevCommand 'nvm.exe' @('install',$version,'64')
    Invoke-DevCommand 'nvm.exe' @('use',$version,'64')
    Publish-DevCommand $link 'node.exe'
    $nodeVersion = & node.exe --version
    if ($LASTEXITCODE -ne 0 -or $nodeVersion -ne $lts.version) { throw 'Versi Node.js LTS belum aktif.' }
    Invoke-DevCommand (Assert-DevCommand 'npm.cmd' $link) @('--version')
}

function Install-DevPython {
    Install-DevPackage 'uv'
    Publish-DevCommand (Join-Path $env:ProgramData 'chocolatey\bin') 'uv.exe'
    # Only direct the installer to the shared interpreter. User-created
    # environments and caches still belong to their respective owners.
    $env:UV_PYTHON_INSTALL_DIR = Join-Path $toolRoot 'python'
    $env:UV_PYTHON_BIN_DIR = Join-Path $toolRoot 'python-bin'
    try {
        Invoke-DevCommand 'uv.exe' @('python','install','--default','3.13')
        Publish-DevCommand $env:UV_PYTHON_BIN_DIR 'python.exe'
        Invoke-DevCommand 'python.exe' @('--version')
    } finally {
        Remove-Item Env:UV_PYTHON_INSTALL_DIR,Env:UV_PYTHON_BIN_DIR -ErrorAction SilentlyContinue
    }
}

function Install-DevRust {
    Install-DevPackage 'visualstudio2022-workload-vctools'
    Set-DevVariable 'RUSTUP_HOME' (Join-Path $toolRoot 'rustup')
    # rustup-init writes its binaries to CARGO_HOME. Do not publish CARGO_HOME
    # to other users: Cargo credentials, downloads and caches must stay private.
    $env:CARGO_HOME = Join-Path $toolRoot 'cargo'
    $bin = Join-Path $env:CARGO_HOME 'bin'
    try {
        Install-DevPackage 'rustup.install'
        Invoke-DevCommand (Join-Path $bin 'rustup.exe') @('default','stable')
    } finally {
        Remove-Item Env:CARGO_HOME -ErrorAction SilentlyContinue
    }
    # Use the installed compiler directly so standard accounts do not need
    # to update the shared rustup store when running rustc or cargo.
    $stable = Join-Path $env:RUSTUP_HOME 'toolchains\stable-x86_64-pc-windows-msvc\bin'
    Publish-DevCommand $stable 'rustc.exe'
    Publish-DevCommand $stable 'cargo.exe'
    Publish-DevCommand $bin 'rustup.exe'
    Invoke-DevCommand 'rustc.exe' @('--version')
    Invoke-DevCommand 'cargo.exe' @('--version')
}

function New-DevMenuShortcut($Name, $Target) {
    $menu = [Environment]::GetFolderPath('CommonPrograms')
    $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $menu $Name))
    $shortcut.TargetPath = $Target
    $shortcut.WorkingDirectory = Split-Path -Parent $Target
    $shortcut.Save()
}

function Install-DevAntigravity($Work) {
    # The IDE is the Inno Setup distribution. The similarly named Hub is a
    # different product. Force a trusted destination even on a user build.
    $root = Join-Path $toolRoot 'Antigravity IDE'
    $setup = Join-Path $Work 'antigravity-ide.exe'
    Get-DevFile 'https://edgedl.me.gvt1.com/edgedl/release2/j0qc3/antigravity/stable/2.10.0-5643617398816768/windows-x64/Antigravity%20IDE.exe' $setup '9e15b8febad544327855a006c91245f95355a3187028a7e3d7982489e5a41e3d'
    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /ALLUSERS /NOCLOSEAPPLICATIONS /NORESTARTAPPLICATIONS /MERGETASKS="!runcode" /DIR="' + $root + '"'
    $proc = Start-Process -FilePath $setup -ArgumentList $arguments -WindowStyle Hidden -PassThru
    # Wait for the installer, not unrelated IDE processes in logged-on sessions.
    if (-not $proc.WaitForExit(900000) -or $proc.ExitCode -notin @(0,3010)) { throw 'Pemasangan Antigravity IDE belum berhasil.' }
    $exe = Get-ChildItem -LiteralPath $root -File -Filter 'Antigravity*.exe' |
        Where-Object { $_.Name -in @('Antigravity IDE.exe','Antigravity.exe') } | Select-Object -First 1
    if (-not $exe) { throw 'Antigravity IDE tidak ditemukan di Program Files.' }
    New-DevMenuShortcut 'Antigravity IDE.lnk' $exe.FullName
    $bin = Join-Path $root 'bin'
    if (Test-Path -LiteralPath $bin) { Add-DevPath $bin }
    if ([IO.File]::Exists((Join-Path $bin 'antigravity.cmd'))) {
        Assert-DevCommand 'antigravity.cmd' $bin | Out-Null
    } else {
        Write-DevLauncher 'antigravity.cmd' @(('start "" "%~dp0..\Antigravity IDE\' + $exe.Name + '" %*'))
    }
}

function Install-DevHermes($Work) {
    # Only the code, runtime and launchers are shared. The agent worker imports
    # the backup and sets up WebUI, OAuth and tunnels in the chosen profile.
    $root = Join-Path $toolRoot 'Hermes'
    $source = Join-Path $root 'hermes-agent'
    $exe = Join-Path $root 'bin\hermes.exe'
    $commit = 'ae2a81ccc00e9b7c06301523e5bb09608397149c'
    $installer = Join-Path $Work 'hermes-install.ps1'
    Get-DevFile ('https://raw.githubusercontent.com/NousResearch/hermes-agent/' + $commit + '/scripts/install.ps1') $installer '9bd2c1402427414a2ac9a3c3f33c66d78073ba81bb2d15634c13a52e9615d2d7'
    $env:HERMES_RUNTIME_DIR = Join-Path $root 'tools'
    try {
        Invoke-DevCommand "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" @('-NoProfile','-NonInteractive','-ExecutionPolicy','RemoteSigned','-File',$installer,'-NonInteractive','-Commit',$commit,'-HermesHome',$root,'-InstallDir',$source,'-SkipBrowser','-SkipComputerUse')
        $env:HERMES_HOME = Join-Path $Work 'profile-test'
        Invoke-DevCommand $exe @('--version')
    } finally {
        Remove-Item Env:HERMES_HOME,Env:HERMES_RUNTIME_DIR -ErrorAction SilentlyContinue
    }
    [IO.Directory]::CreateDirectory($sharedBin) | Out-Null
    $agy = Join-Path $sharedBin 'agy.exe'
    Get-DevFile 'https://storage.googleapis.com/antigravity-public/antigravity-cli/1.5.14-5302690847260672/windows-x64/cli_windows_x64.exe' (Join-Path $Work 'agy.exe') '785548b23242ec9112759bb4b525d94a3d4d2e9868e5cedb9ea34e5ce01dbb00abf5de66c41d8f4903e8a4379445f685483f999ece91867bfbd9d4812760d835' 'SHA512'
    Copy-Item -LiteralPath (Join-Path $Work 'agy.exe') -Destination $agy -Force
    Write-DevLauncher 'hermes.cmd' @(
        'if not defined HERMES_HOME set "HERMES_HOME=%LOCALAPPDATA%\hermes"',
        'set "HERMES_RUNTIME_DIR=%~dp0..\Hermes\tools"',
        '"%~dp0..\Hermes\bin\hermes.exe" %*'
    )
    Assert-DevCommand 'agy.exe' $sharedBin | Out-Null
    [IO.File]::WriteAllText((Join-Path $root 'ready.flag'),$commit)
}

function Install-DevTool($Id, $Work) {
    switch ($Id) {
        'git' {
            Install-DevPackage 'git.install'
            Publish-DevCommand (Join-Path $env:ProgramFiles 'Git\cmd') 'git.exe'
            Invoke-DevCommand 'git.exe' @('--version')
        }
        'vscode' {
            Install-DevPackage 'vscode.install'
            Publish-DevCommand (Join-Path $env:ProgramFiles 'Microsoft VS Code\bin') 'code.cmd'
        }
        'go' {
            Install-DevPackage 'golang'
            Publish-DevCommand (Join-Path $env:ProgramFiles 'Go\bin') 'go.exe'
            Invoke-DevCommand 'go.exe' @('version')
        }
        'php' {
            Install-DevPackage 'vcredist140'
            Install-DevPackage 'php'
            $php = Assert-DevCommand 'php.exe'
            Publish-DevCommand (Split-Path -Parent $php) 'php.exe'
            Invoke-DevCommand $php @('--version')
        }
        'node'        { Install-DevNode $Work }
        'python'      { Install-DevPython }
        'antigravity' { Install-DevAntigravity $Work }
        'chatgpt'     { Install-DevChatGPT $Work }
        'hermes'      { Install-DevHermes $Work }
        'rust'        { Install-DevRust }
        default { throw 'Pilihan developer tools tidak dikenal.' }
    }
}

function Install-DevSelection($Config, $Directory, $Work) {
    $failed = $false
    foreach ($id in $machineTools) {
        if ($id -notin $Config.tools) { continue }
        # Old markers only confirmed installation for the initial RDP user.
        $marker = Join-Path $Directory ($id + '.machine.done')
        if (Test-Path -LiteralPath $marker) { continue }
        try {
            if ($id -eq 'chatgpt') {
                $os = Get-CimInstance Win32_OperatingSystem
                if ($os.ProductType -ne 1 -or [int]$os.BuildNumber -lt 19041) {
                    Write-Host 'Dilewati: ChatGPT memerlukan Windows 10 build 19041 atau Windows 11 dengan dukungan MSIX.'
                    continue
                }
            }
            Write-Host "[$(Get-Date -Format HH:mm:ss)] Memasang $id untuk semua akun Windows..."
            Install-DevTool $id $Work | Out-Host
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
        $shortcut = $shell.CreateShortcut((Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'Status developer tools.lnk'))
        $shortcut.TargetPath = "$env:SystemRoot\System32\notepad.exe"
        $shortcut.Arguments = '"' + $LogPath + '"'
        $shortcut.Save()
    } catch {
        Write-Warning "Shortcut belum tersedia. Lihat $LogPath."
    }
}

if ($Mode -eq 'Library') { return }
if ($Mode -eq 'ChatGPT') { Start-DevChatGPT; return }
$config = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('@@DEVELOPER_SELECTION@@')) | ConvertFrom-Json
if ($Register) {
    Register-DevMachineTask $config
    return
}
if (-not [Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) {
    throw 'Paket sistem harus dijalankan oleh tugas Windows Installer.'
}
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$directory = Join-Path $env:ProgramData 'RdpInstaller\DeveloperTools'
[IO.Directory]::CreateDirectory($directory) | Out-Null
$log = Join-Path $directory 'setup.log'
New-DevStatusShortcut $log
# A single SYSTEM task owns Chocolatey, the log and all completion markers.
# Keep executable downloads under Program Files, never a user-writable folder.
$work = Join-Path $toolRoot ('setup-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($work) | Out-Null
try {
    Start-Transcript -Path $log -Append | Out-Null
    try {
        Update-DevPath
        $done = Install-DevSelection $config $directory $work
        if (-not $done) { Write-Host 'Paket yang gagal akan dicoba lagi secara otomatis.' }
    } finally { Stop-Transcript | Out-Null }
} finally {
    $resolved = (Resolve-Path -LiteralPath $work).Path
    if ($resolved -eq $work -and (Split-Path $resolved -Parent) -eq $toolRoot -and (Split-Path $resolved -Leaf) -match '^setup-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
if (-not $done) { exit 1 }
Disable-ScheduledTask -TaskName $machineTaskName | Out-Null
