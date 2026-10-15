const { Client } = require('ssh2');

const OS_MAP = {
  '1': { name: 'Windows 10 Pro (Original)', fallback: 'Windows 10 Pro', iso: 'https://pub-6dbb0a827a924e12aecd6e56406c953b.r2.dev/Windows10Pro.iso' },
  '2': { name: 'Windows 11 Pro (Original)', fallback: 'Windows 11 Pro', iso: 'https://pub-6dbb0a827a924e12aecd6e56406c953b.r2.dev/Windows11Pro.iso' },
  '3': { name: 'Tiny10 23H2 x64 (Ringan - Win10)', fallback: 'Windows 10 Pro', iso: 'https://archive.org/download/tiny-10-23-h2-x64/tiny10%2023h2%20x64.iso' },
  '4': { name: 'Tiny11 24H2 x64 (Ringan - Win11)', fallback: 'Windows 11 Pro', iso: 'https://archive.org/download/tiny-11-23-h2-x64/tiny11%2023h2%20x64.iso' },
  '5': { name: 'Windows Server 2022', fallback: 'Windows Server 2022 SERVERDATACENTER', iso: 'https://pub-6dbb0a827a924e12aecd6e56406c953b.r2.dev/WindowsServer2022.iso' },
  '6': { name: 'Windows Server 2025 Datacenter', fallback: 'Windows Server 2025 SERVERDATACENTER', iso: 'https://pub-6dbb0a827a924e12aecd6e56406c953b.r2.dev/WindowsServer2025.iso' },
  '7': { name: 'Custom Windows ISO', fallback: 'Windows 10 Pro', iso: '' }
};

