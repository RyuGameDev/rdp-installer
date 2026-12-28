# 🖥️ Windows VPS RDP Auto Installer & Web Console

Sistem otomatisasi untuk mengubah VPS Linux (Ubuntu, Debian, CentOS, AlmaLinux, Rocky) menjadi Windows RDP.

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
* `[1]` Windows 10 Pro (x64)
* `[2]` Windows 11 Pro (Original x64 - Auto TPM Bypass)
* `[3]` Tiny10 23H2 x64 (Ringan & hemat RAM)
* `[4]` Tiny11 24H2 x64 (Ultra ringan)
* `[5]` Windows Server 2022 Datacenter
* `[6]` Windows Server 2025 Datacenter
* `[7]` Custom Windows ISO (Direct URL)

## Sumber ISO Windows Pro

Web dan CLI memakai pengaturan yang sama di `scripts/windows_iso.sh`. Keduanya memeriksa respons HTTP dan jenis berkas sebelum reboot, lalu memeriksa ukuran unduhan di Alpine. Link unduhan langsung MediaFire bisa berhenti berfungsi.

* Windows 10 hanya memakai file MediaFire yang dipilih. Installer berhenti jika unduhan gagal atau ukurannya berbeda. Installer tidak memeriksa SHA-256 Windows 10.
* Windows 11 mencoba MediaFire 26H2 (26300.9457). Jika link, unduhan, atau SHA-256 gagal, installer mencoba ISO Microsoft 25H2 (26200.6584). Jika cadangan juga gagal, installer berhenti.

Konsol VPS mencatat peringatan dan kegagalan ISO. Untuk meneruskan peristiwa ke web saat SSH terputus, installer memakai `PUBLIC_BASE_URL` HTTPS atau alamat deployment Vercel. VPS hanya mengirim kode peristiwa dan kunci acak per instalasi. Web menyimpan peristiwa di memori proses hingga enam jam dan browser menyimpan log yang sudah diterima. Jika proses web berganti atau panggilan HTTPS gagal, periksa konsol VPS. Setelah reboot, partisi bisa sudah berubah meski unduhan ISO belum selesai.

## Deteksi disk Linode

Web dan CLI mendeteksi provider dan layout disk di VPS. Pada Linode x86_64 BIOS dengan GRUB 2 dan root ext4 langsung di disk, installer mencocokkan UUID dan ukuran disk sekali lagi setelah masuk Alpine. Jika ada disk duplikat atau identitasnya berubah, pemasangan berhenti sebelum partisi dibuat. UpCloud dan VPS dengan root pada partisi mengikuti alur instalasi standar.

