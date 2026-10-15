const express = require('express');
const cors = require('cors');
const path = require('path');
const crypto = require('crypto');
const net = require('net');
const { Client } = require('ssh2');

const app = express();
const PORT = process.env.PORT || 3063;

app.use(cors());
app.use(express.json());
app.use(express.urlencoded({ extended: true }));
app.use(express.static(path.join(__dirname, 'public')));

// In-memory jobs store
const jobs = new Map();

// OS Choices mapping
const OS_MAP = {
  '1': { name: 'Windows 10 Pro (Original)', fallback: 'Windows 10 Pro', iso: 'https://pub-6dbb0a827a924e12aecd6e56406c953b.r2.dev/Windows10Pro.iso' },
  '2': { name: 'Windows 11 Pro (Original)', fallback: 'Windows 11 Pro', iso: 'https://pub-6dbb0a827a924e12aecd6e56406c953b.r2.dev/Windows11Pro.iso' },
  '3': { name: 'Tiny10 23H2 x64 (Ringan - Win10)', fallback: 'Windows 10 Pro', iso: 'https://archive.org/download/tiny-10-23-h2-x64/tiny10%2023h2%20x64.iso' },
  '4': { name: 'Tiny11 24H2 x64 (Ringan - Win11)', fallback: 'Windows 11 Pro', iso: 'https://archive.org/download/tiny-11-23-h2-x64/tiny11%2023h2%20x64.iso' },
  '5': { name: 'Windows Server 2022', fallback: 'Windows Server 2022 SERVERDATACENTER', iso: 'https://pub-6dbb0a827a924e12aecd6e56406c953b.r2.dev/WindowsServer2022.iso' },
  '6': { name: 'Windows Server 2025 Datacenter', fallback: 'Windows Server 2025 SERVERDATACENTER', iso: 'https://pub-6dbb0a827a924e12aecd6e56406c953b.r2.dev/WindowsServer2025.iso' },
  '7': { name: 'Custom Windows ISO', fallback: 'Windows 10 Pro', iso: '' }
};

function formatTime(date = new Date()) {
  return date.toLocaleTimeString('id-ID', { hour12: false });
}

function broadcast(job, eventType, data) {
  const payload = `data: ${JSON.stringify({ type: eventType, ...data })}\n\n`;
  job.clients.forEach(client => {
    try {
      client.write(payload);
    } catch (e) {
      // client disconnected
    }
  });
}

function appendLog(job, message, logType = 'info') {
  const time = formatTime();
  const logEntry = { time, message, type: logType };
  job.logs.push(logEntry);
  broadcast(job, 'log', logEntry);
}

function updateStatus(job, newStatus) {
  if (job.status === newStatus) return;
  job.status = newStatus;
  broadcast(job, 'status', { status: newStatus });
}

// Background poller to detect when Windows RDP port (3389) opens
function startRdpPoller(job) {
  if (job.pollerInterval) return;
  let attempts = 0;
  const maxAttempts = 60; // 30 minutes (every 30s)

  job.pollerInterval = setInterval(() => {
    attempts++;
    const socket = new net.Socket();
    socket.setTimeout(4000);

    socket.on('connect', () => {
      socket.destroy();
      clearInterval(job.pollerInterval);
      job.pollerInterval = null;
      appendLog(job, `🎉 Port RDP ${job.rdpPort} terbuka! Windows berhasil terinstall dan siap digunakan!`, 'success');
      updateStatus(job, 'DONE');
    });

    socket.on('timeout', () => {
      socket.destroy();
    });

    socket.on('error', () => {
      socket.destroy();
    });

    socket.connect(Number(job.rdpPort), job.ip);

    if (attempts >= maxAttempts) {
      clearInterval(job.pollerInterval);
      job.pollerInterval = null;
      appendLog(job, '⚠️ Waktu tunggu otomatis habis. Silakan coba akses RDP langsung.', 'warn');
      updateStatus(job, 'DONE');
    }
  }, 30000);
}

