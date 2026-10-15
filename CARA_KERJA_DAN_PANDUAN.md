# 🖥️ Panduan Lengkap & Analisis Cara Kerja Windows VPS Auto Installer

Dokumen ini menjelaskan secara mendalam bagaimana script installer yang Anda gunakan bekerja di balik layar, mengapa Linux VPS bisa diubah menjadi Windows RDP tanpa perlu panel VNC, serta bagaimana cara menggunakan installer buatan kita sendiri (baik via Terminal Bash maupun Web Dashboard Console).

---

## 🔍 Bagian 1: Analisis Cara Kerja (Reverse-Engineering)

Berdasarkan log yang Anda dapatkan saat proses install di `http://203.175.125.194:3063/console/42bd02a63fbfc22046e53760`, berikut adalah rahasia teknologi yang terjadi di balik layar:

```mermaid
flowchart TD
    A[VPS Ubuntu / Debian Aktif] --> B[Install Dependencies: curl, extlinux, mtools, syslinux]
    B --> C[Download Kernel Mini Alpine Linux ke /boot]
    C --> D[Modifikasi GRUB custom.cfg untuk Alpine Netboot RAM]
    D --> E[VPS Reboot ke Alpine Linux di Memory RAM]
    E --> F[Disk Utama /dev/vda Terbebas 100% dari Lock]
    F --> G[Download Windows ISO dari Cloudflare R2 / Mirror]
    G --> H[Partisi Disk: EFI Partition + NTFS]
    H --> I[Ekstrak install.wim menggunakan wimlib]
    I --> J[Inject VirtIO Drivers: viostor, netkvm, balloon]
    J --> K[Inject unattend.xml: Set User Administrator, Password, RDP Port 3389]
    K --> L[Reboot ke Windows Asli]
    L --> M[Windows OOBE Unattended Boot -> RDP Siap Digunakan!]
```

### 1. Masalah Utama: "Bagaimana Memformat Hard Disk yang Sedang Dipakai?"
Pada VPS cloud biasa (UpCloud, Linode, Hetzner, DigitalOcean, Contabo, AWS, dll.), hard disk `/dev/vda` sedang dipakai oleh sistem operasi Linux (Ubuntu). Linux tidak mengizinkan Anda menghapus partisi root `/` saat sistem masih berjalan di disk tersebut.

### 2. Trik Utama: "Alpine Linux Netboot Running in RAM"
Installer menggunakan engine open-source populer **`bin456789/reinstall`**:
1. Script mendownload kernel mini Alpine Linux (`vmlinuz-virt`) dan ramdisk (`initramfs-virt`) yang ukurannya hanya ~20 MB.
2. Script mendeteksi kartu jaringan, IP publik VPS, subnet, dan gateway, lalu mengemasnya ke dalam file `initrd`.
3. Script menulis konfigurasi baru ke bootloader GRUB (`/boot/grub/custom.cfg`).
4. VPS melakukan reboot. Saat menyala, GRUB memuat Alpine Linux **langsung ke dalam RAM (RAM-disk)**.
5. Begitu Alpine Linux hidup di dalam RAM, **seluruh hard disk fisik `/dev/vda` tidak lagi di-mount atau di-lock oleh Ubuntu**.

### 3. Mengapa Cloudflare R2 Digunakan?
Di log terlihat URL:
`https://pub-6dbb0a827a924e12aecd6e56406c953b.r2.dev/Windows10Pro.iso`
- **Cloudflare R2** memiliki fitur **Zero Egress Fee** (gratis bandwidth download).
- Server R2 memiliki kecepatan multi-gigabit di seluruh dunia (Singapore, Tokyo, US, Eropa), sehingga proses download ISO 4.5 GB di VPS hanya memakan waktu 30 - 60 detik!

### 4. Inject Driver VirtIO (Pencegah BSOD)
VPS KVM/QEMU menggunakan controller storage virtual (`virtio-scsi` / `viostor`) dan kartu jaringan virtual (`virtio-net` / `netkvm`).
- Jika Anda menginstall Windows biasa tanpa driver ini, Windows akan mengalami **Blue Screen of Death (BSOD)** dengan pesan `INACCESSIBLE_BOOT_DEVICE` atau Windows tidak punya koneksi internet.
- Script secara otomatis menyuntikkan driver VirtIO ke dalam driver store offline Windows (`Dism` / `wimlib`) sebelum Windows pertama kali dinyalakan.

