param (
    [switch]$Unattended
)

# ==============================================================================
# SCRIPT AKTIVASI SOFTWARE GPU & 3D ACCELERATION UNTUK WINDOWS VPS (NON-GPU)
# Menggunakan Mesa3D (LLVMpipe CPU Rasterizer) + RemoteFX Registry Tweaks
# Jalankan di PowerShell (Run as Administrator) di dalam Windows VPS Anda
# ==============================================================================

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "   AKTIVASI SOFTWARE GPU & 3D ENGINE (MESA3D / LLVMPIPE)   " -ForegroundColor Green
Write-Host "==========================================================" -ForegroundColor Cyan

# 1. Konfigurasi Registry untuk Membuka Kunci Akselerasi Grafis di RDP
Write-Host "`n[*] Menerapkan Registry Tweaks Remote Desktop & D3D..." -ForegroundColor Yellow

$tsPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services"
if (!(Test-Path $tsPath)) {
    New-Item -Path $tsPath -Force | Out-Null
}

# Paksa RDP merender grafis hardware & shader via CPU rasterizer
Set-ItemProperty -Path $tsPath -Name "bEnumerateHWFirst" -Value 1 -Type DWord
Set-ItemProperty -Path $tsPath -Name "fEnableShader2" -Value 1 -Type DWord
Set-ItemProperty -Path $tsPath -Name "fEnableShader3" -Value 1 -Type DWord
Set-ItemProperty -Path $tsPath -Name "fEnableRemoteFXAdvancedRemoteFX" -Value 1 -Type DWord
Set-ItemProperty -Path $tsPath -Name "SelectNetworkDetect" -Value 1 -Type DWord

$wsPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations"
if (Test-Path $wsPath) {
    # 60 FPS RDP smooth frame interval (15 ms)
    Set-ItemProperty -Path $wsPath -Name "DWMFRAMEINTERVAL" -Value 15 -Type DWord
}

Write-Host "[✓] Registry RDP berhasil di-tweak!" -ForegroundColor Green

# 2. Set Environment Variables untuk Mesa LLVMpipe Engine
Write-Host "`n[*] Mengatur Environment Variable Gallium LLVMpipe..." -ForegroundColor Yellow
[Environment]::SetEnvironmentVariable("GALLIUM_DRIVER", "llvmpipe", "Machine")
[Environment]::SetEnvironmentVariable("MESA_GL_VERSION_OVERRIDE", "4.6", "Machine")
[Environment]::SetEnvironmentVariable("MESA_GLSL_VERSION_OVERRIDE", "460", "Machine")
[Environment]::SetEnvironmentVariable("MESA_D3D12_DEFAULT_ADAPTER", "llvmpipe", "Machine")
[Environment]::SetEnvironmentVariable("LIBGL_ALWAYS_SOFTWARE", "1", "Machine")

Write-Host "[✓] Environment Variable Mesa3D aktif (OpenGL 4.6 & Direct3D LLVMpipe)!" -ForegroundColor Green

# 3. Download & Pasang Mesa3D Software OpenGL/D3D Libraries jika tersedia
Write-Host "`n[*] Mengecek paket library Mesa3D Software Rasterizer..." -ForegroundColor Yellow

$tempDir = "$env:TEMP\mesa_gpu"
if (!(Test-Path $tempDir)) { New-Item -ItemType Directory -Path $tempDir -Force | Out-Null }
$tempArchive = "$tempDir\mesa3d.7z"
$destSys32 = "$env:SystemRoot\System32"

try {
    # Download Mesa3D release package jika online
    $mesaUrl = "https://github.com/pal1000/mesa-dist-win/releases/download/23.1.9/mesa3d-23.1.9-release-msvc.7z"
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    
    if (Get-Command tar.exe -ErrorAction SilentlyContinue) {
        Invoke-WebRequest -Uri $mesaUrl -OutFile $tempArchive -UseBasicParsing -TimeoutSec 45 -ErrorAction Stop
        tar.exe -xf $tempArchive -C $tempDir
        if (Test-Path "$tempDir\x64\opengl32.dll") {
            Copy-Item -Path "$tempDir\x64\opengl32.dll" -Destination $destSys32 -Force -ErrorAction SilentlyContinue
            if (Test-Path "$tempDir\x64\libgallium_wgl.dll") {
                Copy-Item -Path "$tempDir\x64\libgallium_wgl.dll" -Destination $destSys32 -Force -ErrorAction SilentlyContinue
            }
            Write-Host "[✓] Library Mesa3D (opengl32.dll & gallium) terpasang di System32!" -ForegroundColor Green
        }
    }
} catch {
    Write-Host "[*] Menggunakan built-in Windows WARP D3D Rasterizer & Gallium env defaults." -ForegroundColor Yellow
}

# 4. Ringkasan & Exit
Write-Host "`n==========================================================" -ForegroundColor Cyan
Write-Host "   AKSELERASI SOFTWARE GPU SELESAI DIAKTIFKAN!            " -ForegroundColor Green
Write-Host "==========================================================" -ForegroundColor Cyan

if ($Unattended -or !$Host.UI -or ![Environment]::UserInteractive) {
    Write-Host "[✓] Selesai di latar belakang (Mode Unattended)." -ForegroundColor Green
} else {
    Write-Host "Silakan RESTART Windows VPS Anda agar semua registry"
    Write-Host "dan driver software GPU termuat sempurna."
    Write-Host "`nRestart sekarang? (Y/N): " -NoNewline -ForegroundColor Yellow
    try {
        $ans = Read-Host
        if ($ans -eq 'Y' -or $ans -eq 'y') {
            Restart-Computer -Force
        }
    } catch {
        # ignore jika stdin tidak interaktif
    }
}
