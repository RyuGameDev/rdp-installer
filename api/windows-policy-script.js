const { getWindowsPolicyScript } = require('../lib/windows-policy');

module.exports = function handler(req, res) {
  if (req.method !== 'GET') { res.setHeader('Allow', 'GET'); return res.status(405).end('Method Not Allowed'); }
  res.setHeader('Content-Type', 'text/plain; charset=utf-8');
  res.setHeader('Content-Disposition', 'attachment; filename="configure_windows_policy.ps1"');
  res.setHeader('Cache-Control', 'no-store');
  return res.status(200).end(getWindowsPolicyScript());
};
