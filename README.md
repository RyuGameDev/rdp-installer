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
bash scripts/windows_installer.sh --os 1 --pass ryudev --port 3389 -y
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

Di web, **Matikan Windows Update otomatis dicentang secara bawaan**, sedangkan opsi restart setelah crash tetap tidak dicentang. Keduanya dapat diubah sebelum deploy. Pilihan ikut tampil di ringkasan konfirmasi dan dikirim ke backend Vercel maupun Express. CLI tetap memakai pilihan eksplisit:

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

## Progres dan kredensial

Log publik hanya berisi pesan progres yang dipilih server. Output upstream, URL ISO/mirror, perintah, username, dan password tidak diteruskan ke log polling, SSE, API job, atau tombol salin log. API job baru menyertakan field kredensial ketika pemeriksaan RDP berhasil. Log lengkap untuk diagnosis tetap berada di VPS.

Kartu kredensial di console diisi dan ditampilkan setelah server menerima respons negosiasi RDP dan berhasil membuat koneksi TLS. Port TCP terbuka atau waktu tunggu habis tidak menandakan selesai. Pemeriksaan ini membuktikan layanan RDP dapat dihubungi, bukan login desktop interaktif. Ketika SSH Linux terputus, tahap instalasi masih merupakan perkiraan. Stepper bergeser ke tahap aktif tanpa menggulir seluruh halaman; banner tips telah dihapus.

## SSH Windows

Centang **Konfigurasi SSH otomatis** aktif secara bawaan di web. `enableSsh: false` mematikannya; `windowsSshPort` menentukan port Windows (bawaan 22), terpisah dari port SSH Linux awal. SSH memakai akun dan password Windows/RDP yang sama. Tidak dibuat akun tambahan.

Payload `configure_windows_access.ps1` dijalankan setelah konfigurasi jaringan, kebijakan, dan Chrome. Tugas SYSTEM `RdpInstaller-ConfigureAccess` menunggu setup Windows selesai, lalu mencoba pemasangan OpenSSH. Tugas berjalan kembali saat boot dan setiap dua menit selama tujuh hari; setelah pekerjaan berhasil, tugas dihapus. `sshd` tetap berjalan otomatis saat boot, dengan pemulihan service setelah kegagalan. Aturan Windows Firewall persisten memakai port pilihan; firewall provider harus mengizinkan port yang sama.

Installer mencoba komponen OpenSSH bawaan Windows terlebih dahulu. ISO yang menghapus Features on Demand memakai fallback MSI resmi Microsoft `10.0.0.0p2-Preview`, dengan verifikasi Authenticode Microsoft sebelum eksekusi. Kegagalan tidak ditandai sukses dan tidak memicu restart paksa. Konfigurasi lama dicadangkan sebagai `%ProgramData%\ssh\sshd_config.rdp-backup`; host key yang ada dipertahankan. Koneksi dibatasi ke nama akun RDP.

Log/konfigurasi tugas berada di `%ProgramData%\RdpInstaller\Access`, dengan ACL SYSTEM dan Administrators. Console menampilkan perintah SSH hanya setelah koneksi SSH dengan akun RDP dan eksekusi perintah Windows berhasil. Bila SSH masih gagal, kredensial RDP yang sudah siap tetap dapat digunakan untuk diagnosis.

## Notifikasi admin Telegram

Notifikasi status instalasi memakai satu bot dan chat admin di environment backend. Salin `.env.example` menjadi `.env` untuk server lokal (Node 20.12+), lalu isi:

```dotenv
TELEGRAM_BOT_TOKEN=
TELEGRAM_CHAT_ID=
PUBLIC_BASE_URL=https://rdp-installer.vercel.app
```

`TELEGRAM_CHAT_ID` berupa ID numerik chat pribadi/grup. Admin perlu membuka percakapan dengan bot terlebih dahulu, atau menambahkan bot ke grup tujuan. Jangan memasukkan token ke Git; `.env` sudah diabaikan. Pada Vercel, isi variabel yang sama di **Project Settings → Environment Variables → Production**, kemudian redeploy. File `.env` lokal tidak ikut dipush. `PUBLIC_BASE_URL` harus menunjuk origin HTTPS publik backend itu sendiri; Vercel juga dapat memakai domain production yang disediakannya.

Jika kedua variabel kosong, notifikasi admin nonaktif. Jika hanya salah satu diisi atau formatnya salah, peluncuran ditolak sebelum VPS diubah. Token bot pribadi Hermes di form hanya digunakan oleh gateway pada VPS pilihan pengguna.

Windows menerima tiket status terenkripsi yang berlaku tujuh hari. Setelah setup, tugas melaporkan status service SSH lokal dan backend memeriksa koneksi RDP dari luar VPS. Pesan admin memuat alamat, port, OS, spesifikasi dan ID instalasi. Kredensial login tetap tersedia di console pengguna setelah RDP siap. Form web membuat password awal acak yang bisa diganti sebelum deploy.

