param([switch]$Unattended)

# Chrome ANGLE / D3D11 WARP configuration for Windows VPS.
# WARP is built into Windows. This script does not replace system graphics DLLs.
# Reference: https://chromium.googlesource.com/chromium/src/+/main/ui/gl/gl_switches.cc

function Get-ChromeExecutable {
    foreach ($directory in @($env:ProgramW6432, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA)) {
        if ($directory) {
            $candidate = Join-Path $directory 'Google\Chrome\Application\chrome.exe'
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        }
    }
    return $null
}

function Install-ChromeBrowser {
    param([string]$InstallDirectory)

    if (-not [Environment]::Is64BitOperatingSystem) {
        throw 'Setup Chrome WARP ini memerlukan Windows x64.'
    }
    $installer = Join-Path $InstallDirectory 'googlechromestandaloneenterprise64.msi'
    $msiLog = Join-Path $InstallDirectory 'chrome-msi.log'
    $downloadUrl = 'https://dl.google.com/dl/chrome/install/googlechromestandaloneenterprise64.msi'
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    try {
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            try {
                Invoke-WebRequest -Uri $downloadUrl -OutFile $installer -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
                break
            } catch {
                if ($attempt -eq 3) { throw }
                Start-Sleep -Seconds 5
            }
        }
        $signature = Get-AuthenticodeSignature -LiteralPath $installer
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(?:^|,\s*)O=Google (?:LLC|Inc\.)(?:,|$)') {
            throw 'Signature installer Chrome tidak valid atau penerbitnya bukan Google.'
        }
        # Another startup package may briefly own the Windows Installer lock.
        for ($attempt = 1; $attempt -le 7; $attempt++) {
            $process = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -ArgumentList @(
                '/i', ('"{0}"' -f $installer), '/qn', '/norestart', '/L*v', ('"{0}"' -f $msiLog)
            ) -WindowStyle Hidden -Wait -PassThru
            if ($process.ExitCode -ne 1618 -or $attempt -eq 7) { break }
            Start-Sleep -Seconds 10
        }
        if ($process.ExitCode -notin @(0, 3010)) {
            throw "Instalasi Chrome gagal (kode $($process.ExitCode)). Lihat $msiLog"
        }
    } finally {
        if (Test-Path -LiteralPath $installer) { Remove-Item -LiteralPath $installer -Force }
    }
}

function Write-ChromeWarpLauncher {
    param(
        [string]$ChromePath,
        [string]$InstallDirectory,
        [string]$DesktopDirectory,
        [string]$ProgramsDirectory
    )

    # A dedicated per-user profile prevents an already running default Chrome
    # process from swallowing the requested ANGLE command-line switches.
    $launcher = Join-Path $InstallDirectory 'Launch-Chrome-WARP.cmd'
    $launcherContent = @'
@echo off
setlocal
set "CHROME_EXE="
if exist "%LOCALAPPDATA%\Google\Chrome\Application\chrome.exe" set "CHROME_EXE=%LOCALAPPDATA%\Google\Chrome\Application\chrome.exe"
if exist "%ProgramFiles(x86)%\Google\Chrome\Application\chrome.exe" set "CHROME_EXE=%ProgramFiles(x86)%\Google\Chrome\Application\chrome.exe"
if exist "%ProgramFiles%\Google\Chrome\Application\chrome.exe" set "CHROME_EXE=%ProgramFiles%\Google\Chrome\Application\chrome.exe"
if exist "%ProgramW6432%\Google\Chrome\Application\chrome.exe" set "CHROME_EXE=%ProgramW6432%\Google\Chrome\Application\chrome.exe"
if not defined CHROME_EXE (
  echo Chrome belum terpasang. Jalankan ulang setup Chrome WARP sebagai Administrator.
  pause
  exit /b 1
)
start "" "%CHROME_EXE%" --use-gl=angle --use-angle=d3d11-warp --user-data-dir="%LOCALAPPDATA%\RdpInstaller\Chrome-WARP" %*
'@
    Set-Content -LiteralPath $launcher -Value ($launcherContent -replace '\r?\n', "`r`n") -Encoding ASCII
    $shell = New-Object -ComObject WScript.Shell
    foreach ($directory in @($DesktopDirectory, $ProgramsDirectory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
        $shortcut = $shell.CreateShortcut((Join-Path $directory 'Google Chrome (ANGLE WARP).lnk'))
        $shortcut.TargetPath = $launcher
        $shortcut.WorkingDirectory = $InstallDirectory
        $shortcut.IconLocation = "$ChromePath,0"
        $shortcut.WindowStyle = 7
        $shortcut.Description = 'Chrome WebGL melalui ANGLE D3D11 WARP (CPU), dengan profil khusus.'
        $shortcut.Save()
    }
}

function Install-ChromeWarp {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Jalankan PowerShell sebagai Administrator.'
    }
    $installDirectory = Join-Path $env:ProgramData 'RdpInstaller'
    New-Item -ItemType Directory -Path $installDirectory -Force | Out-Null
    Start-Transcript -Path (Join-Path $installDirectory 'chrome-warp-setup.log') -Append | Out-Null
    try {
        $chrome = Get-ChromeExecutable
        # Recent Chrome includes the fix for explicit --use-angle=d3d11-warp.
        if (-not $chrome -or (Get-Item -LiteralPath $chrome).VersionInfo.FileMajorPart -lt 138) {
            Write-Host '[*] Memasang/memperbarui Chrome dari Google...'
            Install-ChromeBrowser -InstallDirectory $installDirectory
            $chrome = Get-ChromeExecutable
        }
        if (-not $chrome -or (Get-Item -LiteralPath $chrome).VersionInfo.FileMajorPart -lt 138) {
            throw 'Chrome versi yang mendukung konfigurasi ini belum tersedia.'
        }
        Write-ChromeWarpLauncher -ChromePath $chrome -InstallDirectory $installDirectory `
            -DesktopDirectory ([Environment]::GetFolderPath('CommonDesktopDirectory')) `
            -ProgramsDirectory ([Environment]::GetFolderPath('CommonPrograms'))
        Write-Host '[OK] Shortcut Google Chrome (ANGLE WARP) tersedia untuk semua pengguna.'
        Write-Host 'Buka shortcut tersebut, lalu chrome://gpu. Harapkan ANGLE_D3D11_WARP dan Microsoft Basic Render Driver.'
        Write-Host 'Konfigurasi selesai; renderer perlu diverifikasi dari sesi desktop pengguna. Tidak perlu restart Windows.'
    } finally {
        Stop-Transcript | Out-Null
    }
}

# Dot-sourcing exposes functions for isolated tests without changing the host.
if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    try {
        Install-ChromeWarp
    } catch {
        Write-Error "Setup Chrome WARP gagal: $_" -ErrorAction Continue
        exit 1
    }
}