module.exports = async function handler(req, res) {
  // Set CORS headers
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'POST, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type');

  if (req.method === 'OPTIONS') {
    return res.status(200).end();
  }

  if (req.method !== 'POST') {
    return res.status(405).json({ success: false, message: 'Method Not Allowed' });
  }

  const {
    ip,
    sshPort = 22,
    sshUser = 'root',
    sshPassword,
    sshKey,
    os = '1',
    customIso = '',
    rdpUser = 'Ryudev',
    rdpPassword = 'Ryudevpro',
    rdpPort = 3389,
    enableGpu = true
  } = req.body || {};

  if (!ip || (!sshPassword && !sshKey)) {
    return res.status(400).json({ success: false, message: 'IP VPS dan Kredensial SSH (Password atau Private Key .pem) wajib diisi!' });
  }

  const osData = OS_MAP[os] || OS_MAP['1'];
  const targetIso = customIso || osData.iso;
  const targetFallback = osData.fallback;
  const gpuActive = enableGpu === true || enableGpu === 'true' || enableGpu === 1 || enableGpu === '1' || enableGpu === undefined;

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

  // Background script to deploy on remote VPS
  const runnerScript = `#!/usr/bin/env bash
export DEBIAN_FRONTEND=noninteractive
LOG_FILE="/var/log/rdp_install.log"
exec 1>> "$LOG_FILE"
exec 2>&1

echo "====================================="
echo "WINDOWS AUTO INSTALLER v8.2"
echo "====================================="
echo "OS dipilih : ${osData.name}"
echo "Username   : ${rdpUser}"
echo "Password   : ${rdpPassword}"
echo "RDP Port   : ${rdpPort}"
echo "SSH Port   : ${sshPort}"
echo "IP VPS     : ${ip}"
echo "Auto GPU   : ${gpuActive ? 'Aktif (Mesa3D LLVMpipe)' : 'Nonaktif'}"
echo "====================================="
echo "WARNING: Semua data di VPS akan TERHAPUS!"
echo "[*] Menginstall dependencies..."
echo "📦 Installing dependencies..."

if command -v apt-get >/dev/null 2>&1; then
  apt-get update -y >/dev/null 2>&1
  apt-get install -y curl wget extlinux mtools syslinux syslinux-common >/dev/null 2>&1
elif command -v dnf >/dev/null 2>&1; then
  dnf install -y curl wget syslinux mtools >/dev/null 2>&1
elif command -v yum >/dev/null 2>&1; then
  yum install -y curl wget syslinux mtools >/dev/null 2>&1
fi

echo "[✓] Dependencies selesai"
echo "[*] Mendownload script reinstall..."
echo "⬇️ Downloading reinstall script..."
curl -sSL -O https://raw.githubusercontent.com/bin456789/reinstall/main/reinstall.sh || wget -qO reinstall.sh https://raw.githubusercontent.com/bin456789/reinstall/main/reinstall.sh
chmod +x reinstall.sh
echo "[✓] reinstall.sh berhasil didownload"
${gpuPatchSnippet}
DISK_DEV=\$(lsblk -dn -o NAME,TYPE | grep -E 'disk' | head -n1 | awk '{print \$1}')
echo "[*] Disk terdeteksi: /dev/\$DISK_DEV"
echo "[*] Menjalankan instalasi Windows..."
echo "🚀 Running Windows installer..."

USE_ISO=false
if [ -n "${targetIso}" ]; then
  HTTP_CODE=\$(curl -sIL -o /dev/null -w "%{http_code}" "${targetIso}" || echo "000")
  if [ "\$HTTP_CODE" = "200" ] || [ "\$HTTP_CODE" = "206" ] || [ "\$HTTP_CODE" = "302" ]; then
    USE_ISO=true
  fi
fi

if [ "\$USE_ISO" = "true" ]; then
  bash reinstall.sh windows \
    --iso="${targetIso}" \
    --image-name="${targetFallback}" \
    --username="${rdpUser}" \
    --password="${rdpPassword}" \
    --rdp-port="${rdpPort}" \
    --allow-ping
else
  bash reinstall.sh windows \
    --image-name="${targetFallback}" \
    --lang=en-us \
    --username="${rdpUser}" \
    --password="${rdpPassword}" \
    --rdp-port="${rdpPort}" \
    --allow-ping
fi

echo "====================================="
echo "Install selesai! VPS akan reboot..."
echo "Tunggu 15-30 menit lalu akses RDP ke: ${ip}:${rdpPort}"
echo "====================================="
echo "🔄 VPS reboot — tunggu 15–30 menit sebelum RDP..."
sleep 3
reboot
`;

  const conn = new Client();

  // Promise with 7-second timeout for Vercel
  const executePromise = new Promise((resolve, reject) => {
    const timeout = setTimeout(() => {
      conn.end();
      reject(new Error('Koneksi SSH Timeout (Pastikan IP dan Port SSH benar & tidak diblokir firewall)'));
    }, 7000);

    conn.on('ready', () => {
      // Create script and trigger in detached background nohup
      const encodedScript = Buffer.from(runnerScript).toString('base64');
      const startCmd = `echo "${encodedScript}" | base64 -d > /root/run_rdp.sh && chmod +x /root/run_rdp.sh && > /var/log/rdp_install.log && (nohup /bin/bash /root/run_rdp.sh < /dev/null > /dev/null 2>&1 &) && echo "LAUNCHED"`;

      conn.exec(startCmd, (err, stream) => {
        if (err) {
          clearTimeout(timeout);
          conn.end();
          return reject(err);
        }

        let output = '';
        stream.on('data', (d) => { output += d.toString(); });
        stream.on('close', () => {
          clearTimeout(timeout);
          conn.end();
          resolve(output);
        });
      });
    });

    conn.on('error', (err) => {
      clearTimeout(timeout);
      conn.end();
      reject(err);
    });

    const sshConfig = {
      host: ip.trim(),
      port: Number(sshPort) || 22,
      username: (sshUser || 'root').trim(),
      readyTimeout: 6000,
      tryKeyboard: true
    };

    if (sshKey && sshKey.trim()) {
      sshConfig.privateKey = sshKey.trim();
    } else {
      sshConfig.password = sshPassword;
    }

    conn.connect(sshConfig);
  });

  try {
    await executePromise;
    return res.status(200).json({
      success: true,
      message: 'Instalasi Windows berhasil dimulai di latar belakang VPS!',
      data: {
        ip: ip.trim(),
        sshPort: Number(sshPort) || 22,
        sshUser: (sshUser || 'root').trim(),
        osName: osData.name,
        rdpUser,
        rdpPassword,
        rdpPort: Number(rdpPort) || 3389,
        enableGpu: gpuActive,
        startedAt: Date.now()
      }
    });
  } catch (err) {
    return res.status(500).json({
      success: false,
      message: 'Gagal terhubung ke VPS: ' + (err.message || 'Unknown SSH Error')
    });
  }
};
