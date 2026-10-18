# 🎬 Panduan Script Rekaman Video Penjelasan Security (ETS PemFrame)
> **Estimasi Durasi:** 5 - 8 Menit  
> **Aplikasi:** SI-ADU KAMPUS (Laravel 11)  
> **Topik:** Komponen Framework yang Bertanggung Jawab untuk Keamanan Web  

---

### ⏱️ Menit 00:00 - 01:00 | Pembukaan & Pengenalan Studi Kasus
**Tindakan di Layar:**
Tampilkan halaman utama (Landing Page) SI-ADU KAMPUS di browser (bisa di mode mobile responsive via Inspect Element `Ctrl+Shift+M`).

**Narasi / Bicara:**
> *"Halo, selamat pagi/siang/malam kepada Bapak/Ibu Dosen pengampu mata kuliah Pemrograman Framework. Perkenalkan saya [NAMA LENGKAP], dengan NIM/NRP [NRP/NIM].*
>
> *Pada Evaluasi Tengah Semester kali ini, saya mengangkat studi kasus **SI-ADU KAMPUS**, yaitu Sistem Informasi Pengaduan & Whistleblowing Kampus berbasis Framework Laravel 11.*
>
> *Aplikasi ini dirancang dengan prinsip **Mobile-First** dan **Security-First**, di mana mahasiswa atau civitas akademika dapat melaporkan aspirasi atau pelanggaran secara terverifikasi maupun 100% anonim dengan token tracking rahasia."*

---

### ⏱️ Menit 01:00 - 02:30 | Demo Fitur & Responsivitas Mobile
**Tindakan di Layar:**
1. Tunjukkan tampilan mobile (navbar responsive, card pengaduan, tombol buat aduan).
2. Tunjukkan formulir pengaduan (pilih kategori, switch 'Kirim sebagai Anonim', upload bukti foto).
3. Submit pengaduan ➔ muncul nomor tiket / Tracking Token rahasia.
4. Login sebagai Tim Investigator/Admin ➔ masuk ke Dashboard investigasi, ubah status laporan.

**Narasi / Bicara:**
> *"Bisa kita lihat di sini, antarmuka web sangat responsif di perangkat mobile maupun desktop.*
>
> *Ketika pelapor membuat aduan, mereka dapat memilih mode anonim. Sistem tidak akan mencatat user_id mereka, melainkan men-generate kode unik agar pelapor tetap bisa memantau progres tanpa takut identitasnya diketahui pihak lain."*

---

### ⏱️ Menit 02:30 - 06:00 | Inti Penjelasan Komponen Framework untuk Security
**Tindakan di Layar:**
Buka Visual Studio Code / IDE, sorot file-file kode yang disebutkan:

#### 1. CSRF Protection (Cross-Site Request Forgery)
- **Buka file:** `resources/views/complaints/create.blade.php`
- **Tunjukkan:** `@csrf`
> *"Komponen pertama adalah **CSRF Protection**. Pada setiap form di Blade, kita menyisipkan `@csrf`. Laravel melalui middleware `ValidateCsrfToken` akan memverifikasi token sesi terenkripsi ini pada setiap request POST. Jika request datang dari website pihak ketiga tanpa token yang cocok, request akan ditolak dengan error 419 Page Expired."*

#### 2. Password Hashing & Authentication Guard
- **Buka file:** `database/seeders/UserSeeder.php` atau `app/Http/Controllers/AuthController.php`
- **Tunjukkan:** `Hash::make('password')` dan `Auth::attempt()`
> *"Komponen kedua adalah **Authentication & Password Hashing**. Laravel secara native menggunakan algoritma Bcrypt dengan salt acak bawaan melalui Facade `Hash`. Password tidak pernah disimpan plain-text di database. Sesi login dikelola aman dengan cookie terenkripsi AES-256 yang memiliki atribut HttpOnly sehingga kebal terhadap pencurian session via JavaScript."*

#### 3. Authorization & RBAC Middleware
- **Buka file:** `routes/web.php` dan `app/Http/Middleware/RoleMiddleware.php`
- **Tunjukkan:** `->middleware(['auth', 'role:investigator'])`
> *"Komponen ketiga adalah **Authorization Middleware**. Laravel memisahkan rute publik, rute pelapor, dan rute investigasi. Middleware ini bertindak sebagai gerbang (gatekeeper). Pengguna dengan role mahasiswa tidak akan bisa mengakses URL rute admin/investigator walaupun URL-nya ditebak secara langsung."*

#### 4. Pencegahan SQL Injection via Eloquent ORM
- **Buka file:** `app/Http/Controllers/ComplaintController.php`
- **Tunjukkan:** `Complaint::where('tracking_code', $code)->first()`
> *"Komponen keempat adalah **Eloquent ORM**. Laravel tidak menyambung string query SQL secara manual, melainkan menggunakan PDO Prepared Statements dan Parameter Binding. Input dari pengguna selalu diperlakukan sebagai literal value, bukan sintaks SQL yang bisa dieksekusi, sehingga aplikasi 100% aman dari celah SQL Injection."*

#### 5. Pencegahan XSS (Cross-Site Scripting) via Blade Engine
- **Buka file:** `resources/views/complaints/show.blade.php`
- **Tunjukkan:** `{{ $complaint->description }}`
> *"Komponen kelima adalah **Blade Auto-Escaping**. Ketika menampilkan data dari database, sintaks kurung kurawal ganda `{{ }}` secara otomatis menjalankan fungsi PHP `htmlspecialchars()`. Jika ada pengguna iseng yang memasukkan tag `<script>` berbahaya, script tersebut tidak akan dieksekusi oleh browser melainkan hanya ditampilkan sebagai teks biasa."*

#### 6. Validasi Input & Sanitasi Upload File
- **Buka file:** `app/Http/Requests/StoreComplaintRequest.php` atau di Controller
- **Tunjukkan:** rules `required|mimes:jpg,jpeg,png,pdf|max:5120`
> *"Komponen keenam adalah **Form Request Validation**. Laravel memvalidasi MIME type file secara ketat di sisi server. Penyerang tidak bisa mengunggah file berbahaya seperti file PHP backdoor berkedok foto karena Laravel memeriksa ekstensi dan tipe MIME fisik file tersebut."*

#### 7. Rate Limiting (Anti-Spam & Brute Force)
- **Buka file:** `app/Providers/AppServiceProvider.php` atau `routes/web.php`
- **Tunjukkan:** `throttle:login` atau `RateLimiter::for(...)`
> *"Komponen ketujuh adalah **Rate Limiter**. Laravel membatasi jumlah percobaan submit dan login dalam rentang waktu tertentu berdasarkan IP address untuk mencegah serangan Brute-Force dan spamming laporan palsu."*

---

### ⏱️ Menit 06:00 - 06:45 | Kesimpulan & Penutup
**Tindakan di Layar:**
Kembali ke halaman web atau tampilkan slide penutup.

**Narasi / Bicara:**
> *"Kesimpulannya, Framework Laravel 11 menyediakan ekosistem keamanan yang sangat kokoh dan berlapis—mulai dari lapisan network/HTTP via Middleware, lapisan data via Eloquent ORM, hingga lapisan presentasi via Blade Engine.*
>
> *Dengan arsitektur ini, web SI-ADU KAMPUS dapat menjamin kerahasiaan pelapor, integritas data investigasi, dan ketersediaan layanan dengan optimal.*
>
> *Demikian penjelasan dari saya untuk ETS Pemrograman Framework ini. Terima kasih atas perhatiannya, salam sejahtera."*