Tanda terima tersimpan di VPS agar kiriman yang sudah dikonfirmasi tidak diulang pada boot berikutnya. Jika respons jaringan hilang sesudah Telegram menerima pesan, pesan duplikat mungkin muncul dengan ID instalasi yang sama. Rotasi token bot membatalkan tiket lama.

## Hermes Agent, 9router dan bot Telegram

Di form web, centang **Pasang Hermes Agent dan 9router** untuk instalasi Windows baru. Pilih salah satu backup, keduanya, atau biarkan kosong. Masing-masing upload maksimal **1 MiB**. Di situs produksi, file dikirim melalui HTTPS ke backend dan diteruskan melalui SSH ke VPS yang dipilih. Gunakan backup milik sendiri karena file dapat memuat token dan akses provider.

- **Hermes** menerima ZIP dari `hermes backup` atau ZIP konfigurasi kecil. File `config.yaml`, `.env`, dan `auth.json` harus berada di root atau satu folder di dalam ZIP. Total ketiganya setelah diekstrak maksimal 1 MiB. Riwayat, skill, dan database sesi berada di luar cakupan pemulihan ini.
- **9router** menerima JSON dari **Export Database**. Provider, alias model, combo, dan API key beserta aturan aksesnya dipulihkan lewat API impor resmi. Dashboard memakai password awal RDP dan mendengarkan pada `127.0.0.1:20128`. Setelah migrasi, cloud sync dan tunnel bisa diaktifkan kembali sendiri melalui dashboard.
- **Bot pribadi Hermes** diaktifkan dengan centang **Hubungkan Hermes ke bot Telegram saya**. Masukkan token dari @BotFather dan ID numerik pengguna yang boleh mengaksesnya. Kolom yang kosong memakai `TELEGRAM_BOT_TOKEN` atau `TELEGRAM_ALLOWED_USERS` dari `.env` backup. Pilihan bot mengganti aturan akses Telegram lama dengan daftar ID tersebut. Hentikan gateway lama jika memindahkan token yang sama, lalu kirim `/start` dari akun yang diizinkan. [Panduan Telegram Hermes](https://hermes-agent.nousresearch.com/docs/user-guide/messaging/telegram).
- **Model** bisa berasal dari konfigurasi Hermes lama. Untuk memakai 9router pada VPS baru, isi ID model dan API key 9router yang sudah valid. Untuk instalasi kosong, buka dashboard 9router dari desktop RDP, hubungkan provider dan buat API key. Kemudian jalankan `hermes model` di PowerShell baru, pilih endpoint kustom `http://127.0.0.1:20128/v1`, lalu isi key dan model tersebut. Bot memerlukan provider aktif untuk membalas.

Setup berjalan setelah Windows membuat akun RDP. Node 22.23.5, 9router 0.5.119 dan installer Hermes v0.23.2 menggunakan unduhan yang diperiksa checksumnya. Installer Hermes memasang CLI dan gateway tanpa driver browser dan computer use yang opsional. 9router dan gateway yang dipilih berjalan di bawah akun RDP saat boot. Jika password Windows kemudian berubah, perbarui kredensial tugas `RdpInstaller-9router` dan, bila ada, `RdpInstaller-Hermes` di Task Scheduler.

Lihat `%LOCALAPPDATA%\RdpInstaller\AgentStack\status.json` dan log pada folder yang sama untuk mengecek setup dari RDP. Desktop mendapat shortcut **9router** dan panduan **Hermes-9router-README.txt**. Status RDP dan status setup aplikasi diperiksa secara terpisah. [Hermes untuk Windows](https://hermes-agent.nousresearch.com/docs/user-guide/windows-native) · [9router](https://github.com/decolua/9router).

## Validasi lokal

`npm test` menjalankan tes hook shell, opsi backend, log publik, tiket notifikasi, socket RDP/TLS tiruan, dan perilaku console. Jalankan `tests/windows-access.test.ps1` dengan Windows PowerShell 5.1 untuk menguji konfigurasi SSH, penolakan MSI unsigned, retry, dan tanda terima memakai service/network mock. Tes tidak memasang OpenSSH, mengubah service laptop, atau menginstal ulang VPS.

Tes Node juga memeriksa backup, pengaturan Telegram, dan pemisahan data sesi browser. Jalankan `tests/agent-stack-windows.test.ps1` untuk memeriksa tugas startup serta pemulihan profil. Tes integrasi opsional `tests/agent-router-smoke.ps1 -RuntimeDirectory <folder-staging>` memakai Node di `node-v22.23.5-win-x64` dan paket terpasang di `router/node_modules/9router`. Tes membuka instance loopback sementara, mengimpor data dummy, me-restart proses, lalu memeriksa aturan API key hasil ekspor.

Referensi: [OpenSSH Microsoft](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_install_firstuse), [konfigurasi server SSH](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh-server-configuration), [Telegram Bot API](https://core.telegram.org/bots/api#sendmessage).