// Start SSH installation process
function runInstallProcess(job, sshConfig) {
  const conn = new Client();
  updateStatus(job, 'CONNECTING');
  appendLog(job, `🔌 Menghubungkan SSH ke ${job.ip}:${sshConfig.port}...`, 'system');

  conn.on('ready', () => {
    appendLog(job, '🔌 SSH connected! Starting install script...', 'system');
    updateStatus(job, 'DOWNLOADING');

    const osData = OS_MAP[job.osChoice] || OS_MAP['1'];
    const selectedIso = job.customIso || osData.iso;
    const fallbackBuild = osData.fallback;
    const gpuActive = job.enableGpu === true || job.enableGpu === 'true' || job.enableGpu === 1 || job.enableGpu === undefined;

    let gpuPatchSnippet = '';
    if (gpuActive) {
      gpuPatchSnippet = `
echo "[*] Mengaktifkan Software GPU 3D Auto-Setup (Mesa3D / LLVMpipe)..."
cat << 'EOF_GPU_PATCH' > /tmp/patch_trans.sh
#!/bin/sh
TRANS_FILE="$1"
[ -f "$TRANS_FILE" ] || exit 0
if grep -q 'windows-gpu.bat' "$TRANS_FILE"; then
  exit 0
fi

TMP_FILE=$(mktemp)
while IFS= read -r line || [ -n "$line" ]; do
    printf '%s\\n' "$line" >> "$TMP_FILE"
    if printf '%s\\n' "$line" | grep -q 'bats=.*windows-resize\\.bat'; then
        cat << 'EOF_GPU_BAT' >> "$TMP_FILE"
    cat << 'EOF_GPU_SCRIPT' > $os_dir/windows-gpu.bat
@echo off
powershell -ExecutionPolicy Bypass -NoLogo -NoProfile -NonInteractive -Command "irm https://raw.githubusercontent.com/RyuGameDev/rdp-installer/main/scripts/enable_software_gpu.ps1 | iex" > C:\\gpu_install.log 2>&1
del "%~f0"
EOF_GPU_SCRIPT
    unix2dos $os_dir/windows-gpu.bat
    bats="$bats windows-gpu.bat"
EOF_GPU_BAT
    fi
done < "$TRANS_FILE"
mv "$TMP_FILE" "$TRANS_FILE"
EOF_GPU_PATCH
chmod +x /tmp/patch_trans.sh

sed -i 's|chmod a+x \\$initrd_dir/trans.sh|[ -f /tmp/patch_trans.sh ] \\&\\& /tmp/patch_trans.sh \\$initrd_dir/trans.sh; chmod a+x \\$initrd_dir/trans.sh|' reinstall.sh
echo "[✓] Patch Software GPU berhasil disuntikkan ke installer"
`;
    }

    // Shell script to execute remotely
    const remoteScript = `
export DEBIAN_FRONTEND=noninteractive
echo "====================================="
echo "WINDOWS AUTO INSTALLER v8.2"
echo "====================================="
echo "OS dipilih : ${osData.name}"
echo "Username   : ${job.rdpUser}"
echo "Password   : ${job.rdpPassword}"
echo "RDP Port   : ${job.rdpPort}"
echo "SSH Port   : ${sshConfig.port}"
echo "IP VPS     : ${job.ip}"
echo "Auto GPU   : ${gpuActive ? 'Aktif (Mesa3D LLVMpipe)' : 'Nonaktif'}"
echo "====================================="
echo "WARNING: Semua data di VPS akan TERHAPUS!"
echo "[*] Menginstall dependencies..."
echo "📦 Installing dependencies..."

if command -v apt-get >/dev/null 2>&1; then
  apt-get update -y >/dev/null 2>&1
  apt-get install -y curl wget extlinux mtools syslinux syslinux-common
elif command -v dnf >/dev/null 2>&1; then
  dnf install -y curl wget syslinux mtools
elif command -v yum >/dev/null 2>&1; then
  yum install -y curl wget syslinux mtools
fi

echo "[✓] Dependencies selesai"
echo "[*] Mengecek URL ISO..."

USE_ISO=false
if [ -n "${selectedIso}" ]; then
  HTTP_CODE=$(curl -sIL -o /dev/null -w "%{http_code}" "${selectedIso}" || echo "000")
  if [ "$HTTP_CODE" = "200" ] || [ "$HTTP_CODE" = "206" ] || [ "$HTTP_CODE" = "302" ]; then
    echo "[✓] URL ISO OK (HTTP $HTTP_CODE)"
    USE_ISO=true
  else
    echo "[!] ISO mirror status $HTTP_CODE, fallback ke generator upstream"
  fi
fi

echo "[*] Mendownload script reinstall..."
echo "⬇️ Downloading reinstall script..."
curl -sSL -O https://raw.githubusercontent.com/bin456789/reinstall/main/reinstall.sh || wget -qO reinstall.sh https://raw.githubusercontent.com/bin456789/reinstall/main/reinstall.sh
chmod +x reinstall.sh
echo "[✓] reinstall.sh berhasil didownload"
${gpuPatchSnippet}
DISK_DEV=$(lsblk -dn -o NAME,TYPE | grep -E 'disk' | head -n1 | awk '{print $1}')
echo "[*] Disk terdeteksi: /dev/$DISK_DEV"
echo "[*] Menjalankan instalasi Windows..."
echo "🚀 Running Windows installer..."

if [ "$USE_ISO" = "true" ]; then
  bash reinstall.sh windows \
    --iso="${selectedIso}" \
    --image-name="${fallbackBuild}" \
    --username="${job.rdpUser}" \
    --password="${job.rdpPassword}" \
    --rdp-port="${job.rdpPort}" \
    --allow-ping
else
  bash reinstall.sh windows \
    --image-name="${fallbackBuild}" \
    --lang=en-us \
    --username="${job.rdpUser}" \
    --password="${job.rdpPassword}" \
    --rdp-port="${job.rdpPort}" \
    --allow-ping
fi

echo "====================================="
echo "Install selesai! VPS akan reboot..."
echo "Tunggu 15-30 menit lalu akses ke:"
echo "IP       : ${job.ip}"
echo "RDP Port : ${job.rdpPort}"
echo "Username : ${job.rdpUser}"
echo "Password : ${job.rdpPassword}"
echo "====================================="
echo "✅ Script selesai dijalankan. VPS sedang reboot ke Windows..."
sleep 2
reboot
`;

    conn.exec(remoteScript, { pty: true }, (err, stream) => {
      if (err) {
        appendLog(job, `Gagal mengeksekusi perintah: ${err.message}`, 'error');
        updateStatus(job, 'ERROR');
        conn.end();
        return;
      }

      let buffer = '';
      stream.on('data', (data) => {
        const text = data.toString();
        buffer += text;
        const lines = buffer.split(/\r?\n/);
        buffer = lines.pop(); // keep partial line

        for (const rawLine of lines) {
          const line = rawLine.replace(/[\x1b\x9b][[()#;?]*(?:[0-9]{1,4}(?:;[0-9]{0,4})*)?[0-9A-ORZcf-nqry=><]/g, '').trim();
          if (!line) continue;

          let type = 'info';
          if (line.includes('✓') || line.includes('selesai') || line.includes('OK')) type = 'success';
          else if (line.includes('WARN') || line.includes('WARNING') || line.includes('!')) type = 'warn';
          else if (line.includes('ERROR') || line.includes('Error') || line.includes('failed')) type = 'error';
          else if (line.includes('🚀') || line.includes('📦') || line.includes('⬇️') || line.includes('🔌') || line.includes('*****')) type = 'system';

          // Detect status triggers
          if (line.includes('Running Windows installer') || line.includes('MOD ALPINE INITRD')) {
            updateStatus(job, 'INSTALLING');
          } else if (line.includes('reboot') || line.includes('Reboot') || line.includes('VPS sedang reboot')) {
            updateStatus(job, 'REBOOTING');
          }

          appendLog(job, line, type);
        }
      });

      stream.on('close', () => {
        conn.end();
        appendLog(job, '🔄 Setup done! VPS will reboot to Windows installer...', 'warn');
        appendLog(job, '🔄 VPS reboot — tunggu 15–30 menit sebelum RDP...', 'warn');
        updateStatus(job, 'REBOOTING');
        startRdpPoller(job);
      });
    });
  });

  conn.on('error', (err) => {
    appendLog(job, `❌ SSH Connection Error: ${err.message}`, 'error');
    updateStatus(job, 'ERROR');
  });

    const sshConnectOptions = {
      host: sshConfig.host,
      port: sshConfig.port,
      username: sshConfig.username,
      readyTimeout: 30000,
      tryKeyboard: true
    };

    if (sshConfig.sshKey && sshConfig.sshKey.trim()) {
      sshConnectOptions.privateKey = sshConfig.sshKey.trim();
    } else {
      sshConnectOptions.password = sshConfig.password;
    }

    conn.connect(sshConnectOptions);
}

// API Routes
app.post('/api/install', (req, res) => {
  const { ip, sshPort = 22, sshUser = 'root', sshPassword, sshKey, os = '1', customIso = '', rdpUser = 'Ryudev', rdpPassword = 'Ryudevpro', rdpPort = 3389, enableGpu = true } = req.body;

  if (!ip || (!sshPassword && !sshKey)) {
    return res.status(400).json({ success: false, message: 'IP VPS dan Kredensial SSH (Password atau Private Key .pem) harus diisi!' });
  }

  const id = crypto.randomUUID().replace(/-/g, '').slice(0, 24);
  const osData = OS_MAP[os] || OS_MAP['1'];

  const job = {
    id,
    ip: ip.trim(),
    osChoice: os,
    osName: osData.name,
    customIso: customIso.trim(),
    rdpUser: rdpUser.trim() || 'Ryudev',
    rdpPassword: rdpPassword.trim() || 'Ryudevpro',
    rdpPort: rdpPort || 3389,
    enableGpu: enableGpu === true || enableGpu === 'true' || enableGpu === 1 || enableGpu === undefined,
    status: 'CONNECTING',
    startTime: Date.now(),
    logs: [],
    clients: []
  };

  jobs.set(id, job);

  // Run async installation in background
  runInstallProcess(job, {
    host: job.ip,
    port: Number(sshPort) || 22,
    username: sshUser.trim() || 'root',
    password: sshPassword,
    sshKey: sshKey ? sshKey.trim() : ''
  });

  res.json({
    success: true,
    jobId: id,
    consoleUrl: `/console/${id}`
  });
});

// Get job state JSON (for Bot / external polling)
app.get('/api/job/:id', (req, res) => {
  const job = jobs.get(req.params.id);
  if (!job) return res.status(404).json({ error: 'Job not found' });

  res.json({
    id: job.id,
    ip: job.ip,
    osName: job.osName,
    status: job.status,
    rdpUser: job.rdpUser,
    rdpPassword: job.rdpPassword,
    rdpPort: job.rdpPort,
    startTime: job.startTime,
    elapsedSeconds: Math.floor((Date.now() - job.startTime) / 1000),
    logsCount: job.logs.length,
    latestLog: job.logs[job.logs.length - 1] || null
  });
});

// SSE endpoint for console stream
app.get('/console/stream/:id', (req, res) => {
  const job = jobs.get(req.params.id);
  if (!job) return res.status(404).end('Job not found');

  res.setHeader('Content-Type', 'text/event-stream');
  res.setHeader('Cache-Control', 'no-cache');
  res.setHeader('Connection', 'keep-alive');
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.flushHeaders();

  // Send current status immediately
  res.write(`data: ${JSON.stringify({ type: 'status', status: job.status })}\n\n`);

  job.clients.push(res);

  req.on('close', () => {
    job.clients = job.clients.filter(c => c !== res);
  });
});

// Render console HTML
app.get('/console/:id', (req, res) => {
  const job = jobs.get(req.params.id);
  if (!job) {
    return res.status(404).send(`
      <!DOCTYPE html>
      <html lang="id">
      <head><meta charset="UTF-8"><title>404 Not Found</title></head>
      <body style="background:#0d1117;color:#fff;font-family:sans-serif;padding:40px;text-align:center;">
        <h2>Session Console Tidak Ditemukan</h2>
        <p>ID Console ini sudah kadaluarsa atau server baru saja direstart.</p>
        <a href="/" style="color:#58a6ff;">Kembali ke Halaman Utama</a>
      </body>
      </html>
    `);
  }

  res.sendFile(path.join(__dirname, 'public', 'console.html'));
});

// Listen on all network interfaces when run standalone
if (require.main === module) {
  app.listen(PORT, '0.0.0.0', () => {
    console.log(`=======================================================`);
    console.log(`🚀 Windows VPS RDP Installer Server running!`);
    console.log(`🌐 Local Web UI: http://localhost:${PORT}`);
    console.log(`=======================================================`);
  });
}

module.exports = app;
