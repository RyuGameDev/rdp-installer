const {notificationSettings} = require('../lib/notifications');
const {privateChat, valid, sameOrigin, paired, cookie} = require('../lib/private-telegram');

module.exports = function handler(req, res) {
  res.setHeader('Cache-Control', 'no-store');
  res.setHeader('Vary','Cookie');
  let settings;
  try { settings = notificationSettings(); } catch { return res.status(503).json({paired:false}); }
  if (req.method === 'GET') return res.status(200).json({paired:paired(req,settings)});
  if (req.method !== 'POST') return res.status(405).json({paired:false});
  if (!sameOrigin(req)) return res.status(403).json({paired:false});
  if (req.body?.action === 'unpair') {
    res.setHeader('Set-Cookie', cookie(settings,false));
    return res.status(200).json({paired:false});
  }
  if (!privateChat(settings) || !valid(settings,'invite',req.body?.invite)) return res.status(403).json({paired:false});
  if (req.body.action === 'preview') return res.status(200).json({destination:settings.chatId.slice(-4)});
  if (req.body.action !== 'pair') return res.status(400).json({paired:false});
  res.setHeader('Set-Cookie', cookie(settings,true));
  return res.status(200).json({paired:true});
};
