const { Client } = require('ssh2');
const { checkRdpReady, isPublicIpv4, validPort } = require('../lib/rdp-ready');
const { checkWindowsSsh } = require('../lib/windows-ssh');
const { publicLogs, rebootStarted } = require('../lib/public-logs');
const { isEnabled } = require('../lib/windows-policy');
const events = require('../public/install-events');
const { recordIsoEvent, readIsoEvents } = require('../lib/iso-events');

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
      // Keep early ISO warnings even after verbose initramfs output.
      conn.exec("grep '^\\[RDP_ISO_' /var/log/rdp_install.log 2>/dev/null | tail -n 3; tail -n 60 /var/log/rdp_install.log 2>/dev/null", (err, stream) => {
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
  if (Object.hasOwn(options, 'isoReport')) {
    const success = recordIsoEvent(options.key, options.isoReport);
    return res.status(success ? 200 : 400).json({ success });
  }
  const { ip, rdpPort = 3389, sshPort = 22, windowsSshPort = 22 } = options;
  if (!isPublicIpv4(ip) || !validPort(rdpPort) || !validPort(sshPort) || !validPort(windowsSshPort)) {
    return res.status(400).json({ success: false, message: 'IP atau port tidak valid.' });
  }
  const ready = await checkRdpReady(ip, rdpPort);
  const notices = readIsoEvents(options.isoReportId);
  if (ready) {
    const sshReady = isEnabled(options.enableSsh) && options.rdpUser && options.rdpPassword
      ? await checkWindowsSsh(options) : false;
    return res.status(200).json({
      success: true, status: 'DONE', rdpReady: true, rdpOpen: true, sshReady,
      logs: [...publicLogs(notices), { text: events.tls[0], type: events.tls[1] }]
    });
  }

  const canReadLog = Boolean(options.sshPassword || options.sshKey);
  const raw = canReadLog ? await readInstallLog(options) : null;
  if (raw?.trim() || notices) {
    const combined = [raw, notices].join('\n');
    const status = /\[RDP_(?:INSTALL_FAILED|ISO_STOP1[01])\]/.test(combined) ? 'ERROR'
      : rebootStarted.test(combined) ? 'RAM_BOOT' : raw?.trim() ? 'CONNECTING' : 'WAITING_RDP';
    return res.status(200).json({ success: true, status, rdpReady: false, rdpOpen: false, logs: publicLogs(combined) });
  }
  return res.status(200).json({
    success: true, status: 'WAITING_RDP', rdpReady: false, rdpOpen: false,
    logs: canReadLog ? [{ text: events.waiting[0], type: events.waiting[1] }] : []
  });
};
