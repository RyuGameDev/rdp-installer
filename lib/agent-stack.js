const { isEnabled } = require('./windows-policy');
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

function tunnelSettings(body) {
  const hostname = String(body.tunnelHostname || '').trim().toLowerCase();
  if (hostname.length > 253 || !/^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(hostname)) {
    throw new Error('Isi hostname publik tunnel, misalnya hermes.domainmu.com.');
  }
  const creds = body.tunnelCredentials;
  if (!creds || typeof creds.TunnelID !== 'string' || !tunnelId.test(creds.TunnelID) || typeof creds.AccountTag !== 'string' || !/^[a-f0-9]{32}$/i.test(creds.AccountTag) ||
      typeof creds.TunnelSecret !== 'string' || creds.TunnelSecret.length > 4096 || Buffer.from(creds.TunnelSecret,'base64').length < 32 ||
      Buffer.from(creds.TunnelSecret,'base64').toString('base64') !== creds.TunnelSecret) {
    throw new Error('Unggah file JSON kredensial named tunnel dari Cloudflare.');
  }
  return {hostname, credentials:{AccountTag:String(creds.AccountTag), TunnelID:String(creds.TunnelID), TunnelSecret:creds.TunnelSecret}};
}

function normalizeAgentStack(body) {
  if (!isEnabled(body.enableAgentStack)) return {enableAgentStack:false, agentStack:null};
  if (body.routerBackup || isEnabled(body.hermesTelegramEnabled) || body.hermesTelegramToken) {
    throw new Error('Form sudah diperbarui untuk Hermes WebUI. Muat ulang halaman installer.');
  }
  const access = body.webuiAccess || 'direct';
  const port = Number(body.webuiPort ?? 8787);
  if (!['direct','tunnel'].includes(access) || !validPort(port) ||
      port === body.rdpPort || (body.enableSsh && port === body.windowsSshPort)) {
    throw new Error('Pilih akses dashboard dan port 1–65535 yang berbeda dari port RDP dan SSH Windows.');
  }
  const tunnel = access === 'tunnel' ? tunnelSettings(body) : null;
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
  return {enableAgentStack:true, agentStack:{access, port, tunnel, backup, inline}};
}

function buildAgentStackPatchSnippet(options) {
  if (!options.enableAgentStack) return '';
  const {access,port,tunnel,backup,inline} = options.agentStack;
  const config = JSON.stringify({access,port,tunnel,ip:options.ip,rdpUser:options.rdpUser,rdpPassword:options.rdpPassword,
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
