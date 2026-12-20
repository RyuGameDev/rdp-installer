const { isEnabled } = require('./windows-policy');
const { isPublicIpv4, validPort } = require('./rdp-ready');
const { normalizeAgentStack } = require('./agent-stack');
const { normalize: normalizeDeveloperTools } = require('../public/developer-tools');

function shellQuote(value) {
  return "'" + String(value).replaceAll("'", "'\\''") + "'";
}

function normalizeInstall(body = {}, clientIp = '') {
  const vpsProvider = ['upcloud', 'standard'].includes(String(body.vpsProvider || '').toLowerCase())
    ? String(body.vpsProvider).toLowerCase()
    : 'standard';
  const result = {
    ...body,
    vpsProvider,
    ip: String(body.ip || '').trim(),
    sshUser: String(body.sshUser || 'root').trim(),
    sshPort: body.sshPort === undefined ? 22 : Number(body.sshPort),
    rdpUser: String(body.rdpUser || 'Ryudev').trim(),
    rdpPassword: body.rdpPassword === undefined ? 'ryudev' : String(body.rdpPassword),
    rdpPort: body.rdpPort === undefined ? 3389 : Number(body.rdpPort),
    windowsSshPort: body.windowsSshPort === undefined ? 22 : Number(body.windowsSshPort),
    enableGpu: body.enableGpu === undefined ? true : isEnabled(body.enableGpu),
    developerTools: normalizeDeveloperTools(body.developerTools),
    disableWindowsUpdate: body.disableWindowsUpdate === undefined ? true : isEnabled(body.disableWindowsUpdate),
    disableCrashReboot: isEnabled(body.disableCrashReboot),
    disableAccountLockout: body.disableAccountLockout === true,
    autoApproveAdminPrompts: body.autoApproveAdminPrompts === true,
    enableSsh: body.enableSsh === undefined ? true : isEnabled(body.enableSsh),
    customIso: String(body.customIso || '').trim()
  };
  if (!isPublicIpv4(result.ip) || !validPort(result.sshPort) || !validPort(result.rdpPort) ||
      !validPort(result.windowsSshPort) || (result.enableSsh && result.windowsSshPort === result.rdpPort)) {
    throw new Error('Gunakan IPv4 publik dan port 1–65535. Port SSH Windows harus berbeda dari RDP.');
  }
  if (!body.sshPassword && !body.sshKey) throw new Error('Kredensial SSH VPS wajib diisi.');
  if (!/^[A-Za-z0-9_][A-Za-z0-9_.-]{0,19}$/.test(result.rdpUser) || result.rdpUser.endsWith('.')) {
    throw new Error('Username Windows: 1–20 huruf, angka, titik, garis bawah, atau tanda minus.');
  }
  if (result.rdpPassword.length < 6 || result.rdpPassword.length > 127 || /[\x00-\x1f\x7f]/.test(result.rdpPassword)) {
    throw new Error('Password RDP harus 6–127 karakter tanpa karakter kontrol.');
  }
  if (result.customIso) {
    let url;
    try { url = new URL(result.customIso); } catch { throw new Error('Alamat ISO tidak valid.'); }
    if (!['http:', 'https:'].includes(url.protocol) || /[\x00-\x1f]/.test(result.customIso)) throw new Error('Alamat ISO tidak valid.');
  }
  const stack = normalizeAgentStack(result, clientIp);
  // Keep raw uploads and new integration secrets out of job/session metadata.
  for (const key of ['hermesBackup','hermesUpload','tunnelCredentials','dashboardTunnelCredentials','routerBackup','hermesTelegramEnabled','hermesTelegramToken','hermesTelegramUsers','hermesModel','hermesApiKey']) delete result[key];
  return { ...result, ...stack };
}

module.exports = { shellQuote, normalizeInstall };
