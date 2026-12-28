[CmdletBinding(DefaultParameterSetName='Install')]
param(
    [Parameter(ParameterSetName='Install')][switch]$Unattended,
    [Parameter(Mandatory,ParameterSetName='WebPlay')][ValidateSet('Normal','Ringan')][string]$WebPlay,
    [Parameter(ParameterSetName='WebPlay')][switch]$CheckOnly
)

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

function Get-WebPlayDxgiRows {
    if (-not ('RdpWebPlay.DxgiReader' -as [type])) {
        Add-Type -Language CSharp -ErrorAction Stop -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Runtime.InteropServices;
namespace RdpWebPlay {
    public sealed class Candidate {
        public string Name;
        public uint Vendor, Device, Low, Flags, Outputs;
        public int High;
        public string Luid {
            get { return High.ToString(CultureInfo.InvariantCulture) + "," +
                         Low.ToString(CultureInfo.InvariantCulture); }
        }
    }
    public static class DxgiReader {
        [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
        private struct Desc1 {
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)]
            public string Name;
            public uint Vendor, Device, Subsystem, Revision;
            public UIntPtr LocalVideo, LocalSystem, SharedSystem;
            public uint Low;
            public int High;
            public uint Flags;
        }
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        [DllImport("dxgi.dll", ExactSpelling=true)]
        private static extern int CreateDXGIFactory1(ref Guid iid, out IntPtr factory);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int Next(IntPtr self, uint index, out IntPtr item);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int GetDesc1(IntPtr self, out Desc1 desc);
        private static T Method<T>(IntPtr self, int offset) where T : class {
            IntPtr address = Marshal.ReadIntPtr(Marshal.ReadIntPtr(self), offset * IntPtr.Size);
            return (T)(object)Marshal.GetDelegateForFunctionPointer(address, typeof(T));
        }
        private const int NotFound = unchecked((int)0x887A0002);
        public static Candidate[] Read() {
            var output = new List<Candidate>();
            Guid iid = new Guid("770aae78-f26f-4dba-a829-253c83d1b387");
            IntPtr factory;
            Marshal.ThrowExceptionForHR(CreateDXGIFactory1(ref iid, out factory));
            try {
                // IDXGIFactory1::EnumAdapters1, IDXGIAdapter1::GetDesc1,
                // IDXGIAdapter::EnumOutputs. Slots include inherited COM methods.
                Next adapters = Method<Next>(factory,12);
                for (uint index=0; ; index++) {
                    IntPtr adapter;
                    int hr = adapters(factory,index,out adapter);
                    if (hr==NotFound) break;
                    Marshal.ThrowExceptionForHR(hr);
                    try {
                        Desc1 desc;
                        Marshal.ThrowExceptionForHR(Method<GetDesc1>(adapter,10)(adapter,out desc));
                        Next outputs = Method<Next>(adapter,7);
                        uint count=0;
                        for (;;) {
                            IntPtr display;
                            int rc=outputs(adapter,count,out display);
                            if (rc==NotFound) break;
                            Marshal.ThrowExceptionForHR(rc);
                            Marshal.Release(display);
                            count++;
                        }
                        output.Add(new Candidate { Name=desc.Name, Vendor=desc.Vendor, Device=desc.Device,
                            Low=desc.Low, High=desc.High, Flags=desc.Flags, Outputs=count });
                    } finally { Marshal.Release(adapter); }
                }
            } finally { Marshal.Release(factory); }
            return output.ToArray();
        }
    }
}
'@
    }
    [RdpWebPlay.DxgiReader]::Read()
}

function Select-WebPlayAdapter {
    param([object[]]$Rows)
    # Heuristik dari VM uji. Flag DXGI yang kosong tidak membuktikan GPU fisik.
    $Rows | Where-Object {
        $_.Vendor -eq 0x1414 -and $_.Device -eq 0x008c -and
        ($_.Flags -band 3) -eq 0 -and $_.Luid -match '^-?[0-9]+,[0-9]+$'
    } | Sort-Object Outputs,Low,High | Select-Object -First 1
}

