const crypto = require('node:crypto');
const privateTelegram = require('./private-telegram');
const { isPublicIpv4, validPort } = require('./rdp-ready');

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
  let profiles = [];
  if (env.TELEGRAM_ADMIN_RDPS?.trim()) {
    try {
      profiles = JSON.parse(env.TELEGRAM_ADMIN_RDPS);
      if (!Array.isArray(profiles) || !profiles.every(p => p && isPublicIpv4(p.ip) && Number.isInteger(p.port) && validPort(p.port) &&
        typeof p.user === 'string' && /^[A-Za-z0-9_][A-Za-z0-9_.-]{0,19}$/.test(p.user) &&
        typeof p.password === 'string' && /^[^\x00-\x1f\x7f]{6,127}$/.test(p.password) &&
        typeof p.chatId === 'string' && /^[1-9]\d*$/.test(p.chatId))) throw new Error();
    } catch { throw new Error('Format TELEGRAM_ADMIN_RDPS tidak valid.'); }
  }
  return { botToken, chatId, profiles: profiles.filter(p => p.chatId === chatId), callbackUrl: new URL('/api/notify-ready', url.origin).href };
}

function ticketKey(settings) {
  return crypto.createHash('sha256').update('rdp-ready-notification:v1:' + settings.botToken).digest();
}

function profileTag(profile, settings) {
  const fields = [settings.chatId, profile.ip, profile.port, profile.user.toLowerCase(), profile.password];
  return crypto.createHmac('sha256', settings.botToken).update('admin-rdp:v1:' + JSON.stringify(fields)).digest('base64url');
}

function createNotification(options, env = process.env, req = null) {
  const settings = notificationSettings(env);
  const privateRequested = options.sendPrivateRdp === true;
  if (privateRequested && !(privateTelegram.sameOrigin(req) && privateTelegram.paired(req, settings))) {
    throw new Error('Sambungkan ulang browser dari chat Telegram pribadi atau batalkan pilihan pengiriman login.');
  }
  if (!settings) return { notifyUrl: '', notifyTicket: '' };
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-256-gcm', ticketKey(settings), iv);
  const privateOptOut = options.sendPrivateRdp === false && privateTelegram.sameOrigin(req) && privateTelegram.paired(req, settings);
  const profile = !privateOptOut && settings.profiles.find(p => p.ip === options.ip && p.port === options.rdpPort &&
    p.user.toLowerCase() === options.rdpUser?.toLowerCase() && p.password === options.rdpPassword);
  const job = {
    id: crypto.randomUUID(), expires: Date.now() + 7 * 86400000,
    ip: options.ip, rdpPort: options.rdpPort, enableSsh: options.enableSsh,
    windowsSshPort: options.windowsSshPort,
    includeHost: Boolean(options.rdpPassword) && options.rdpPassword.toLowerCase() !== 'ryudev',
    osName: options.osName || '',
    ...(privateRequested && {privateDelivery: {version:1, chatId:settings.chatId, user:options.rdpUser, password:options.rdpPassword}}),
    ...(profile && { profileTag: profileTag(profile, settings) })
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
  // Old, unexpired tickets may contain credentials. Discard them on read.
  const { id, expires, ip, rdpPort, enableSsh, windowsSshPort, osName } = job;
  return { privateDelivery:privateLogin(job.privateDelivery, settings), id, expires, ip, rdpPort, enableSsh, windowsSshPort, osName, includeHost: job.includeHost === true, profileTag: job.profileTag };
}

function privateLogin(delivery, settings) {
  if (!privateTelegram.privateChat(settings) || delivery?.version !== 1 || delivery.chatId !== settings.chatId ||
      typeof delivery.user !== 'string' || !/^[A-Za-z0-9_][A-Za-z0-9_.-]{0,19}$/.test(delivery.user) ||
      typeof delivery.password !== 'string' || !/^[^\x00-\x1f\x7f]{6,127}$/.test(delivery.password)) return undefined;
  return {version:1, chatId:settings.chatId, user:delivery.user, password:delivery.password};
}

function sanitizeSpec(val) {
  if (typeof val !== 'string') return '';
  return val.replace(/[^\w\s.,:()/-]/g, '').trim().slice(0, 50);
}

async function sendReadyNotification(job, settings, sshReady, specs = null) {
  const savedProfile = job.profileTag && settings.profiles?.find(p => p.chatId === settings.chatId &&
    p.ip === job.ip && p.port === job.rdpPort && profileTag(p, settings) === job.profileTag);
  const profile = savedProfile || privateLogin(job.privateDelivery, settings);
  const lines = [job.includeHost || profile ? 'RDP siap di:' : 'RDP siap.'];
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
  if (job.includeHost || profile) lines.push(`Host: ${job.ip}:${job.rdpPort}`);
  if (profile) lines.push(`Username: ${profile.user}`, `Password: ${profile.password}`);
  if (job.enableSsh) lines.push(sshReady
    ? `SSH: service berjalan di Windows pada port ${job.windowsSshPort}.`
    : 'SSH: belum terverifikasi; periksa konfigurasi melalui RDP.');
  lines.push(`ID instalasi: ${job.id}`);
  const response = await fetch(`https://api.telegram.org/bot${settings.botToken}/sendMessage`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ chat_id: settings.chatId, text: lines.join('\n'), protect_content: true,
      ...(profile && {reply_markup:privateTelegram.invitation(settings)}) }),
    signal: AbortSignal.timeout(7000)
  });
  const data = await response.json();
  if (!response.ok || data.ok !== true) throw new Error('Notification unavailable');
}

module.exports = { notificationSettings, createNotification, readNotificationTicket, sendReadyNotification };
