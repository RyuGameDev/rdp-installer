const { isEnabled } = require('./windows-policy');
const { isIP } = require('node:net');
const { validPort } = require('./rdp-ready');
const { readStartupAsset, buildStartupPatchSnippet } = require('./windows-startup');

const CHUNK_BYTES = 2 * 1024 * 1024;
const MAX_BACKUP_BYTES = 64 * 1024 * 1024;
const tunnelId = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;

function uploadRef(ref) {
  if (!ref || !/^[a-f0-9]{32}$/.test(ref.id) || !/^[a-f0-9]{64}$/.test(ref.sha256) ||
      !Number.isSafeInteger(ref.size) || ref.size < 1 || ref.size > MAX_BACKUP_BYTES ||
      typeof ref.id !== 'string' || typeof ref.sha256 !== 'string') throw new Error('Referensi upload Hermes tidak valid.');
  return {id:ref.id, size:ref.size, sha256:ref.sha256};
}

function tunnelSettings(domain, creds) {
  const hostname = String(domain || '').trim().toLowerCase();
  if (hostname.length > 253 || !/^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(hostname)) {
    throw new Error('Isi hostname publik tunnel, misalnya hermes.domainmu.com.');
  }
  if (!creds || typeof creds.TunnelID !== 'string' || !tunnelId.test(creds.TunnelID) || typeof creds.AccountTag !== 'string' || !/^[a-f0-9]{32}$/i.test(creds.AccountTag) ||
      typeof creds.TunnelSecret !== 'string' || creds.TunnelSecret.length > 4096 || Buffer.from(creds.TunnelSecret,'base64').length < 32 ||
      Buffer.from(creds.TunnelSecret,'base64').toString('base64') !== creds.TunnelSecret) {
    throw new Error('Gunakan JSON kredensial named tunnel Cloudflare yang valid.');
  }
  return {hostname, credentials:{AccountTag:creds.AccountTag.toLowerCase(), TunnelID:creds.TunnelID.toLowerCase(), TunnelSecret:creds.TunnelSecret}};
}

function application(access, port, hostname, credentials, install) {
  if (!['direct','tunnel'].includes(access) || !validPort(port) ||
      port === install.rdpPort || (install.enableSsh && port === install.windowsSshPort)) {
    throw new Error('Pilih akses aplikasi dan port 1–65535 yang berbeda dari port RDP dan SSH Windows.');
  }
  return {access, port, tunnel:access === 'tunnel' ? tunnelSettings(hostname, credentials) : null};
}

function normalizeAgentStack(body, clientIp) {
  if (!isEnabled(body.enableAgentStack)) return {enableAgentStack:false, agentStack:null};
  if (body.routerBackup || isEnabled(body.hermesTelegramEnabled) || body.hermesTelegramToken) {
    throw new Error('Form sudah diperbarui untuk Hermes WebUI. Muat ulang halaman installer.');
  }
  const isUpCloud = body.vpsProvider === 'upcloud';
  if (isUpCloud) {
    if (body.webuiAccess === 'tunnel' || body.dashboardAccess === 'tunnel') {
      throw new Error('Firewall UpCloud Free Trial memblokir outbound port 7844 (Cloudflare Tunnel). Gunakan Direct IP VPS + Port (HTTPS).');
    }
  }
  const defaultWebuiPort = isUpCloud ? 443 : 8787;
  const defaultDashboardPort = isUpCloud ? 443 : 9119;
  const bothTunneled = body.webuiAccess === 'tunnel' && body.dashboardAccess === 'tunnel';
  const webui = application(body.webuiAccess ?? 'direct', Number(body.webuiPort ?? defaultWebuiPort), body.tunnelHostname,
    body.tunnelCredentials ?? (bothTunneled ? body.dashboardTunnelCredentials : null), body);
  // Older clients only requested WebUI. Enable the native dashboard when the client supplies its access choice.
  const dashboard = body.dashboardAccess === undefined ? null : application(body.dashboardAccess, Number(body.dashboardPort ?? defaultDashboardPort),
    body.dashboardTunnelHostname, body.dashboardTunnelCredentials ?? (bothTunneled ? body.tunnelCredentials : null), body);
  if (isUpCloud && dashboard && dashboard.access === 'direct' && webui.access === 'direct' && dashboard.port === 443 && webui.port === 443) {
    dashboard.hostname = String(body.dashboardHostname || `dash.${body.ip}.nip.io`).trim().toLowerCase();
    webui.hostname = String(body.webuiHostname || `chat.${body.ip}.nip.io`).trim().toLowerCase();
    if (dashboard.hostname === webui.hostname) {
      throw new Error('Gunakan hostname/subdomain berbeda untuk Dashboard dan WebUI pada UpCloud port 443.');
    }
  } else {
    if (dashboard && dashboard.port === webui.port) throw new Error('Gunakan dua port berbeda untuk Hermes Dashboard dan Hermes WebUI.');
  }
  if (bothTunneled) {
    if (dashboard.tunnel.hostname === webui.tunnel.hostname) throw new Error('Gunakan hostname berbeda untuk setiap aplikasi.');
    const first = dashboard.tunnel.credentials;
    const second = webui.tunnel.credentials;
    if (first.TunnelID === second.TunnelID && (first.AccountTag !== second.AccountTag || first.TunnelSecret !== second.TunnelSecret)) {
      throw new Error('Kedua file untuk TunnelID yang sama harus berisi kredensial yang sama.');
    }
  }
  if (dashboard) {
    const address = String(body.dashboardAdminIp || clientIp || '').trim().replace(/^::ffff:(?=\d+\.)/i,'');
    const family = isIP(address);
    if (!family || address.includes('%')) throw new Error('Isi satu alamat IPv4 atau IPv6 admin untuk akses Hermes Dashboard.');
    if (dashboard.access === 'direct' && family !== 4) throw new Error('Untuk Dashboard lewat IPv4 VPS, isi IPv4 publik koneksi admin atau pilih Cloudflare Tunnel.');
    dashboard.adminIp = address;
  }
  const backup = body.hermesUpload ? uploadRef(body.hermesUpload) : null;
  // Compatibility for existing clients submitting a small native ZIP in a single request.
  let inline = null;
  if (body.hermesBackup) {
    const file = body.hermesBackup;
    if (backup || typeof file.name !== 'string' || !file.name.toLowerCase().endsWith('.zip') ||
        typeof file.base64 !== 'string' || file.base64.length > 1398104) throw new Error('Gunakan upload bertahap untuk ZIP Hermes ini.');
    const bytes = Buffer.from(file.base64,'base64');
    if (bytes.length < 22 || bytes.length > 1048576 || bytes.toString('base64') !== file.base64 ||
        bytes.readUInt32LE(0) !== 0x04034b50) throw new Error('File backup Hermes harus berupa ZIP yang valid.');
    inline = file.base64;
  }
  return {enableAgentStack:true, agentStack:{...webui, dashboard, backup, inline}};
}

