const { Client } = require('ssh2');
const { checkRdpReady, isPublicIpv4, validPort } = require('../lib/rdp-ready');
const { checkWindowsSsh } = require('../lib/windows-ssh');
const { publicLogs, rebootStarted } = require('../lib/public-logs');
const { isEnabled } = require('../lib/windows-policy');

function readInstallLog(options) {
  return new Promise(resolve => {
    const conn = new Client();
    let finished = false;
    const finish = value => {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      conn.end();
      resolve(value);
    };
    const timer = setTimeout(() => finish(null), 4500);
    conn.on('error', () => finish(null));
    conn.on('close', () => finish(null));
    conn.on('ready', () => {
      conn.exec('tail -n 60 /var/log/rdp_install.log 2>/dev/null', (err, stream) => {
        if (err) return finish('');
        let output = '';
        stream.on('data', chunk => { output = (output + chunk.toString()).slice(-65536); });
        stream.on('close', () => finish(output));
        stream.on('error', () => finish(''));
      });
    });
    try {
      conn.connect({
        host: options.ip, port: Number(options.sshPort) || 22,
        username: options.sshUser || 'root', readyTimeout: 4000,
        ...(options.sshKey ? { privateKey: options.sshKey } : { password: options.sshPassword })
      });
    } catch { finish(null); }
  });
}

module.exports = async function handler(req, res) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') return res.status(405).json({ success: false });
  const options = req.body || {};
  const { ip, rdpPort = 3389, sshPort = 22, windowsSshPort = 22 } = options;
  if (!isPublicIpv4(ip) || !validPort(rdpPort) || !validPort(sshPort) || !validPort(windowsSshPort)) {
    return res.status(400).json({ success: false, message: 'IP atau port tidak valid.' });
  }
  const ready = await checkRdpReady(ip, rdpPort);
  if (ready) {
    const sshReady = isEnabled(options.enableSsh) && options.rdpUser && options.rdpPassword
      ? await checkWindowsSsh(options) : false;
    return res.status(200).json({
      success: true, status: 'DONE', rdpReady: true, rdpOpen: true, sshReady,
      logs: [{ text: 'Layanan RDP merespons dan koneksi TLS berhasil.', type: 'success' }]
    });
  }

  const raw = await readInstallLog(options);
  if (raw !== null) {
    const status = raw.includes('[RDP_INSTALL_FAILED]') ? 'ERROR' : rebootStarted.test(raw) ? 'RAM_BOOT' : 'CONNECTING';
    return res.status(200).json({ success: true, status, rdpReady: false, rdpOpen: false, logs: publicLogs(raw) });
  }
  const elapsed = options.startTime ? (Date.now() - Number(options.startTime)) / 1000 : 0;
  return res.status(200).json({
    success: true, status: elapsed > 360 ? 'INSTALLING_OS' : 'DOWNLOADING_OS',
    rdpReady: false, rdpOpen: false, estimated: true,
    logs: [{ text: 'SSH instalasi terputus. Menunggu Windows; tahap saat ini masih perkiraan sampai layanan RDP merespons.', type: 'info' }]
  });
};
