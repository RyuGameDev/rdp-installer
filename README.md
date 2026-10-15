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
    └── windows_installer.sh      # Bash script installer untuk VPS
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
