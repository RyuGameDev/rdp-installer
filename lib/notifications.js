const crypto = require('node:crypto');

function notificationSettings(env = process.env) {
  const botToken = (env.TELEGRAM_BOT_TOKEN || '').trim();
  const chatId = (env.TELEGRAM_CHAT_ID || '').trim();
  if (!botToken && !chatId) return null;
  if (!/^\d+:[A-Za-z0-9_-]{20,}$/.test(botToken) || !/^-?\d+$/.test(chatId)) {
    throw new Error('Konfigurasi notifikasi server belum lengkap.');
  }
  const base = env.PUBLIC_BASE_URL || (env.VERCEL_PROJECT_PRODUCTION_URL
    ? `https://${env.VERCEL_PROJECT_PRODUCTION_URL}`
    : env.VERCEL_URL ? `https://${env.VERCEL_URL}` : '');
  let url;
  try { url = new URL(base); } catch { throw new Error('PUBLIC_BASE_URL server belum diatur.'); }
  if (url.protocol !== 'https:' || url.username || url.password) {
    throw new Error('PUBLIC_BASE_URL harus menggunakan HTTPS.');
  }
  return { botToken, chatId, callbackUrl: new URL('/api/notify-ready', url.origin).href };
}

function ticketKey(settings) {
  return crypto.createHash('sha256').update('rdp-ready-notification:v1:' + settings.botToken).digest();
}

function createNotification(options, env = process.env) {
  const settings = notificationSettings(env);
  if (!settings) return { notifyUrl: '', notifyTicket: '' };
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-256-gcm', ticketKey(settings), iv);
  const job = {
    id: crypto.randomUUID(), expires: Date.now() + 7 * 86400000,
    ip: options.ip, rdpPort: options.rdpPort, rdpUser: options.rdpUser,
    rdpPassword: options.rdpPassword, enableSsh: options.enableSsh,
    windowsSshPort: options.windowsSshPort,
    osName: options.osName || '',
    ...(options.vpsProvider && options.vpsProvider !== 'standard' ? { vpsProvider: options.vpsProvider } : {}),
    ...(options.enableAgentStack ? {
      enableAgentStack: true,
      webuiPort: options.agentStack?.port || 8787,
      webuiAccess: options.agentStack?.access || 'direct',
      webuiHostname: options.agentStack?.tunnel?.hostname || options.agentStack?.hostname || '',
      dashboardHostname: options.agentStack?.dashboard?.tunnel?.hostname || options.agentStack?.dashboard?.hostname || ''
    } : {})
  };
  const encrypted = Buffer.concat([cipher.update(JSON.stringify(job), 'utf8'), cipher.final()]);
  return { notifyUrl: settings.callbackUrl, notifyTicket: Buffer.concat([iv, cipher.getAuthTag(), encrypted]).toString('base64url') };
}

function readNotificationTicket(ticket, settings) {
  if (typeof ticket !== 'string' || ticket.length > 8192 || !/^[\w-]+$/.test(ticket)) throw new Error('Invalid ticket');
  const data = Buffer.from(ticket, 'base64url');
  if (data.length < 29) throw new Error('Invalid ticket');
  const decipher = crypto.createDecipheriv('aes-256-gcm', ticketKey(settings), data.subarray(0, 12));
  decipher.setAuthTag(data.subarray(12, 28));
  const job = JSON.parse(Buffer.concat([decipher.update(data.subarray(28)), decipher.final()]).toString('utf8'));
  if (!Number.isFinite(job.expires) || job.expires < Date.now()) throw new Error('Expired ticket');
  return job;
}

function sanitizeSpec(val) {
  if (typeof val !== 'string') return '';
  return val.replace(/[^\w\s.,:()/-]/g, '').trim().slice(0, 50);
}

async function sendReadyNotification(job, settings, sshReady, specs = null) {
  const lines = ['RDP siap di:'];
  if (job.vpsProvider === 'upcloud') lines.push('Provider: UpCloud (Khusus Free Trial)');
  if (job.osName) lines.push(`OS: ${job.osName}`);
  if (specs && typeof specs === 'object') {
    const parts = [];
    const cpu = sanitizeSpec(specs.cpu);
    const ram = sanitizeSpec(specs.ram);
    const disk = sanitizeSpec(specs.disk);
    if (cpu) parts.push(`CPU: ${cpu}`);
    if (ram) parts.push(`RAM: ${ram}`);
    if (disk) parts.push(`Storage: ${disk}`);
    if (parts.length > 0) lines.push(`Spesifikasi: ${parts.join(' | ')}`);
  }
  lines.push(`Host: ${job.ip}:${job.rdpPort}`);
  if (job.rdpUser) lines.push(`Username: ${job.rdpUser}`);
  if (job.rdpPassword) lines.push(`Password: ${job.rdpPassword}`);
  if (job.enableSsh) lines.push(sshReady
    ? `SSH: ${job.ip}:${job.windowsSshPort} (akun dan password sama dengan RDP)`
    : 'SSH: belum terverifikasi; periksa konfigurasi melalui RDP.');
  if (job.enableAgentStack) {
    if (job.webuiHostname) {
      lines.push(`Hermes WebUI: https://${job.webuiHostname}`);
    } else {
      const portSuffix = job.webuiPort === 443 ? '' : `:${job.webuiPort}`;
      lines.push(`Hermes WebUI: https://${job.ip}${portSuffix}`);
    }
    if (job.dashboardHostname) {
      lines.push(`Hermes Dashboard: https://${job.dashboardHostname}`);
    }
  }
  lines.push(`ID instalasi: ${job.id}`);
  const response = await fetch(`https://api.telegram.org/bot${settings.botToken}/sendMessage`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ chat_id: settings.chatId, text: lines.join('\n'), protect_content: true }),
    signal: AbortSignal.timeout(7000)
  });
  const data = await response.json();
  if (!response.ok || data.ok !== true) throw new Error('Notification unavailable');
}

module.exports = { notificationSettings, createNotification, readNotificationTicket, sendReadyNotification };
