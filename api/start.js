const { isEnabled, buildWindowsPolicyPatchSnippet } = require('../lib/windows-policy');
const { buildGpuPatchSnippet } = require('../lib/gpu-setup');
const { buildDeveloperToolsPatchSnippet } = require('../lib/developer-tools');
const { Client } = require('ssh2');
const { normalizeInstall, shellQuote } = require('../lib/install-options');
const { createNotification } = require('../lib/notifications');
const { buildWindowsAccessPatchSnippet } = require('../lib/windows-access');
const { buildAgentStackPatchSnippet } = require('../lib/agent-stack');
const { readStartupAsset, buildStartupPatchSnippet } = require('../lib/windows-startup');
const { normalizeWindowsProductKey } = require('../public/windows-product-key');
const { createIsoReport } = require('../lib/iso-events');

const OS_MAP = {
  '1': { name: 'Windows 10 Pro', fallback: 'Windows 10 Pro', preset: '1' },
  '2': { name: 'Windows 11 Pro (Original)', fallback: 'Windows 11 Pro', preset: '2' },
  '3': { name: 'Tiny10 23H2 x64 (Ringan - Win10)', fallback: 'Windows 10 Pro', iso: 'https://archive.org/download/tiny-10-23-h2-x64/tiny10%2023h2%20x64.iso' },
  '4': { name: 'Tiny11 24H2 x64 (Ringan - Win11)', fallback: 'Windows 11 Pro', iso: 'https://archive.org/download/tiny-11-23-h2-x64/tiny11%2023h2%20x64.iso' },
  '5': { name: 'Windows Server 2022', fallback: 'Windows Server 2022 SERVERDATACENTER', iso: 'https://software-static.download.prss.microsoft.com/sg/download/888969d5-f34g-4e03-ac9d-1f9786c66749/SERVER_EVAL_x64FRE_en-us.iso' },
  '6': { name: 'Windows Server 2025 Datacenter', fallback: 'Windows Server 2025 SERVERDATACENTER', iso: 'https://software-static.download.prss.microsoft.com/dbazure/998969d5-f34g-4e03-ac9d-1f9786c66749/26100.32230.260111-0550.lt_release_svc_refresh_SERVER_EVAL_x64FRE_en-us.iso' },
  '7': { name: 'Custom Windows ISO', fallback: 'Windows 10 Pro', iso: '' }
};

