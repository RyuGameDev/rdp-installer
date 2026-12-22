// Only fixed messages leave the server. Upstream output can contain credentials,
// signed download links, shell commands, and URLs without a scheme.
const rebootStarted = /^(?:\[RDP_REBOOTING\]|Install selesai(?: disiapkan)?! VPS akan reboot\.\.\.|🔄 (?:VPS reboot — tunggu .*|Rebooting sekarang\.\.\.))$/m;
const events = require('../public/install-events');
const messages = [
  [/^\[RDP_ISO_FALLBACK\]/, 'isoFallback'],
  [/^\[RDP_ISO_STOP10\]/, 'isoStop10'],
  [/^\[RDP_ISO_STOP11\]/, 'isoStop11'],
  [/\[RDP_LINODE_DISK_UNSAFE\]/, 'linodeDisk'],
  [/\[RDP_LINODE_BOOT_UNSUPPORTED\]/, 'linodeBoot'],
  [/\[RDP_LINODE_RAW\]/, 'linodeGrub'],
  [/\[RDP_LINODE_ROM_READY\]/, 'linodeMenu'],
  [/error|failed|gagal/i, 'failed'],
  [rebootStarted, 'reboot'],
  [/dependencies.*selesai|dependencies.*done/i, 'depsReady'],
  [/dependencies/i, 'deps'],
  [/reinstall.*download|download.*reinstall|Mendownload script/i, 'engine'],
  [/Payload.*disertakan|Menyiapkan windows-|Menyiapkan chrome-/i, 'startup'],
  [/Running Windows installer|Menjalankan instalasi|MOD ALPINE INITRD/i, 'windows'],
  [/download|unduh|\.iso\b/i, 'download'],
  [/format|partition|partisi/i, 'partition']
];

function publicLogs(raw) {
  const result = [];
  const seen = new Set();
  for (const line of String(raw || '').split(/\r?\n/)) {
    const clean = line.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, '');
    const match = messages.find(([pattern]) => pattern.test(clean));
    if (match?.[1] === 'failed' && (seen.has('isoStop10') || seen.has('isoStop11'))) continue;
    if (match && !seen.has(match[1])) {
      seen.add(match[1]);
      const [text, type] = events[match[1]];
      result.push({ text, type });
    }
  }
  return result;
}

module.exports = { publicLogs, rebootStarted };
