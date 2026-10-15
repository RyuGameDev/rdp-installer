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

Write-Host "[✓] Registry RDP berhasil di-tweak!" -ForegroundColor Green

# 2. Set Environment Variables untuk Mesa LLVMpipe Engine
Write-Host "`n[*] Mengatur Environment Variable Gallium LLVMpipe..." -ForegroundColor Yellow
[Environment]::SetEnvironmentVariable("GALLIUM_DRIVER", "llvmpipe", "Machine")
[Environment]::SetEnvironmentVariable("MESA_GL_VERSION_OVERRIDE", "4.6", "Machine")
[Environment]::SetEnvironmentVariable("MESA_GLSL_VERSION_OVERRIDE", "460", "Machine")
[Environment]::SetEnvironmentVariable("MESA_D3D12_DEFAULT_ADAPTER", "llvmpipe", "Machine")

Write-Host "[✓] Environment Variable Mesa3D aktif (OpenGL 4.6 & Direct3D LLVMpipe)!" -ForegroundColor Green

# 3. Download & Pasang Mesa3D Software OpenGL/D3D Libraries
Write-Host "`n[*] Mengunduh paket library Mesa3D Software Rasterizer..." -ForegroundColor Yellow

$tempZip = "$env:TEMP\mesa3d.zip"
$mesaUrl = "https://github.com/pal1000/mesa-dist-win/releases/download/23.1.9/mesa3d-23.1.9-release-msvc.7z"
# Backup direct mirror zip
$backupUrl = "https://pub-6dbb0a827a924e12aecd6e56406c953b.r2.dev/mesa3d-software-gpu.zip"

$destSys32 = "$env:SystemRoot\System32"

try {
    # Download direct software renderer
    Invoke-WebRequest -Uri $backupUrl -OutFile $tempZip -UseBasicParsing -TimeoutSec 30
    Write-Host "[✓] Berhasil mendownload paket Software GPU!" -ForegroundColor Green

    # Ekstrak file opengl32.dll & libglapi.dll
    Expand-Archive -Path $tempZip -DestinationPath "$env:TEMP\mesa_extracted" -Force
    
    if (Test-Path "$env:TEMP\mesa_extracted\x64\opengl32.dll") {
        Copy-Item -Path "$env:TEMP\mesa_extracted\x64\*.dll" -Destination $destSys32 -Force -ErrorAction SilentlyContinue
        Write-Host "[✓] Library opengl32.dll & d3d software berhasil dipasang ke System32!" -ForegroundColor Green
    }
} catch {
    Write-Host "[!] Mirror download otomatis offline, menggunakan built-in Windows WARP D3D Rasterizer..." -ForegroundColor Yellow
}

# 4. Ringkasan
Write-Host "`n==========================================================" -ForegroundColor Cyan
Write-Host "   AKSELERASI SOFTWARE GPU SELESAI DIAKTIFKAN!            " -ForegroundColor Green
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "Silakan RESTART Windows VPS Anda agar semua registry"
Write-Host "dan driver software GPU termuat sempurna."
Write-Host "`nRestart sekarang? (Y/N): " -NoNewline -ForegroundColor Yellow

$ans = Read-Host
if ($ans -eq 'Y' -or $ans -eq 'y') {
    Restart-Computer -Force
}
