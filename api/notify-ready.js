const { notificationSettings, readNotificationTicket, sendReadyNotification } = require('../lib/notifications');
const { checkRdpReady } = require('../lib/rdp-ready');
const { checkWindowsSsh } = require('../lib/windows-ssh');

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
  const sshReady = job.enableSsh ? await checkWindowsSsh(job, 2200) : false;
  const specs = (req.body?.specs && typeof req.body.specs === 'object') ? req.body.specs : null;
  try {
    await sendReadyNotification(job, settings, sshReady, specs);
    return res.status(200).json({ ready: true, sent: true });
  } catch {
    // Never return Telegram's request URL, response, token, or credentials.
    return res.status(503).json({ ready: true, sent: false });
  }
};