Untuk layout Linode ini, biarkan profil **GRUB 2** bawaan tetap aktif. ROM provider membaca menu pada disk utuh. Alpine menyiapkan filesystem boot ext2 sebesar 512 KiB di ruang sebelum partisi pertama, lalu menempatkan menu Windows di partisi NTFS. Menu pada disk utuh tetap tersedia saat Windows Setup memformat ulang partisi NTFS. Installer memeriksa batas partisi serta membaca kembali kedua menu dengan GRUB sebelum reboot. [Dokumentasi boot Linode](https://www.akamai.com/cloud/guides/install-a-custom-distribution/)

Form web cukup diisi dengan IP, port, dan autentikasi SSH. Edisi Windows, akun RDP, dan fitur tambahan berada di **Pengaturan Windows (opsional)**. Saat log instalasi tidak dapat dibaca, web menampilkan **Menunggu respons RDP** sampai layanan bisa diverifikasi.

## Developer tools dan riwayat instalasi

Pengaturan Windows langsung terlihat di form. Buka **Developer tools** untuk memilih Hermes, aplikasi, dan bahasa secara terpisah, satu pilihan per baris. Pilihan awal kosong. Mencentang Hermes menampilkan pengaturan Dashboard, WebUI, akses jaringan, dan pemulihan backup.

Saat startup, Windows memasang devtools yang dipilih untuk semua akun, termasuk akun baru. Perintah CLI tersedia lewat PATH sistem. Git, VS Code, Go, dan PHP diproses lebih awal. Rust dan MSVC mendapat giliran terakhir. Jika ada kegagalan, Windows mencoba lagi hingga tiga kali dengan jeda satu menit. Login berikutnya juga melanjutkan paket yang masih tertunda.

RDP bisa dipakai sambil menunggu unduhan. Buka **Status developer tools** di desktop untuk melihat hasil tiap paket. Log tersimpan di `%ProgramData%\RdpInstaller\DeveloperTools\setup.log`. Jika sesi yang sudah terbuka belum membaca PATH baru, keluar dari akun Windows lalu masuk kembali.

Node.js LTS dan npm memakai nvm-windows, CPython 3.13 memakai uv, sedangkan Rust stable dan Cargo menyertakan MSVC Build Tools dan Windows SDK. Mengganti versi sistem memerlukan hak administrator. Program Hermes dan Antigravity CLI tersedia bersama saat Hermes dipilih. Konfigurasi, backup, riwayat, dan login Hermes tetap di profil pemilik.

ChatGPT Desktop memakai [paket resmi OpenAI untuk semua pengguna](https://learn.chatgpt.com/docs/enterprise/windows-deployment) dengan ID Store `9PLM9XGG6VKS` dan nama paket `OpenAI.Codex`. Windows mendaftarkannya saat pengguna masuk. Pengguna yang sudah masuk bisa menjalankan `chatgpt` setelah PATH diperbarui. Aplikasi ini memerlukan Windows 10 build 19041 atau lebih baru pada edisi desktop dengan dukungan MSIX. Setiap pengguna masuk ke akun ChatGPT sendiri.

Browser menyimpan pilihan form dan riwayat delapan instalasi terbaru. Setelah Chrome ditutup, buka lagi halaman awal atau `/console` dari alamat web dan profil browser yang sama. Konsol langsung menampilkan log instalasi terakhir yang kamu buka, lengkap dengan waktunya, lalu memeriksa status RDP lagi. Panah kembali membuka form untuk memulai instalasi baru atau memilih instalasi lain dari riwayat. Riwayat lokal menyimpan ringkasan aktivitas. Untuk mengambil log SSH Linux yang baru setelah sesi tab berakhir, gunakan **Baca kembali log SSH**. Waktu selesai mengikuti saat web pertama kali mendeteksi RDP.

## Chrome ANGLE / D3D11 WARP

Opsi `--gpu` / **Siapkan Chrome ANGLE / WARP** menambahkan setup Chrome pada startup Windows, setelah skrip jaringan. File PowerShell disertakan langsung dalam installer; Windows tidak mengunduh skrip dari repositori GitHub privat. Untuk mode CLI, salin seluruh folder `scripts`, bukan hanya `windows_installer.sh`.

Setup memasang Chrome dari MSI resmi Google bila belum tersedia atau terlalu lama, memeriksa tanda tangan installer, kemudian membuat shortcut **Google Chrome (ANGLE WARP)** di desktop dan Start Menu semua pengguna. Shortcut memakai `--use-gl=angle --use-angle=d3d11-warp` dengan profil khusus di `%LOCALAPPDATA%\RdpInstaller\Chrome-WARP`, supaya Chrome yang sudah berjalan tidak mengabaikan parameter renderer. Profil Chrome biasa tetap terpisah.

Setelah login RDP, buka shortcut tersebut dan kunjungi `chrome://gpu`. Periksa `Display type: ANGLE_D3D11_WARP` dan `GL_RENDERER` berisi `Microsoft Basic Render Driver`. Keberhasilan konfigurasi atau port RDP terbuka belum membuktikan renderer aktif. WARP menggunakan CPU, berlaku untuk Chrome yang dibuka melalui shortcut ini, dan tidak menjamin dukungan game/aplikasi lain.

### Roblox Web Play lewat WARP

Opsi `--gpu` juga membuat dua shortcut di desktop dan Start Menu. **Roblox Web Play (WARP)** membuka beranda Roblox. **Roblox Web Play (WARP Ringan)** meminta jendela 868 × 574 dan skala Chrome 100% untuk mengurangi jumlah piksel. Biarkan jendelanya kecil jika CPU kewalahan. Keduanya tetap memakai CPU dan tidak memerlukan Python atau ekstensi.

1. Simpan pekerjaan dan tutup semua jendela profil WARP sebelum membuka shortcut Roblox. Chrome biasa boleh tetap berjalan.
2. Login ke Roblox jika diperlukan. Ketiga shortcut memakai `%LOCALAPPDATA%\RdpInstaller\Chrome-WARP` milik pengguna Windows yang sedang login. VPS baru atau instalasi ulang Windows biasanya memerlukan login baru. Setup tidak menyalin sesi, menghapus data situs, atau mengubah skor benchmark.
3. Buka halaman game, tunggu pemeriksaan perangkat, lalu muat ulang halaman sekali jika tombol masih menawarkan unduhan. Saat Web Play tersedia, tombol Play membuka tab `play.roblox.com`. [Roblox menentukan ketersediaan Web Play](https://en.help.roblox.com/hc/en-us/articles/56268653893524-Play-Roblox-in-Your-Web-Browser-Web-Play-Beta) berdasarkan akun, browser, perangkat dan game.

[Web Play memakai WebGPU](https://devforum.roblox.com/t/sharper-web-play-rendering-with-webgpu/4996719). Saat shortcut dibuka, launcher mencari kandidat Microsoft Basic Render Driver lewat DXGI dalam sesi RDP aktif. Launcher memilih LUID saat itu dengan `--use-adapter-luid` dan mengabaikan daftar blokir GPU Chrome lewat `--ignore-gpu-blocklist` hanya untuk sesi WARP tersebut. Driver yang diblokir dapat bermasalah. Gunakan Chrome biasa untuk penelusuran umum. Jika tidak ada kandidat, launcher menampilkan pesan dan shortcut WebGL lama tetap tersedia.

Untuk memeriksa pilihan adaptor dan argumen tanpa membuka Chrome, jalankan perintah berikut dari PowerShell x64 pada sesi desktop pengguna sesuai kebijakan mesin.

```powershell
& "$env:ProgramData\RdpInstaller\Launch-Roblox-WARP.ps1" -WebPlay Normal -CheckOnly
```

### Log dan pembaruan Chrome WARP

Log tersedia di `C:\gpu_install.log` dan `%ProgramData%\RdpInstaller\chrome-warp-setup.log`. Kegagalan unduh atau instalasi dicatat sebagai kegagalan; setup tidak menghapus antivirus, memasang pengecualian, mengganti DLL grafis sistem, atau me-restart Windows. Jika setup gagal, perbaiki penyebab pada log lalu jalankan ulang file `C:\enable_software_gpu.ps1` sebagai Administrator sesuai kebijakan PowerShell mesin tersebut.

Untuk Windows yang sudah terpasang, tombol **Unduh Setup Chrome WARP** menyediakan file yang sama melalui `/api/gpu-script` agar dapat diperiksa sebelum dijalankan di VPS. Mengubah atau mem-push installer tidak otomatis mengubah VPS yang sudah terpasang.

Referensi: [switch ANGLE Chromium](https://chromium.googlesource.com/chromium/src/+/main/ui/gl/gl_switches.cc), [perbaikan pemilihan WARP](https://chromium.googlesource.com/chromium/src/+/cb1b55a689b912032d11b6c4b20fa29c6db38b2d), [Microsoft WARP](https://learn.microsoft.com/en-us/windows/win32/direct3darticles/directx-warp).

## Penguncian akun lokal

Di **Kredensial RDP Baru**, opsi **Matikan penguncian akun setelah gagal login** kosong secara bawaan. Pilihan ini hanya berlaku untuk instalasi tersebut. Mengganti IP tujuan atau membuka kembali form akan mengosongkan centang.

Jika dicentang, installer mencadangkan ambang awal lalu mengatur [ambang penguncian Windows](https://learn.microsoft.com/en-us/windows/security/threat-protection/security-policy-settings/account-lockout-threshold) ke nol untuk semua akun lokal di VPS. Percobaan login gagal berulang tidak lagi mengunci akun. Gunakan password acak yang unik dan batasi akses RDP serta SSH ke IP tepercaya atau VPN. Skrip pemulihan di bawah mengembalikan ambang awal beserta kebijakan lain yang dicadangkan.

## Persetujuan admin Windows (UAC)

Di **Kredensial RDP Baru**, **Setujui otomatis permintaan admin (UAC)** tidak dicentang secara bawaan. Pilihan ini tidak disimpan di browser dan dikosongkan saat IP atau port SSH tujuan berubah. Periksa ringkasan sebelum melanjutkan.

Jika dipilih, installer mencadangkan pengaturan awal lalu menerapkan kebijakan [Elevate without prompting](https://learn.microsoft.com/en-us/windows/security/application-security/application-control/user-account-control/settings-and-configuration) pada VPS tujuan. Efeknya tetap berlaku setelah restart. **Semua aplikasi yang meminta peningkatan hak dari akun administrator, termasuk aplikasi berbahaya, bisa mendapatkannya tanpa konfirmasi.** Gunakan hanya pada VPS yang aksesnya dikendalikan ketat.

Pilihan ini hanya mengubah persetujuan UAC untuk administrator. Aplikasi biasa tetap perlu meminta peningkatan hak. [Sandbox Windows Codex](https://developers.openai.com/codex/windows/) dan [persetujuan tindakan Codex](https://learn.chatgpt.com/docs/sandboxing/auto-review) tetap berlaku. Kebijakan organisasi dapat membatasi efek pengaturan lokal.

Untuk mengembalikan hanya pengaturan UAC dari cadangan installer, jalankan di PowerShell Administrator pada VPS tujuan.

```powershell
& C:\configure_windows_policy.ps1 -RestoreAdminPrompts
```

Jika persetujuan otomatis sudah aktif sebelum instalasi, pemulihan mempertahankan pengaturan saat ini. Opsi `-Restore` di bawah memulihkan seluruh kebijakan yang dicadangkan.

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

Setelah jaringan dan kebijakan Windows siap, `configure_windows_access.ps1` mendaftarkan tugas akses sebelum unduhan Chrome. Tugas SYSTEM `RdpInstaller-ConfigureAccess` mencoba memasang OpenSSH setelah setup Windows selesai. Tugas dijalankan saat didaftarkan, saat boot, saat login, dan setiap menit selama tujuh hari hingga berhasil. Setelah berhasil, tugas dihapus. Windows menjalankan `sshd` otomatis saat boot dan memulihkannya setelah kegagalan. Windows Firewall mengizinkan port pilihan. Firewall provider juga perlu mengizinkan port tersebut.

Installer mencoba komponen OpenSSH bawaan Windows terlebih dahulu. ISO yang menghapus Features on Demand memakai fallback MSI resmi Microsoft `10.0.0.0p2-Preview`, dengan verifikasi Authenticode Microsoft sebelum eksekusi. Kegagalan tidak ditandai sukses dan tidak memicu restart paksa. Konfigurasi lama dicadangkan sebagai `%ProgramData%\ssh\sshd_config.rdp-backup`; host key yang ada dipertahankan. Koneksi dibatasi ke nama akun RDP.

Log/konfigurasi tugas berada di `%ProgramData%\RdpInstaller\Access`, dengan ACL SYSTEM dan Administrators. Console menampilkan perintah SSH hanya setelah koneksi SSH dengan akun RDP dan eksekusi perintah Windows berhasil. Bila SSH masih gagal, kredensial RDP yang sudah siap tetap dapat digunakan untuk diagnosis.

## Notifikasi admin Telegram

Tugas Windows `RdpInstaller-NotifyReady` langsung memeriksa kesiapan RDP saat didaftarkan, terpisah dari pemasangan OpenSSH dan aplikasi. Selama setup, tugas mengecek kesiapan lokal setiap lima detik dalam satu putaran. Setelah akun Windows dan layanan RDP siap, backend memverifikasi negosiasi RDP dan TLS dari luar VPS lalu mengirim pesan **RDP siap**. Proses ini tetap berjalan saat browser ditutup.

Jika pengiriman gagal, tugas mencoba hingga tiga kali per putaran dan aktif kembali setiap menit, saat boot, atau saat login. Setelah backend mengonfirmasi pengiriman, Windows menyimpan `ready-reported.flag` lalu menghapus tugas. Log ada di `%ProgramData%\RdpInstaller\Access\notification.log`.

Notifikasi status instalasi memakai satu bot dan chat admin di environment backend. Salin `.env.example` menjadi `.env` untuk server lokal (Node 20.12+), lalu isi:

```dotenv
TELEGRAM_BOT_TOKEN=
TELEGRAM_CHAT_ID=
PUBLIC_BASE_URL=https://rdp-installer.vercel.app
```

`TELEGRAM_CHAT_ID` berupa ID numerik chat pribadi/grup. Admin perlu membuka percakapan dengan bot terlebih dahulu, atau menambahkan bot ke grup tujuan. Jangan memasukkan token ke Git; `.env` sudah diabaikan. Pada Vercel, isi variabel yang sama di **Project Settings → Environment Variables → Production**, kemudian redeploy. File `.env` lokal tidak ikut dipush. `PUBLIC_BASE_URL` harus menunjuk origin HTTPS publik backend itu sendiri; Vercel juga dapat memakai domain production yang disediakannya.

Jika token dan ID chat kosong, notifikasi admin nonaktif. Jika hanya salah satu diisi atau formatnya salah, peluncuran ditolak sebelum VPS diubah. API tidak menerima pilihan bot/penerima dari form.

Windows menerima tiket terenkripsi yang berlaku tujuh hari. Token bot dan Chat ID tidak dikirim ke VPS atau browser. Setelah setup Windows selesai, tugas mengirim tiket ke `/api/notify-ready`; backend memeriksa RDP dari luar VPS sebelum mengirim pesan berisi `Host`, `Username`, `Password`, `OS`, `Spesifikasi`, dan `ID instalasi` ke chat admin. Jika SSH diaktifkan dan layanan sudah berjalan, backend juga memverifikasi login SSH dengan akun yang sama dan menyebutkan bila SSH belum terverifikasi. Tugas ini tetap bekerja walau tab web ditutup atau VPS restart.

Tanda terima tersimpan di VPS agar kiriman yang sudah dikonfirmasi tidak diulang pada boot berikutnya. Jika respons jaringan hilang sesudah Telegram menerima pesan, pesan duplikat dengan ID instalasi yang sama diredam selama proses instance masih berjalan. Rotasi token bot membatalkan tiket lama. Bot API tidak memberikan enkripsi end-to-end untuk pesan kredensial; batasi akses ke chat admin.

## Hermes Dashboard dan Hermes WebUI di Windows

Centang **Pasang Hermes Dashboard dan Hermes WebUI** untuk menjalankan dua aplikasi pada profil Hermes yang sama. **Hermes Dashboard** mengelola konfigurasi dan sesi agen pada port bawaan 9119. **Hermes WebUI** dari nesquena menyediakan antarmuka chat pada port bawaan 8787. Keduanya punya pilihan akses, shortcut, password acak dan tugas startup sendiri. **Akses Hermes** di desktop RDP menampilkan alamat, login, status lokal dan sidik jari sertifikat. Windows DPAPI melindungi password pada akun RDP. [Dashboard Hermes Agent](https://hermes-agent.nousresearch.com/docs/user-guide/features/web-dashboard) · [Hermes WebUI](https://github.com/nesquena/hermes-webui)

- **IP + port** memakai HTTPS dengan sertifikat yang dibuat di VPS. Cocokkan sidik jarinya melalui RDP sebelum memasukkan password. Installer membuka port yang dipilih di Windows Firewall. Izinkan juga port itu di firewall provider bila diperlukan.
- **Cloudflare Tunnel** memakai kredensial JSON dari named tunnel yang dikelola lokal. Tempel isi `creds.json` ke kolom aplikasi atau klik **Pilih file .json** untuk mengisinya. Untuk satu tunnel bersama, isi dua hostname berbeda dan cukup masukkan JSON di salah satu kolom. Untuk dua tunnel, isi kedua kolom dengan kredensial masing-masing. Di DNS Cloudflare, arahkan setiap hostname ke `<Tunnel-ID>.cfargotunnel.com` sebagai CNAME dengan proxy aktif. Setelah itu VPS dapat menjalankan tunnel tanpa `cloudflared tunnel login`. Jika baru membuat tunnel, login dan buat tunnel di mesin tempat kamu mengelola akun Cloudflare. [Kredensial tunnel](https://developers.cloudflare.com/tunnel/features/locally-managed-tunnels/tunnel-permissions/) · [Routing Cloudflare](https://developers.cloudflare.com/tunnel/concepts/routing/)
- **Login Dashboard** memakai username RDP dan password khusus Dashboard. Caddy membatasi akses ke IP admin sebelum meneruskan koneksi ke Dashboard pada loopback. Installer memakai IP koneksi saat formulir dikirim, atau IPv4/IPv6 yang kamu isi. Kalau IP berubah, buka **Ubah IP admin Dashboard** lewat RDP. Kedua tugas aplikasi mencatat statusnya masing-masing di `%LOCALAPPDATA%\RdpInstaller\AgentStack\dashboard-status.json` dan `webui-status.json`.
- **ChatGPT/Codex OAuth** bisa dimulai di onboarding WebUI untuk OpenAI Codex atau lewat **Tambah akun Codex** di desktop RDP. Ulangi shortcut untuk menambah akun ke pool Hermes. **Tambah akun Antigravity** meminta label unik, lalu membuka login Google lewat CLI `agy`. Ulangi untuk setiap akun milikmu. Pool kedua provider dikelola terpisah. [Pool kredensial Hermes](https://hermes-agent.nousresearch.com/docs/user-guide/features/credential-pools) · [Plugin Antigravity multiakun](https://github.com/himanusia/hermes-antigravity-multiaccount)
- **Backup** dibuat lewat `hermes backup` di mesin lama. Unggah ZIP di form, hingga 64 MiB dan 256 MiB data terpilih setelah dibuka. Browser mengirim bagian 2 MiB lewat backend HTTPS dan SSH ke VPS tujuan. Sebelum reinstall, installer memeriksa SHA-256, CRC, path dan snapshot SQLite. Windows menjalankan `hermes import` sebagai pengguna RDP sebelum dashboard menyala. Untuk backup yang lebih besar, salin ZIP melalui RDP dan jalankan `hermes import "C:\path\backup.zip"` di profil tujuan. [Perintah backup dan import Hermes](https://hermes-agent.nousresearch.com/docs/reference/cli-commands)
- **Data migrasi** mencakup konfigurasi, persona `SOUL.md`, `memories/`, `skills/` beserta aset, `state.db`, `shared-state.db`, transkrip Hermes dan WebUI, `.env`, `auth.json` dan pasangan vault dari ZIP. Profil bernama di `profiles/` mengikuti aturan yang sama. Hentikan runtime lama sebelum memakai login OAuth hasil migrasi. Penyegaran token dari dua VPS dapat membatalkan sesi. Token kedaluwarsa atau login yang terikat ke Windows Credential Manager memerlukan otorisasi ulang.
- **Akun Antigravity** yang ditambahkan lewat shortcut menggunakan direktori profil di dalam `HERMES_HOME`. Registry dan data akun portabel yang ada dalam ZIP dipulihkan ke lokasi baru. Jika backup lama hanya menyertakan registry atau Google meminta verifikasi, buka **Tambah akun Antigravity** dengan label akun tersebut dan otorisasi ulang.

## Validasi lokal

`npm test` menjalankan tes hook shell, opsi backend, log publik, tiket notifikasi, socket RDP/TLS tiruan, dan perilaku console. Jalankan `tests/windows-access.test.ps1` dengan Windows PowerShell 5.1 untuk menguji konfigurasi SSH, penolakan MSI unsigned, retry, dan tanda terima memakai service/network mock. Tes tidak memasang OpenSSH, mengubah service laptop, atau menginstal ulang VPS.

Tes Node juga memeriksa upload, pilihan tunnel dan data sesi browser. Jalankan `python tests/hermes_profile_test.py` untuk profil dan riwayat SQLite, serta `tests/agent-stack-windows.test.ps1` untuk password dashboard, pemulihan dan tugas startup Windows.

Referensi: [OpenSSH Microsoft](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_install_firstuse), [konfigurasi server SSH](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh-server-configuration), [Telegram Bot API](https://core.telegram.org/bots/api#sendmessage).
