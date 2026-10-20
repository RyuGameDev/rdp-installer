// Only fixed messages leave the server. Upstream output can contain credentials,
// signed download links, shell commands, and URLs without a scheme.
const messages = [
  [/error|failed|gagal/i, 'Ada langkah instalasi yang gagal. Periksa log lokal VPS.', 'error'],
  [/reboot|restart|RAM_BOOT/i, 'VPS beralih ke lingkungan instalasi. Menunggu Windows.', 'system'],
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

module.exports = { publicLogs };
