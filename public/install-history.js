const installStates = {
  CONNECTING: 'Menyiapkan instalasi', RAM_BOOT: 'Boot ke RAM', DOWNLOADING_OS: 'Mengunduh Windows',
  INSTALLING_OS: 'Memasang Windows', WAITING_RDP: 'Menunggu respons RDP', ERROR: 'Instalasi gagal', DONE: 'RDP siap'
};
const preferenceFields = {
  text: ['ip','sshUser','sshPort','rdpUser','rdpPort','windowsSshPort','dashboardPort','webuiPort','dashboardTunnelHostname','tunnelHostname','dashboardDomain','webuiDomain'],
  checks: ['enableGpu','disableWindowsUpdate','disableCrashReboot','enableSsh','enableAgentStack'],
  radios: ['os','vpsProvider','dashboardAccess','webuiAccess']
};

function createInstallHistory(local, tab, newId, catalog, events) {
  const prefix = 'rdp-installer.v1.';
  const jobPrefix = prefix + 'job.';
  const currentKey = prefix + 'current';
  const validId = id => typeof id === 'string' && /^[a-zA-Z0-9-]{8,64}$/.test(id);
  const cleanText = (value, length) => typeof value === 'string' ? value.slice(0, length) : '';
  const timestamp = value => Number.isFinite(value) && value > 0 && value <= 8640000000000000 ? value : 0;
  const selected = ids => catalog.filter(item => Array.isArray(ids) && ids.includes(item.id)).map(item => item.id);
  function read(store, key) {
    try { return JSON.parse(store.getItem(key)); } catch { return null; }
  }
  function write(store, key, value) {
    try { store.setItem(key, JSON.stringify(value)); return true; } catch { return false; }
  }
  function remove(store, key) { try { store.removeItem(key); } catch {} }
  function preferences(input) {
    const out = {developerTools: selected(input.developerTools), authMethod: input.authMethod === 'key' ? 'key' : 'password'};
    for (const key of [...preferenceFields.text, ...preferenceFields.radios]) {
      if (typeof input[key] === 'string') out[key] = cleanText(input[key], 253);
    }
    for (const key of preferenceFields.checks) if (typeof input[key] === 'boolean') out[key] = input[key];
    return out;
  }
  function summary(input) {
    const port = (v, fallback) => Number.isInteger(+v) && +v > 0 && +v <= 65535 ? +v : fallback;
    return {
      ip: cleanText(input.ip, 45), sshUser: cleanText(input.sshUser, 128) || 'root', sshPort: port(input.sshPort, 22),
      rdpUser: cleanText(input.rdpUser, 20) || 'Ryudev', rdpPort: port(input.rdpPort, 3389), windowsSshPort: port(input.windowsSshPort, 22),
      osName: cleanText(input.osName, 100) || 'Windows', startTime: timestamp(input.startTime),
      ...(typeof input.isoReportId === 'string' && /^[a-f0-9]{64}$/.test(input.isoReportId) ? {isoReportId: input.isoReportId} : {}),
      enableGpu: input.enableGpu === true, enableSsh: input.enableSsh === true, enableAgentStack: input.enableAgentStack === true,
      disableWindowsUpdate: input.disableWindowsUpdate === true, disableCrashReboot: input.disableCrashReboot === true,
      authMethod: input.authMethod === 'key' || input.sshKey ? 'key' : 'password', developerTools: selected(input.developerTools)
    };
  }
  function cleanJob(input) {
    if (!input || !validId(input.id) || !timestamp(input.startTime) || !input.ip) return null;
    const logs = [];
    for (const item of Array.isArray(input.logs) ? input.logs : []) {
      if (item && Object.hasOwn(events, item.code) && timestamp(item.at) && !logs.some(log => log.code === item.code)) {
        logs.push({code: item.code, at: item.at});
      }
    }
    return {...summary(input), id: input.id, status: Object.hasOwn(installStates, input.status) ? input.status : 'CONNECTING',
      lastStep: Number.isInteger(input.lastStep) ? Math.max(0, Math.min(4, input.lastStep)) : 0, checkedAt: timestamp(input.checkedAt),
      readyAt: timestamp(input.readyAt), logs};
  }
  function list() {
    const jobs = [];
    try {
      for (let i = 0; i < local.length; i++) {
        const key = local.key(i);
        if (!key || !key.startsWith(jobPrefix)) continue;
        const job = cleanJob(read(local, key));
        if (job && key === jobPrefix + job.id) jobs.push(job);
      }
    } catch {}
    return jobs.sort((a,b) => b.startTime - a.startTime);
  }
  function forget(id) {
    if (!validId(id)) return;
    remove(local, jobPrefix + id);
    remove(tab, jobPrefix + id);
    for (const store of [local, tab]) if (read(store, currentKey) === id) remove(store, currentKey);
  }
  function consoleUrl(id, showLog = false) {
    return '/console?job=' + encodeURIComponent(id) + (showLog ? '#log' : '');
  }
  function rememberConsole(id) {
    if (!validId(id)) return;
    const saved = read(local, jobPrefix + id);
    if (saved?.id === id) write(local, currentKey, id);
    if (saved?.id === id || read(tab, jobPrefix + id)?.id === id) write(tab, currentKey, id);
  }
  function saveTab(job, secrets) {
    return write(tab, jobPrefix + job.id, {...job, sshPassword: cleanText(secrets.sshPassword, 65536),
      sshKey: cleanText(secrets.sshKey, 262144), rdpPassword: cleanText(secrets.rdpPassword, 127)});
  }
  function start(input) {
    const id = newId();
    const startTime = timestamp(input.startTime) || Date.now();
    const job = cleanJob({...summary(input), id, startTime, logs: [{code: 'connect', at: startTime}]});
    const durable = write(local, jobPrefix + id, job);
    const transient = saveTab(job, input);
    if (durable) write(local, currentKey, id);
    if (transient) write(tab, currentKey, id);
    if (durable) list().slice(8).forEach(old => forget(old.id));
    const url = consoleUrl(id);
    // Both stores can be blocked. A fragment carries only public metadata and stays in the browser.
    return {job, url: durable || transient ? url : url + '#resume=' + encodeURIComponent(JSON.stringify(job))};
  }
  function getSession(id, fallback) {
    if (!validId(id)) return null;
    const privateSession = read(tab, jobPrefix + id);
    const saved = cleanJob(read(local, jobPrefix + id)) || cleanJob(privateSession) || cleanJob(fallback);
    if (!saved || saved.id !== id) return null;
    const session = {...saved};
    if (privateSession?.id === id && privateSession.ip === saved.ip && privateSession.startTime === saved.startTime) {
      for (const field of ['sshPassword','sshKey','rdpPassword']) session[field] = privateSession[field];
    }
    return {job: saved, session};
  }
  function open(id, fallback = null) {
    if (id != null) return getSession(id, fallback);
    const legacy = read(tab, 'rdp_session');
    if (legacy?.ip && !legacy.id) {
      const created = start(legacy);
      if (getSession(created.job.id)) remove(tab, 'rdp_session');
      return {job: created.job, session: {...legacy, ...created.job}};
    }
    return getSession(read(local, currentKey)) || getSession(read(tab, currentKey)) || getSession(list()[0]?.id);
  }
  function progress(job, state, records) {
    const stored = cleanJob(read(local, jobPrefix + job.id));
    const logs = [...(stored?.logs || []), ...job.logs, ...records];
    const newer = stored && stored.checkedAt > state.checkedAt ? stored : state;
    const next = cleanJob({...job, ...newer, readyAt: stored?.readyAt || job.readyAt || state.readyAt, logs});
    if (stored) write(local, jobPrefix + job.id, next);
    const privateSession = read(tab, jobPrefix + job.id);
    if (privateSession) saveTab(next, privateSession);
    return next;
  }
  return {start, open, list, forget, progress, saveTab, consoleUrl, rememberConsole,
    getPreferences() { const input = read(local, prefix + 'preferences'); return input && preferences(input); },
    setPreferences(input) { return write(local, prefix + 'preferences', preferences(input)); }};
}

if (typeof module !== 'undefined') module.exports = {createInstallHistory, installStates, preferenceFields};
const browserHistory = typeof window === 'undefined' ? null : (() => {
  function storage(name) { try { return window[name]; } catch { return null; } }
  const newId = () => typeof crypto.randomUUID === 'function' ? crypto.randomUUID() :
    Array.from(crypto.getRandomValues(new Uint8Array(16)), n => n.toString(16).padStart(2,'0')).join('');
  return createInstallHistory(storage('localStorage'), storage('sessionStorage'), newId, developerTools.catalog, installEvents);
})();