function buildAgentStackPatchSnippet(options) {
  if (!options.enableAgentStack) return '';
  const {access,port,tunnel,dashboard,backup,inline,hostname} = options.agentStack;
  const config = JSON.stringify({access,port,tunnel,dashboard,hostname,ip:options.ip,rdpUser:options.rdpUser,rdpPassword:options.rdpPassword,
    hasBackup:Boolean(backup || inline)}).replace(/[\u007f-\uffff]/g,c=>'\\u'+c.charCodeAt(0).toString(16).padStart(4,'0'));
  let payload = readStartupAsset('configure_agent_stack.ps1').replace(
    '$AgentStackConfiguration = $null # RDP_AGENT_STACK_CONFIGURATION',
    () => "$AgentStackConfiguration = @'\n" + config + "\n'@ | ConvertFrom-Json"
  );
  const profileTool = readStartupAsset('hermes_profile.py');
  payload = payload.replace('# RDP_PROFILE_PYTHON', () => profileTool.trimEnd());
  payload = payload.replace('# RDP_TLS_PYTHON', () => readStartupAsset('hermes_tls.py').trimEnd());
  let preflight = '';
  if (backup || inline) {
    preflight = '\nRDP_PROFILE_TMP=$(mktemp -d) || exit 1\n' +
      "cat <<'EOF_HERMES_PROFILE' > \"$RDP_PROFILE_TMP/prepare.py\"\n" + profileTool + '\nEOF_HERMES_PROFILE\n';
    if (backup) {
      const directory = '/root/.rdp-hermes-' + backup.id;
      preflight += 'python3 "$RDP_PROFILE_TMP/prepare.py" join ' + directory + ' ' + backup.size + ' ' + backup.sha256 + '\n' +
        'RDP_PROFILE_ZIP=' + directory + '/profile.zip\n';
    } else {
      preflight += "base64 -d <<'EOF_HERMES_ZIP' > \"$RDP_PROFILE_TMP/input.zip\"\n" + inline + '\nEOF_HERMES_ZIP\n' +
        'RDP_PROFILE_ZIP="$RDP_PROFILE_TMP/profile.zip"\npython3 "$RDP_PROFILE_TMP/prepare.py" prepare "$RDP_PROFILE_TMP/input.zip" "$RDP_PROFILE_ZIP"\n';
    }
  }
  return preflight + buildStartupPatchSnippet('agent-stack', payload, backup || inline ? '"$RDP_PROFILE_ZIP"' : '');
}

module.exports = {CHUNK_BYTES, MAX_BACKUP_BYTES, uploadRef, normalizeAgentStack, buildAgentStackPatchSnippet};
