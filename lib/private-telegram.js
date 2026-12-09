const crypto = require('node:crypto');

const cookieName = '__Host-rdp-private';
const day = 86400;
const lifetimes = { invite: day, browser: 30 * day };
const privateChat = settings => /^[1-9]\d*$/.test(settings?.chatId || '');

function sign(settings, purpose, value) {
  return crypto.createHmac('sha256', settings.botToken)
    .update(['rdp-private-v1', settings.chatId, purpose, value].join('|')).digest('base64url');
}

function issue(settings, purpose) {
  if (!privateChat(settings) || !Object.hasOwn(lifetimes, purpose)) throw Error('Chat pribadi belum dikonfigurasi.');
  const value = (Math.floor(Date.now()/1000) + lifetimes[purpose]) + '.' + crypto.randomBytes(16).toString('base64url');
  return value + '.' + sign(settings, purpose, value);
}

function valid(settings, purpose, token) {
  if (!privateChat(settings) || typeof token !== 'string' || !/^\d{10}\.[\w-]{22}\.[\w-]{43}$/.test(token)) return false;
  const [exp, nonce, mac] = token.split('.');
  const now = Math.floor(Date.now()/1000);
  return +exp > now && +exp <= now + lifetimes[purpose] &&
    crypto.timingSafeEqual(Buffer.from(mac), Buffer.from(sign(settings, purpose, exp + '.' + nonce)));
}

function sameOrigin(req) {
  return Boolean(req?.headers?.host && req.headers.origin === 'https://' + req.headers.host);
}

function paired(req, settings) {
  const item = (req?.headers?.cookie || '').split(';').map(s => s.trim()).find(s => s.startsWith(cookieName + '='));
  return valid(settings, 'browser', item?.slice(cookieName.length + 1));
}

function cookie(settings, enabled) {
  return cookieName + '=' + (enabled ? issue(settings, 'browser') : '') +
    '; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=' + (enabled ? lifetimes.browser : 0);
}

function invitation(settings) {
  if (!privateChat(settings) || !settings.callbackUrl) return undefined;
  const url = new URL('/', settings.callbackUrl);
  url.hash = 'telegram-pribadi=' + issue(settings,'invite');
  return {inline_keyboard: [[{text: 'Hubungkan browser installer saya', url: url.href}]]};
}

module.exports = {privateChat, valid, sameOrigin, paired, cookie, invitation};
