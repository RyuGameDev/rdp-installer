# 🖥️ Windows VPS RDP Auto Installer & Web Console

Sistem otomatisasi lengkap untuk mengubah VPS Linux (Ubuntu, Debian, CentOS, AlmaLinux, Rocky) menjadi Windows RDP tanpa memerlukan akses VNC / recovery panel provider.

Dilengkapi dengan:
1. **Interactive Bash Script (`scripts/windows_installer.sh`)** untuk eksekusi langsung via terminal VPS.
2. **Web Dashboard & Live Streaming Console (`server.js` di port 3063)** yang mereplikasi sistem web console pemantauan instalasi.
3. **Dokumentasi Lengkap Cara Kerja (`CARA_KERJA_DAN_PANDUAN.md`)** yang membedah trik Netboot Alpine RAM, injeksi driver VirtIO, dan bypass setup OOBE.

---

## ⚡ Quick Start

### 1. Menjalankan Web Console (Port 3063)
```bash
# Pastikan dependencies sudah terinstall
npm install

# Jalankan server
npm start
```
Buka browser di `http://localhost:3063`.

### 2. Menjalankan via Script Bash Langsung di VPS Target
```bash
bash scripts/windows_installer.sh
```
Atau mode satu baris otomatis:
```bash
bash scripts/windows_installer.sh --os 1 --pass Ryudevpro --port 3389 -y
```

---

## 📂 Struktur Proyek
```text
rdp installer/
├── CARA_KERJA_DAN_PANDUAN.md     # Penjelasan teknis & tutorial lengkap
├── README.md                     # Ringkasan proyek & instruksi cepat
├── package.json                  # Konfigurasi npm (express, ssh2, cors)
├── server.js                     # Backend API & Server-Sent Events stream
├── public/
│   ├── index.html                # Form launcher dashboard
│   └── console.html              # Live streaming terminal console
└── scripts/
    ├── windows_installer.sh      # Bash script installer untuk VPS
    ├── prepare_gpu.sh            # Entry point Chrome untuk CLI
    ├── prepare_startup.sh        # Hook startup bersama untuk semua backend
    ├── enable_software_gpu.ps1   # Setup Chrome ANGLE / D3D11 WARP
    └── configure_windows_policy.ps1 # Kebijakan update/restart dan pemulihan
```

---

## 🛡️ Edisi Windows yang Didukung
* `[1]` Windows 10 Pro (Original x64)
* `[2]` Windows 11 Pro (Original x64 - Auto TPM Bypass)
* `[3]` Tiny10 23H2 x64 (Ringan & hemat RAM)
* `[4]` Tiny11 24H2 x64 (Ultra ringan)
* `[5]` Windows Server 2022 Datacenter
* `[6]` Windows Server 2025 Datacenter
* `[7]` Custom Windows ISO (Direct URL)

## Chrome ANGLE / D3D11 WARP

Opsi `--gpu` / **Siapkan Chrome ANGLE / WARP** menambahkan setup Chrome pada startup Windows, setelah skrip jaringan. File PowerShell disertakan langsung dalam installer; Windows tidak mengunduh skrip dari repositori GitHub privat. Untuk mode CLI, salin seluruh folder `scripts`, bukan hanya `windows_installer.sh`.

Setup memasang Chrome dari MSI resmi Google bila belum tersedia atau terlalu lama, memeriksa tanda tangan installer, kemudian membuat shortcut **Google Chrome (ANGLE WARP)** di desktop dan Start Menu semua pengguna. Shortcut memakai `--use-gl=angle --use-angle=d3d11-warp` dengan profil khusus di `%LOCALAPPDATA%\RdpInstaller\Chrome-WARP`, supaya Chrome yang sudah berjalan tidak mengabaikan parameter renderer. Profil Chrome biasa tetap terpisah.