### 5. Konfigurasi Otomatis (Unattended Setup / `unattend.xml`)
Sebelum reboot ke Windows, script menulis file konfigurasi `unattend.xml` ke dalam folder `C:\Windows\Panther\`:
- Melewati setup awal OOBE (pilih bahasa, akun Microsoft, privasi).
- Membuat akun `Administrator` dengan password yang Anda tentukan (contoh: `Admin123`).
- Mengaktifkan Windows Remote Desktop (mengubah registry `fDenyTSConnections = 0`).
- Membuka firewall Windows untuk port TCP 3389.
- Meng-expand partisi Windows secara otomatis agar memenuhi seluruh ukuran hard disk VPS Anda.

---

## 🛠️ Bagian 2: Installer yang Sudah Kita Buat Untuk Anda

Di dalam folder proyek ini (`d:\ryudev_area\rdp installer`), kami telah membuatkan 2 solusi lengkap:

1. **Standalone Bash Script (`scripts/windows_installer.sh`)**
   - Bisa dijalankan langsung di terminal VPS Linux manapun via SSH.
   - Memiliki menu interaktif dengan pilihan OS lengkap, custom password, dan custom RDP port.
2. **Web Installer Dashboard & Live Streaming Console (`server.js` + `public/`)**
   - Web application Node.js lengkap yang mereplikasi persis tampilan dan fungsi web console yang Anda gunakan (`:3063/console/:id`).
   - Dilengkapi form input IP VPS, password root, pilihan OS radio-card yang modern, progress step real-time (Konek SSH -> Download ISO -> Install Windows -> Reboot -> Selesai), counter waktu elapsed, dan kotak kredensial RDP dengan tombol 1-klik copy.

---

## 🚀 Bagian 3: Cara Menggunakan

### Opsi A: Menggunakan Script Bash Langsung di VPS Target

1. Login ke VPS Linux Anda via SSH:
   ```bash
   ssh root@ip_vps_kamu
   ```

2. Jalankan perintah instalasi (bisa upload file `windows_installer.sh` atau gunakan curl):
   ```bash
   # Berikan hak eksekusi
   chmod +x windows_installer.sh

   # Jalankan secara interaktif
   bash windows_installer.sh
   ```

3. Anda juga bisa menjalankannya tanpa prompt (mode otomatis):
   ```bash
   bash windows_installer.sh --os 1 --pass Admin123 --port 3389 -y
   ```
   *Daftar pilihan `--os`:*
   - `1`: Windows 10 Pro (Original)
   - `2`: Windows 11 Pro (Original)
   - `3`: Tiny10 23H2 x64 (Ringan)
   - `4`: Tiny11 24H2 x64 (Ringan)
   - `5`: Windows Server 2022
   - `6`: Windows Server 2025 Datacenter
   - `7`: Custom ISO URL (`--iso "https://..."`)

---

### Opsi B: Menjalankan Web Console Server (Port 3063)

Anda bisa menjalankan web server installer ini di laptop/PC Anda atau di VPS master untuk melayani instalasi ke banyak VPS klien:

1. Jalankan server:
   ```bash
   npm start
   ```
2. Buka browser di:
   ```text
   http://localhost:3063
   ```
3. Di halaman web:
   - Masukkan **IP VPS Target**.
   - Masukkan **Password SSH Root**.
   - Pilih versi Windows (Windows 10, 11, Tiny10, Server, dll.).
   - Tentukan Password RDP baru.
   - Klik **"🚀 Mulai Install Windows & Buka Console"**.
4. Anda akan otomatis dialihkan ke halaman Live Console:
   - Menampilkan live output terminal baris demi baris via SSE (Server-Sent Events).
   - Indikator status berganti otomatis: *Konek SSH* ➔ *Download ISO* ➔ *Install Windows* ➔ *Reboot* ➔ *Selesai*.
   - Saat proses selesai, kotak informasi RDP muncul lengkap dengan tombol copy kredensial.

---

## 💡 Bagian 4: Cara Membuat & Menyimpan ISO Windows Sendiri (Cloudflare R2 Gratis)

Jika Anda ingin menyimpan ISO Windows kustom Anda sendiri (misalnya ISO yang sudah diaktivasi atau sudah diinstall Chrome/tools tertentu):

1. Buat akun gratis di [Cloudflare.com](https://cloudflare.com).
2. Masuk ke menu **R2 Object Storage**.
3. Buat Bucket baru (contoh: `my-windows-iso`).
   - Cloudflare R2 memberikan **10 GB penyimpanan gratis** dan **0 biaya bandwidth download (Unlimited Egress)**.
4. Upload file `.iso` Windows Anda ke bucket tersebut.
5. Di tab **Settings** bucket, aktifkan **Public Access** (atau hubungkan custom domain Anda).
6. Anda akan mendapatkan direct link seperti:
   `https://pub-xxxxxx.r2.dev/Windows10Pro.iso`
7. Gunakan link tersebut di opsi `[7] Custom Windows ISO` pada installer!
