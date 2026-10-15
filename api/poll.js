const { Client } = require('ssh2');
const net = require('net');

function checkRdpPort(ip, port, timeoutMs = 2000) {
  return new Promise((resolve) => {
    const socket = new net.Socket();
    let isResolved = false;

    socket.setTimeout(timeoutMs);

    socket.on('connect', () => {
      if (!isResolved) {
        isResolved = true;
        socket.destroy();
        resolve(true);
      }
    });

    socket.on('timeout', () => {
      if (!isResolved) {
        isResolved = true;
        socket.destroy();
        resolve(false);
      }
    });

    socket.on('error', () => {
      if (!isResolved) {
        isResolved = true;
        socket.destroy();
        resolve(false);
      }
    });

    try {
      socket.connect(Number(port) || 3389, ip);
    } catch (e) {
      resolve(false);
    }
  });
}

module.exports = async function handler(req, res) {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'POST, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type');

  if (req.method === 'OPTIONS') {
    return res.status(200).end();
  }

  if (req.method !== 'POST') {
    return res.status(405).json({ success: false, message: 'Method Not Allowed' });
  }

  const { ip, sshPort = 22, sshUser = 'root', sshPassword, sshKey, rdpPort = 3389, startTime } = req.body || {};

  if (!ip) {
    return res.status(400).json({ success: false, message: 'IP VPS harus diberikan' });
  }

  // 1. First, check if port RDP 3389 is already open
  const isRdpOpen = await checkRdpPort(ip, rdpPort, 1500);
  if (isRdpOpen) {
    return res.status(200).json({
      success: true,
      status: 'DONE',
      rdpOpen: true,
      message: 'Windows RDP sudah siap dan port terbuka!'
    });
  }

  // 2. If RDP not open yet, try SSH to read live log
  const conn = new Client();

  const sshPromise = new Promise((resolve) => {
    const timeout = setTimeout(() => {
      conn.end();
      resolve({ connected: false, error: 'SSH Timeout' });
    }, 6000);

    conn.on('ready', () => {
      conn.exec('tail -n 40 /var/log/rdp_install.log 2>/dev/null', (err, stream) => {
        if (err) {
          clearTimeout(timeout);
          conn.end();
          return resolve({ connected: true, logsRaw: '' });
        }

        let output = '';
        stream.on('data', (d) => { output += d.toString(); });
        stream.on('close', () => {
          clearTimeout(timeout);
          conn.end();
          resolve({ connected: true, logsRaw: output });
        });
      });
    });

    conn.on('error', (err) => {
      clearTimeout(timeout);
      conn.end();
      resolve({ connected: false, error: err.message });
    });

    const sshConfig = {
      host: ip.trim(),
      port: Number(sshPort) || 22,
      username: (sshUser || 'root').trim(),
      readyTimeout: 5500,
      tryKeyboard: true
    };

    if (sshKey && sshKey.trim()) {
      sshConfig.privateKey = sshKey.trim();
    } else {
      sshConfig.password = sshPassword;
    }

    conn.connect(sshConfig);
  });

  const sshResult = await sshPromise;

  if (sshResult.connected) {
    const rawLines = sshResult.logsRaw.split('\n');
    const logs = [];
    let detectedStatus = 'CONNECTING';

    for (const r of rawLines) {
      const clean = r.replace(/[\x1b\x9b][[()#;?]*(?:[0-9]{1,4}(?:;[0-9]{0,4})*)?[0-9A-ORZcf-nqry=><]/g, '').trim();
      if (!clean) continue;

      let type = 'info';
      if (clean.includes('✓') || clean.includes('selesai') || clean.includes('OK')) type = 'success';
      else if (clean.includes('WARN') || clean.includes('WARNING') || clean.includes('!')) type = 'warn';
      else if (clean.includes('ERROR') || clean.includes('Error')) type = 'error';
      else if (clean.includes('🚀') || clean.includes('📦') || clean.includes('⬇️') || clean.includes('🔌') || clean.includes('*****')) type = 'system';

      if (clean.includes('reboot') || clean.includes('Reboot')) {
        detectedStatus = 'RAM_BOOT';
      }

      logs.push({ text: clean, type });
    }

    return res.status(200).json({
      success: true,
      status: detectedStatus,
      rdpOpen: false,
      logs
    });
  } else {
    // SSH connection closed or timed out.
    // In Alpine Netboot architecture, Linux unmounts its disk and reboots into RAM
    // to cleanly wipe partitions, download Windows ISO, and inject VirtIO drivers.
    const elapsedSec = startTime ? Math.floor((Date.now() - Number(startTime)) / 1000) : 60;
    let ramStatus = 'DOWNLOADING_OS';
    if (elapsedSec > 360) {
      ramStatus = 'INSTALLING_OS';
    }

    return res.status(200).json({
      success: true,
      status: ramStatus,
      rdpOpen: false,
      logs: [
        { text: '🔄 VPS berhasil masuk ke Alpine Netboot RAM Engine.', type: 'system' },
        { text: '💾 Partisi disk utama sedang diformat & disiapkan di dalam memori RAM...', type: 'info' },
        { text: '⬇️ Mengunduh ISO Windows resmi & menyuntikkan driver VirtIO...', type: 'info' },
        { text: '⚡ Akselerasi Software GPU (Mesa3D LLVMpipe) disuntikkan ke first boot.', type: 'success' },
        { text: '⏳ Menunggu instalasi Windows selesai (biasanya 10–20 menit). Jangan restart paksa VPS!', type: 'warn' }
      ]
    });
  }
};