module.exports = async function handler(req, res) {
  res.setHeader('Cache-Control', 'no-store');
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

  let options, notification, osData, productKey;
  try {
    const clientIp = process.env.VERCEL === '1' ? req.headers?.['x-forwarded-for'] : req.socket?.remoteAddress;
    // Never pass the key to the job, notifications, or unrelated startup payloads.
    const { windowsProductKey, ...input } = req.body || {};
    options = normalizeInstall(input, clientIp);
    productKey = normalizeWindowsProductKey(windowsProductKey, options.os, options.customIso);
    osData = OS_MAP[options.os || '1'] || OS_MAP['1'];
    notification = createNotification({ ...options, osName: osData.name });
  } catch (err) {
    return res.status(400).json({ success: false, message: err.message });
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
    rdpPassword = 'ryudev',
    rdpPort = 3389,
    enableGpu = true,
    disableWindowsUpdate = true,
    disableCrashReboot = false,
    enableSsh = true,
    windowsSshPort = 22
  } = options;

  if (!ip || (!sshPassword && !sshKey)) {
    return res.status(400).json({ success: false, message: 'IP VPS dan Kredensial SSH (Password atau Private Key .pem) wajib diisi!' });
  }

  const preset = !customIso && osData.preset;
  const report = preset && createIsoReport(process.env);
  const targetIso = customIso || osData.iso || '';
  const targetFallback = osData.fallback;
  const gpuActive = enableGpu === true || enableGpu === 'true' || enableGpu === 1 || enableGpu === '1' || enableGpu === undefined;

  const gpuPatchSnippet = gpuActive ? buildGpuPatchSnippet() : '';
  const updateDisabled = isEnabled(disableWindowsUpdate);
  const crashRebootDisabled = isEnabled(disableCrashReboot);
  const policyPatchSnippet = buildWindowsPolicyPatchSnippet({
    disableWindowsUpdate: updateDisabled, disableCrashReboot: crashRebootDisabled,
    disableAccountLockout: options.disableAccountLockout,
    autoApproveAdminPrompts: options.autoApproveAdminPrompts
  });
  const accessPatchSnippet = buildWindowsAccessPatchSnippet({ ...options, ...notification });
  const agentPatchSnippet = buildAgentStackPatchSnippet(options);
  const activationPatchSnippet = productKey
    ? buildStartupPatchSnippet('windows-activation', readStartupAsset('activate_windows_pro.ps1'), '"$RDP_INSTALLER_BOOT_DIR/windows-pro.key"')
    : '';

  // Background script to deploy on remote VPS
  const runnerScript = `#!/usr/bin/env bash
set -eu
trap 'echo "[RDP_INSTALL_FAILED]"' ERR
umask 077
RDP_INSTALLER_BOOT_DIR=$(mktemp -d /tmp/rdp-boot.XXXXXXXX)
export RDP_INSTALLER_BOOT_DIR
trap 'rm -rf -- "$RDP_INSTALLER_BOOT_DIR"' EXIT
${productKey ? 'cat > "$RDP_INSTALLER_BOOT_DIR/windows-pro.key"\nexec < /dev/null' : ''}
export DEBIAN_FRONTEND=noninteractive
LOG_FILE="/var/log/rdp_install.log"
exec 1>> "$LOG_FILE"
exec 2>&1

echo "====================================="
echo "WINDOWS AUTO INSTALLER v8.2"
echo "====================================="
echo "OS dipilih : ${osData.name}"
echo "Provider   : ${options.vpsProvider === 'upcloud' ? 'UpCloud (Khusus Free Trial)' : 'Standard VPS (Umum)'}"
echo "RDP Port   : ${rdpPort}"
echo "SSH Port   : ${sshPort}"
echo "IP VPS     : ${ip}"
echo "Auto GPU   : ${gpuActive ? 'Aktif (Chrome ANGLE/WARP)' : 'Nonaktif'}"
echo "====================================="
echo "Update otomatis : ${updateDisabled ? 'Dinonaktifkan' : 'Bawaan Windows'}"
echo "Restart crash   : ${crashRebootDisabled ? 'Dinonaktifkan' : 'Bawaan Windows'}"
echo "WARNING: Semua data di VPS akan TERHAPUS!"
echo "[*] Menginstall dependencies..."
echo "📦 Installing dependencies..."

if command -v apt-get >/dev/null 2>&1; then
  apt-get update -y >/dev/null 2>&1
  apt-get install -y curl wget extlinux mtools syslinux syslinux-common ${options.agentStack?.backup || options.agentStack?.inline ? 'python3' : ''} >/dev/null 2>&1
elif command -v dnf >/dev/null 2>&1; then
  dnf install -y curl wget syslinux mtools ${options.agentStack?.backup || options.agentStack?.inline ? 'python3' : ''} >/dev/null 2>&1
elif command -v yum >/dev/null 2>&1; then
  yum install -y curl wget syslinux mtools ${options.agentStack?.backup || options.agentStack?.inline ? 'python3' : ''} >/dev/null 2>&1
fi

echo "[✓] Dependencies selesai"
echo "[*] Mendownload script reinstall..."
echo "⬇️ Downloading reinstall script..."
cat > "$RDP_INSTALLER_BOOT_DIR/linode_disk.sh" <<'RDP_DISK_HELPER'
${readStartupAsset('linode_disk.sh')}
RDP_DISK_HELPER
cat > "$RDP_INSTALLER_BOOT_DIR/prepare_reinstall.sh" <<'RDP_PREPARE_REINSTALL'
${readStartupAsset('prepare_reinstall.sh')}
RDP_PREPARE_REINSTALL
sh "$RDP_INSTALLER_BOOT_DIR/prepare_reinstall.sh" "$RDP_INSTALLER_BOOT_DIR/linode_disk.sh"
echo "[✓] reinstall.sh berhasil didownload"
${preset ? `cat > "$RDP_INSTALLER_BOOT_DIR/windows_iso.sh" <<'RDP_ISO_HELPER'
${readStartupAsset('windows_iso.sh')}
RDP_ISO_HELPER
${report ? `printf '%s\\n' ${shellQuote(report.url + ' ' + report.key)} > "$RDP_INSTALLER_BOOT_DIR/iso-report"` : ''}
. "$RDP_INSTALLER_BOOT_DIR/windows_iso.sh"
rdp_prepare_iso ${preset}` : ''}
${policyPatchSnippet}
${accessPatchSnippet}
${buildDeveloperToolsPatchSnippet(options)}
${agentPatchSnippet}
${activationPatchSnippet}
${gpuPatchSnippet}
echo "[*] Menjalankan instalasi Windows..."
echo "🚀 Running Windows installer..."

${preset ? 'SELECTED_ISO="$RDP_ISO_URL"' : `SELECTED_ISO=${shellQuote(targetIso)}
if [ -n "$SELECTED_ISO" ]; then
  HTTP_CODE=$(curl -sIL -o /dev/null -w "%{http_code}" "$SELECTED_ISO" || echo "000")
  case "$HTTP_CODE" in 200|206|302) ;; *) SELECTED_ISO='' ;; esac