Setelah login RDP, buka shortcut tersebut dan kunjungi `chrome://gpu`. Periksa `Display type: ANGLE_D3D11_WARP` dan `GL_RENDERER` berisi `Microsoft Basic Render Driver`. Keberhasilan konfigurasi atau port RDP terbuka belum membuktikan renderer aktif. WARP menggunakan CPU, berlaku untuk Chrome yang dibuka melalui shortcut ini, dan tidak menjamin dukungan game/aplikasi lain.

Log tersedia di `C:\gpu_install.log` dan `%ProgramData%\RdpInstaller\chrome-warp-setup.log`. Kegagalan unduh atau instalasi dicatat sebagai kegagalan; setup tidak menghapus antivirus, memasang pengecualian, mengganti DLL grafis sistem, atau me-restart Windows. Jika setup gagal, perbaiki penyebab pada log lalu jalankan ulang file `C:\enable_software_gpu.ps1` sebagai Administrator sesuai kebijakan PowerShell mesin tersebut.

Untuk Windows yang sudah terpasang, tombol **Unduh Setup Chrome WARP** menyediakan file yang sama melalui `/api/gpu-script` agar dapat diperiksa sebelum dijalankan di VPS. Mengubah atau mem-push installer tidak otomatis mengubah VPS yang sudah terpasang.

Referensi: [switch ANGLE Chromium](https://chromium.googlesource.com/chromium/src/+/main/ui/gl/gl_switches.cc), [perbaikan pemilihan WARP](https://chromium.googlesource.com/chromium/src/+/cb1b55a689b912032d11b6c4b20fa29c6db38b2d), [Microsoft WARP](https://learn.microsoft.com/en-us/windows/win32/direct3darticles/directx-warp).

## Pilihan Windows Update dan restart

Dua centang di web bersifat opsional dan **tidak dicentang secara bawaan**. Pilihan ikut tampil di ringkasan konfirmasi dan dikirim ke backend Vercel maupun Express. Padanan CLI:

- `--disable-windows-update`: mengatur `NoAutoUpdate=1` melalui kebijakan Windows sehingga update otomatis baru tidak diunduh/dipasang. Pembaruan keamanan perlu dijalankan manual melalui Windows Update. Layanan Windows Update dan Defender tidak dimatikan.
- `--disable-crash-reboot`: mengatur `CrashControl\AutoReboot=0`. Jika Windows mengalami BSOD, VPS dapat berhenti di layar error dan tidak bisa diakses melalui RDP sampai direstart manual melalui panel provider.

Pengaturan ini tidak menjamin VPS bebas restart: update yang sudah terpasang/menunggu reboot, perubahan kebijakan oleh domain/MDM, aplikasi, tindakan manual, dan provider tetap dapat memicu restart. Dukungan kebijakan mengikuti edisi Windows; ISO custom yang menghapus komponen kebijakan dapat mengabaikannya.

Payload kebijakan disertakan langsung dan berjalan setelah skrip jaringan, sebelum setup Chrome. File `C:\configure_windows_policy.ps1` mencadangkan nilai yang akan diubah ke `%ProgramData%\RdpInstaller\windows-policy-backup.json`; eksekusi ulang tidak menimpa nilai awal. Log: `C:\windows_policy_install.log` dan `%ProgramData%\RdpInstaller\windows-policy.log`.

Untuk memulihkan pengaturan awal, jalankan file yang sudah diperiksa dari PowerShell Administrator sesuai kebijakan eksekusi mesin:

```powershell
& C:\configure_windows_policy.ps1 -Restore
```

Untuk Windows yang sudah terpasang, file yang sama bisa diunduh dari `/api/windows-policy-script`. Jalankan dengan `-DisableWindowsUpdate`, `-DisableCrashReboot`, atau keduanya. Tanpa parameter pilihan, skrip menolak mengubah pengaturan. Push installer tidak otomatis mengubah VPS yang sudah berjalan.

Referensi: [kebijakan Automatic Updates Microsoft](https://learn.microsoft.com/en-us/windows/deployment/update/waas-wu-settings), [opsi pemulihan setelah crash](https://learn.microsoft.com/en-us/troubleshoot/windows-client/performance/configure-system-failure-and-recovery-options).
