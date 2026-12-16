const { notificationSettings, readNotificationTicket, sendReadyNotification } = require('../lib/notifications');
const { checkRdpReady } = require('../lib/rdp-ready');
const { checkWindowsSsh } = require('../lib/windows-ssh');

// A response can be lost after Telegram accepts it. Share in-flight sends and
// recent acknowledgements on this instance. Windows keeps the durable receipt.
const deliveries = new Map();
async function sendOnce(job, settings, sshReady, specs) {
  if (!job.id) return sendReadyNotification(job, settings, sshReady, specs);
  if (deliveries.has(job.id)) return deliveries.get(job.id);
  const delivery = sendReadyNotification(job, settings, sshReady, specs);
  if (deliveries.size >= 512) deliveries.delete(deliveries.keys().next().value);
  deliveries.set(job.id, delivery);
  try {
    await delivery;
  } catch (error) {
    if (deliveries.get(job.id) === delivery) deliveries.delete(job.id);
    throw error;
  }
}

module.exports = async function handler(req, res) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') return res.status(405).json({ success: false });
  let settings, job;
  try {
    settings = notificationSettings();
    if (!settings) return res.status(503).json({ success: false });
    job = readNotificationTicket(req.body?.ticket, settings);
  } catch {
    return res.status(403).json({ success: false });
  }
  if (!await checkRdpReady(job.ip, job.rdpPort)) return res.status(200).json({ ready: false });
  const sshReady = job.enableSsh && req.body?.sshServiceReady !== false && job.rdpUser && job.rdpPassword
    ? await checkWindowsSsh(job, 2200)
    : false;
  const specs = (req.body?.specs && typeof req.body.specs === 'object') ? req.body.specs : null;
  try {
    await sendOnce(job, settings, sshReady, specs);
    return res.status(200).json({ ready: true, sent: true });
  } catch {
    // Never return Telegram's request URL, response, token, or credentials.
    return res.status(503).json({ ready: true, sent: false });
  }
};
