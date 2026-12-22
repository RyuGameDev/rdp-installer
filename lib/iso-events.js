const { createHash, randomBytes } = require('node:crypto');

// Alpine runs after Linux SSH goes away. Only fixed ISO notices can be posted,
// never arbitrary messages or an RDP readiness signal. The browser gets a
// read-only identifier, not the random write key bundled into the initramfs.
const reports = new Map();
const lifetime = 6 * 60 * 60 * 1000;
const reportId = key => createHash('sha256').update(key).digest('hex');

function createIsoReport(env) {
  const host = env.VERCEL_PROJECT_PRODUCTION_URL || env.VERCEL_URL;
  const base = env.PUBLIC_BASE_URL || (host && 'https://' + host);
  if (!base) return null;
  let url;
  try { url = new URL(base); } catch { return null; }
  if (url.protocol !== 'https:' || url.username || url.password) return null;
  const key = randomBytes(32).toString('hex');
  return { url: url.origin + '/api/poll', key, id: reportId(key) };
}

function recordIsoEvent(key, event) {
  if (typeof key !== 'string' || !/^[a-f0-9]{64}$/.test(key) ||
      !['FALLBACK', 'STOP10', 'STOP11'].includes(event)) return false;
  const id = reportId(key);
  const now = Date.now();
  for (const [old, entry] of reports) {
    if (entry.expires > now) break;
    reports.delete(old);
  }
  if (!reports.has(id)) {
    if (reports.size >= 2048) reports.delete(reports.keys().next().value);
    reports.set(id, { expires: now + lifetime, events: new Set() });
  }
  reports.get(id).events.add('[RDP_ISO_' + event + ']');
  return true;
}

function readIsoEvents(id) {
  const entry = reports.get(id);
  return entry && entry.expires > Date.now() ? [...entry.events].join('\n') : '';
}

module.exports = { createIsoReport, recordIsoEvent, readIsoEvents };
