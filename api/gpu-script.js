const { getGpuScript } = require('../lib/gpu-setup');

module.exports = function handler(req, res) {
  if (req.method !== 'GET') {
    res.setHeader('Allow', 'GET');
    return res.status(405).end('Method Not Allowed');
  }
  res.setHeader('Content-Type', 'text/plain; charset=utf-8');
  res.setHeader('Content-Disposition', 'attachment; filename="enable_software_gpu.ps1"');
  res.setHeader('Cache-Control', 'no-store');
  return res.status(200).end(getGpuScript());
};
