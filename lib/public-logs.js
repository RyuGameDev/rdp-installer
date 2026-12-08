// Only fixed messages leave the server. Upstream output can contain credentials,
// signed download links, shell commands, and URLs without a scheme.
const rebootStarted = /^(?:\[RDP_REBOOTING\]|Install selesai(?: disiapkan)?! VPS akan reboot\.\.\.|🔄 (?:VPS reboot — tunggu .*|Rebooting sekarang\.\.\.))$/m;
const messages = [
  [/\[RDP_LINODE_DISK_UNSAFE\]/, 'Installer berhenti karena identitas disk tujuan Linode tidak dapat dipastikan.', 'error'],
  [/\[RDP_LINODE_BOOT_UNSUPPORTED\]/, 'Installer berhenti karena konfigurasi boot Linode belum mendukung jalur GRUB ini.', 'error'],
  [/\[RDP_LINODE_RAW\]/, 'Disk sistem Linode terverifikasi. Menyiapkan boot melalui GRUB.', 'system'],
  [/\[RDP_LINODE_ROM_READY\]/, 'GRUB berhasil membaca menu boot Linode dan menu Windows.', 'success'],
  [/error|failed|gagal/i, 'Ada langkah instalasi yang gagal. Periksa log lokal VPS.', 'error'],
  [rebootStarted, 'Installer meminta VPS reboot. Menunggu Windows.', 'system'],
  [/dependencies.*selesai|dependencies.*done/i, 'Dependensi instalasi siap.', 'success'],
  [/dependencies/i, 'Menyiapkan dependensi instalasi.', 'info'],
  [/reinstall.*download|download.*reinstall|Mendownload script/i, 'Menyiapkan mesin instalasi.', 'info'],
  [/Payload.*disertakan|Menyiapkan windows-|Menyiapkan chrome-/i, 'Menyiapkan konfigurasi startup Windows.', 'info'],
  [/Running Windows installer|Menjalankan instalasi|MOD ALPINE INITRD/i, 'Menyiapkan instalasi Windows dan driver.', 'system'],
  [/download|unduh|\.iso\b/i, 'Mengunduh berkas instalasi Windows.', 'info'],
  [/format|partition|partisi/i, 'Menyiapkan partisi Windows.', 'info']
];

function publicLogs(raw) {
  const result = [];
  const seen = new Set();
  for (const line of String(raw || '').split(/\r?\n/)) {
    const clean = line.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, '');
    const match = messages.find(([pattern]) => pattern.test(clean));
    if (match && !seen.has(match[1])) {
      seen.add(match[1]);
      result.push({ text: match[1], type: match[2] });
    }
  }
  return result;
}

module.exports = { publicLogs, rebootStarted };