function Get-WebPlayPlan {
    param([ValidateSet('Normal','Ringan')][string]$Mode)
    # Resolve the adapter and the profile at launch, never in the startup account.
    $chrome = Get-ChromeExecutable
    if (-not $chrome) { throw 'Chrome tidak ditemukan. Jalankan ulang setup Chrome WARP.' }
    $adapter = Select-WebPlayAdapter -Rows @(Get-WebPlayDxgiRows)
    if (-not $adapter) {
        throw 'Tidak ada adaptor Microsoft yang cocok untuk Web Play. Coba Chrome biasa jika ada GPU. Shortcut ANGLE WARP masih tersedia untuk WebGL.'
    }
    $profileDir = Join-Path $env:LOCALAPPDATA 'RdpInstaller\Chrome-WARP'
    $arguments = @(
        ('--user-data-dir="{0}"' -f $profileDir),
        '--ignore-gpu-blocklist',
        ('--use-adapter-luid={0}' -f $adapter.Luid)
    )
    if ($Mode -eq 'Ringan') {
        $arguments += @('--window-size=868,574', '--window-position=10,8', '--force-device-scale-factor=1')
    }
    $arguments += @('--new-window', 'https://www.roblox.com/home')
    [pscustomobject]@{
        Mode = $Mode
        Executable = $chrome
        ProfileDirectory = $profileDir
        AdapterLuid = $adapter.Luid
        Arguments = $arguments
    }
}

function Test-WarpProfileRunning {
    param([string]$ProfileDirectory)
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $pattern = '(?:^|\s)--user-data-dir=' + [regex]::Escape($ProfileDirectory) + '\\?(?:\s|$)'
    $processes = Get-CimInstance -ClassName Win32_Process -Filter "Name='chrome.exe' AND SessionId=$session AND CommandLine LIKE '%Chrome-WARP%'" -ErrorAction Stop
    foreach ($p in $processes) {
        if ($p.CommandLine -and $p.CommandLine -notmatch '(?:^|\s)--type=' -and $p.CommandLine.Replace('"','') -match $pattern) {
            return $true
        }
    }
    return $false
}

function Start-ChromeWebPlay {
    param([ValidateSet('Normal','Ringan')][string]$Mode, [switch]$CheckOnly)
    if (-not [Environment]::Is64BitProcess -or [Diagnostics.Process]::GetCurrentProcess().SessionId -eq 0) {
        throw 'Buka shortcut Web Play dari sesi desktop pengguna dengan Windows PowerShell x64.'
    }
    $plan = Get-WebPlayPlan -Mode $Mode
    if ($CheckOnly) {
        # Keep all switches visible even in a narrow Windows PowerShell window.
        $plan.Arguments = $plan.Arguments -join ' '
        return $plan
    }
    if (Test-WarpProfileRunning -ProfileDirectory $plan.ProfileDirectory) {
        throw 'Simpan pekerjaan dan tutup jendela Chrome WARP agar opsi grafis berlaku. Profil Chrome lain boleh tetap terbuka.'
    }
    Start-Process -FilePath $plan.Executable -ArgumentList $plan.Arguments -WorkingDirectory (Split-Path -Parent $plan.Executable) -WindowStyle Normal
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
    # The web installer, CLI and download endpoint ship just this one PS1.
    # Its -WebPlay entry point runs as the signed-in user, without setup privileges.
    $webLauncher = Join-Path $InstallDirectory 'Launch-Roblox-WARP.ps1'
    if ([IO.Path]::GetFullPath($PSCommandPath) -ne [IO.Path]::GetFullPath($webLauncher)) {
        Copy-Item -LiteralPath $PSCommandPath -Destination $webLauncher -Force -ErrorAction Stop
    }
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

        foreach ($mode in @('Normal', 'Ringan')) {
            $name = if ($mode -eq 'Ringan') { 'Roblox Web Play (WARP Ringan)' } else { 'Roblox Web Play (WARP)' }
            $link = $shell.CreateShortcut((Join-Path $directory "$name.lnk"))
            $link.TargetPath = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
            $link.Arguments = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "{0}" -WebPlay {1}' -f $webLauncher, $mode
            $link.WorkingDirectory = $InstallDirectory
            $link.IconLocation = "$ChromePath,0"
            $link.WindowStyle = 7
            $link.Description = "WebGPU via CPU ($mode). Tutup Chrome WARP dahulu. Ketersediaan Web Play ditentukan Roblox."
            $link.Save()
        }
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
        Write-Host '[OK] Shortcut Roblox Web Play (WARP) dan (WARP Ringan) tersedia. Tutup semua jendela profil WARP sebelum berganti mode.'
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
        if ($WebPlay) {
            Start-ChromeWebPlay -Mode $WebPlay -CheckOnly:$CheckOnly
            return
        }
        Install-ChromeWarp
    } catch {
        if ($WebPlay -and -not $CheckOnly -and [Environment]::UserInteractive -and [Diagnostics.Process]::GetCurrentProcess().SessionId -ne 0) {
            Add-Type -AssemblyName System.Windows.Forms
            [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Roblox Web Play (WARP)')
        }
        Write-Error "Setup Chrome WARP gagal: $_" -ErrorAction Continue
        exit 1
    }
}
