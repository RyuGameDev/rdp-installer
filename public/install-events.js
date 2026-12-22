// Only known public events are kept in browser history. Raw SSH output never belongs here.
const installEvents = {
  connect: ['Menghubungkan ke VPS target...', 'system'],
  isoFallback: ['ISO Windows 11 dari MediaFire gagal. Mencoba ISO Microsoft 25H2 (build 26200.6584).', 'warn'],
  isoStop10: ['ISO Windows 10 dari MediaFire tidak tersedia atau tidak lengkap. Instalasi dihentikan.', 'error'],
  isoStop11: ['ISO cadangan Microsoft juga gagal. Instalasi Windows 11 dihentikan.', 'error'],
  linodeDisk: ['Installer berhenti karena identitas disk tujuan Linode tidak dapat dipastikan.', 'error'],
  linodeBoot: ['Installer berhenti karena konfigurasi boot Linode belum mendukung jalur GRUB ini.', 'error'],
  linodeGrub: ['Disk sistem Linode terverifikasi. Menyiapkan boot melalui GRUB.', 'system'],
  linodeMenu: ['GRUB berhasil membaca menu boot Linode dan menu Windows.', 'success'],
  failed: ['Ada langkah instalasi yang gagal. Periksa log lokal VPS.', 'error'],
  reboot: ['Installer meminta VPS reboot. Menunggu Windows.', 'system'],
  depsReady: ['Dependensi instalasi siap.', 'success'],
  deps: ['Menyiapkan dependensi instalasi.', 'info'],
  engine: ['Menyiapkan mesin instalasi.', 'info'],
  startup: ['Menyiapkan konfigurasi startup Windows.', 'info'],
  windows: ['Menyiapkan instalasi Windows dan driver.', 'system'],
  download: ['Mengunduh berkas instalasi Windows.', 'info'],
  partition: ['Menyiapkan partisi Windows.', 'info'],
  waiting: ['Log instalasi belum bisa dibaca. Menunggu respons RDP. Konsol VPS menampilkan kondisi boot saat ini.', 'info'],
  tls: ['Layanan RDP merespons dan koneksi TLS berhasil.', 'success'],
  ready: ['RDP siap. Kredensial sekarang dapat digunakan.', 'success']
};
if (typeof module !== 'undefined') module.exports = installEvents;
