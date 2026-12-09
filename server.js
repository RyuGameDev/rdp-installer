const express = require('express');
const path = require('node:path');
const crypto = require('node:crypto');
const fs = require('node:fs');
const { checkRdpReady } = require('./lib/rdp-ready');

const envPath = path.join(__dirname, '.env');
if (fs.existsSync(envPath) && typeof process.loadEnvFile === 'function') process.loadEnvFile(envPath);

const startHandler = require('./api/start');
const pollHandler = require('./api/poll');
const app = express();
const jobs = new Map();
app.use(express.json({ limit: '3mb' }));
app.use(express.urlencoded({ extended: true, limit: '128kb' }));
app.use((error, req, res, next) => {
  if (error.type === 'entity.too.large') return res.status(413).json({success:false, message:'Permintaan terlalu besar. Unggah ZIP Hermes melalui form installer.'});
  if (error.type === 'entity.parse.failed') return res.status(400).json({success:false, message:'Format permintaan tidak valid.'});
  return next(error);
});
app.use(express.static(path.join(__dirname, 'public')));
app.get('/api/gpu-script', require('./api/gpu-script'));
app.get('/api/windows-policy-script', require('./api/windows-policy-script'));
app.post('/api/poll', pollHandler);
app.post('/api/hermes-upload', require('./api/hermes-upload'));
app.post('/api/notify-ready', require('./api/notify-ready'));
app.get('/api/telegram-private', require('./api/telegram-private'));
app.post('/api/telegram-private', require('./api/telegram-private'));

function jobState(job) {
  return {
    id: job.id, ip: job.options.ip, osName: job.osName, status: job.status,
    rdpReady: job.status === 'DONE', rdpPort: job.options.rdpPort,
    ...(job.status === 'DONE' ? { rdpUser: job.options.rdpUser, rdpPassword: job.options.rdpPassword } : {}),
    enableSsh: job.options.enableSsh, windowsSshPort: job.options.windowsSshPort,
    disableWindowsUpdate: job.options.disableWindowsUpdate,
    disableCrashReboot: job.options.disableCrashReboot, startTime: job.startTime,
    enableAgentStack: job.options.enableAgentStack,
    elapsedSeconds: Math.floor((Date.now() - job.startTime) / 1000),
    logsCount: 0, latestLog: null
  };
}

function publishStatus(job, status) {
  if (job.status === status) return;
  job.status = status;
  for (const client of job.clients) {
    client.write('data: ' + JSON.stringify({ type: 'status', status, rdpReady: status === 'DONE' }) + '\n\n');
  }
}

async function refreshJob(job) {
  if (job.checking) return;
  job.checking = true;
  try {
    const ready = await checkRdpReady(job.options.ip, job.options.rdpPort);
    publishStatus(job, ready ? 'DONE' : 'WAITING_RDP');
  } finally { job.checking = false; }
}

// Keep the local job API while using the exact same detached runner as Vercel.
async function startLocal(req, res) {
  const bridge = {
    setHeader: (...args) => res.setHeader(...args),
    status(code) { res.status(code); return this; },
    end: (...args) => res.end(...args),
    json(data) {
      if (!data.success) return res.json(data);
      const id = crypto.randomUUID().replaceAll('-', '');
      const job = {
        id, options: { ...data.data, rdpUser: String(req.body.rdpUser || 'Ryudev').trim(),
          rdpPassword: String(req.body.rdpPassword ?? 'ryudev') }, osName: data.data.osName,
        status: 'CONNECTING', startTime: Date.now(), clients: new Set()
      };
      jobs.set(id, job);
      const timer = setInterval(async () => {
        await refreshJob(job);
        if (job.status === 'DONE' || Date.now() - job.startTime > 2 * 3600000) clearInterval(timer);
      }, 30000);
      timer.unref();
      const expiry = setTimeout(() => {
        clearInterval(timer);
        for (const client of job.clients) client.end();
        jobs.delete(id);
      }, 86400000);
      expiry.unref();
      return res.json({ ...data, jobId: id, consoleUrl: '/console/' + id });
    }
  };
  return startHandler(req, bridge);
}

app.post('/api/start', startLocal);
app.post('/api/install', startLocal);

app.get('/api/job/:id', async (req, res) => {
  res.setHeader('Cache-Control', 'no-store');
  const job = jobs.get(req.params.id);
  if (!job) return res.status(404).json({ error: 'Job not found' });
  await refreshJob(job);
  return res.json(jobState(job));
});

app.get('/console/stream/:id', (req, res) => {
  const job = jobs.get(req.params.id);
  if (!job) return res.status(404).end();
  res.setHeader('Content-Type', 'text/event-stream');
  res.setHeader('Cache-Control', 'no-store');
  res.flushHeaders();
  res.write('data: ' + JSON.stringify({ type: 'status', status: job.status, rdpReady: job.status === 'DONE' }) + '\n\n');
  job.clients.add(res);
  req.on('close', () => job.clients.delete(res));
});

app.get('/console/:id', (req, res) => {
  if (!jobs.has(req.params.id)) return res.status(404).send('Sesi tidak ditemukan atau server telah dimulai ulang.');
  return res.sendFile(path.join(__dirname, 'public', 'console.html'));
});

if (require.main === module) {
  app.listen(process.env.PORT || 3063, '0.0.0.0', () => console.log('RDP Installer siap menerima koneksi.'));
}
module.exports = app;