fi`}

if [ -n "$SELECTED_ISO" ]; then
  bash reinstall.sh windows \
    --iso="$SELECTED_ISO" \
    --image-name=${shellQuote(targetFallback)} \
    --username=${shellQuote(rdpUser)} \
    --password=${shellQuote(rdpPassword)} \
    --rdp-port=${shellQuote(rdpPort)} \
    --allow-ping
else
  bash reinstall.sh windows \
    --image-name=${shellQuote(targetFallback)} \
    --lang=en-us \
    --username=${shellQuote(rdpUser)} \
    --password=${shellQuote(rdpPassword)} \
    --rdp-port=${shellQuote(rdpPort)} \
    --allow-ping
fi

echo "====================================="
echo "Install selesai! VPS akan reboot..."
echo "Tunggu 15-30 menit lalu akses RDP ke: ${ip}:${rdpPort}"
echo "====================================="
echo "🔄 VPS reboot — tunggu 15–30 menit sebelum RDP..."
sleep 3
echo '[RDP_REBOOTING]'
reboot
`;

  const conn = new Client();

  // Allow the bounded configuration uploads to finish before launching.
  const executePromise = new Promise((resolve, reject) => {
    const timeout = setTimeout(() => {
      conn.end();
      reject(new Error('Koneksi SSH Timeout (Pastikan IP dan Port SSH benar & tidak diblokir firewall)'));
    }, 25000);

    conn.on('ready', () => {
      // Create script and trigger in detached background nohup
      // Stream via stdin: uploads must not exceed the SSH exec/OS argument limit.
      const length = Buffer.byteLength(runnerScript, 'utf8');
      // Split the optional first line off the SSH stream. No key in argv or run_rdp.sh.
      const readKey = productKey ? 'IFS= read -r pro_key; ' : '';
      const launch = productKey ? 'printf "%s" "$pro_key" | nohup /bin/bash /root/run_rdp.sh' : 'nohup /bin/bash /root/run_rdp.sh < /dev/null';
      const startCmd = `set -e; umask 077; ${readKey}tmp=$(mktemp /root/.rdp-runner.XXXXXX); trap 'rm -f "$tmp"' EXIT; cat > "$tmp"; test "$(wc -c < "$tmp")" -eq ${length}; chmod 700 "$tmp"; mv -f "$tmp" /root/run_rdp.sh; > /var/log/rdp_install.log; (${launch} > /dev/null 2>&1 &); echo "LAUNCHED"`;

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
          if (output.includes('LAUNCHED')) resolve(output);
          else reject(new Error('Peluncuran installer gagal.'));
        });
        stream.end(productKey ? productKey + '\n' + runnerScript : runnerScript);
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
        ...(report ? { isoReportId: report.id } : {}),
        rdpPort: Number(rdpPort) || 3389,
        enableGpu: gpuActive,
        developerTools: options.developerTools,
        disableWindowsUpdate: updateDisabled,
        disableCrashReboot: crashRebootDisabled,
        disableAccountLockout: options.disableAccountLockout,
        autoApproveAdminPrompts: options.autoApproveAdminPrompts,
        enableSsh,
        windowsSshPort,
        enableAgentStack: options.enableAgentStack,
        startedAt: Date.now()
      }
    });
  } catch (err) {
    return res.status(500).json({
      success: false,
      message: 'Gagal menjalankan installer. Periksa IP, port, dan kredensial SSH VPS.'
    });
  }
};
