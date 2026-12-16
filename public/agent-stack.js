const agentStackForm = (() => {
  const field = id => document.getElementById(id);
  const chunkSize = 2 * 1024 * 1024;
  const maxCredentialBytes = 16 * 1024;
  const hex = bytes => Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('');
  const apps = [
    {name:'Dashboard', prefix:'dashboard', options:'dashboardTunnelOptions', help:'dashboardDirectHelp', hostname:'dashboardTunnelHostname', credentials:'dashboardTunnelCredentials'},
    {name:'WebUI', prefix:'webui', options:'tunnelOptions', help:'directHelp', hostname:'tunnelHostname', credentials:'tunnelCredentials'}
  ];

  function parseCredentials(raw, name) {
    if (raw.length > maxCredentialBytes || new Blob([raw]).size > maxCredentialBytes) throw Error('JSON ' + name + ' maksimal 16 KiB.');
    const text = raw.trim();
    if (!text) return null;
    let json;
    try { json = JSON.parse(text); }
    catch { throw Error('JSON tunnel ' + name + ' tidak valid.'); }
    const keys = ['AccountTag', 'TunnelID', 'TunnelSecret'];
    if (keys.some(key => typeof json?.[key] !== 'string' || !json[key].trim())) {
      throw Error('JSON tunnel ' + name + ' harus memuat AccountTag, TunnelID dan TunnelSecret.');
    }
    return {AccountTag:json.AccountTag, TunnelID:json.TunnelID, TunnelSecret:json.TunnelSecret};
  }

  for (const app of apps) {
    const input = field(app.credentials);
    const picker = field(app.credentials + 'File');
    let revision = 0;
    input.addEventListener('input', () => {
      revision++;
      input.setCustomValidity('');
    });
    picker.addEventListener('change', async () => {
      const file = picker.files[0];
      if (!file) return;
      picker.value = '';
      const reading = ++revision;
      input.setCustomValidity('Tunggu sampai file JSON ' + app.name + ' selesai dibaca.');
      let error = '';
      let raw;
      if (!file.name.toLowerCase().endsWith('.json') || file.size > maxCredentialBytes) {
        error = 'Pilih file .json maksimal 16 KiB untuk ' + app.name + '.';
      } else {
        try { raw = await file.text(); }
        catch { error = 'File JSON ' + app.name + ' tidak dapat dibaca.'; }
      }
      // A paste or a newer file selection takes precedence over an unfinished read.
      if (reading !== revision) return;
      if (!error) {
        input.value = raw;
        try { if (!parseCredentials(raw,app.name)) error = 'File JSON ' + app.name + ' kosong.'; }
        catch (err) { error = err.message; }
      }
      input.setCustomValidity(error);
      if (error) showToast(error);
    });
  }

  function update() {
    const enabled = field('enableAgentStack').checked;
    field('agentOptions').hidden = field('agentOptions').disabled = !enabled;
    let tunnels = 0;
    for (const app of apps) {
      const tunnel = field(app.prefix + 'Tunnel').checked;
      field(app.options).hidden = field(app.options).disabled = !(enabled && tunnel);
      field(app.help).hidden = tunnel;
      if (tunnel) tunnels++;
    }
    field('sharedTunnelHelp').hidden = !enabled || tunnels !== 2;
    field('tunnelDnsHelp').hidden = !enabled || tunnels === 0;
  }
  function isUpCloud() {
    return typeof document?.querySelector === 'function'
      ? document.querySelector('input[name="vpsProvider"]:checked')?.value === 'upcloud'
      : false;
  }

  function handleProviderChange() {
    const upcloud = isUpCloud();
    const notice = document.getElementById('upcloudNotice');
    if (notice) notice.style.display = upcloud ? 'block' : 'none';
    const sniOptions = document.getElementById('upcloudSniOptions');
    if (sniOptions) sniOptions.style.display = upcloud ? 'block' : 'none';
    if (upcloud) {
      if (field('webuiPort') && (field('webuiPort').value === '8787' || !field('webuiPort').value)) {
        field('webuiPort').value = '443';
      }
      if (field('webuiDirect')) field('webuiDirect').checked = true;
      if (field('dashboardPort') && (field('dashboardPort').value === '9119' || !field('dashboardPort').value)) {
        field('dashboardPort').value = '443';
      }
      if (field('dashboardDirect')) field('dashboardDirect').checked = true;
    } else {
      if (field('webuiPort') && field('webuiPort').value === '443') {
        field('webuiPort').value = '8787';
      }
      if (field('dashboardPort') && field('dashboardPort').value === '443') {
        field('dashboardPort').value = '9119';
      }
    }
    update();
  }

  ['enableAgentStack','dashboardDirect','dashboardTunnel','webuiDirect','webuiTunnel'].forEach(id => field(id).addEventListener('change', update));
  if (typeof document?.querySelectorAll === 'function') {
    document.querySelectorAll('input[name="vpsProvider"]').forEach(el => el.addEventListener('change', handleProviderChange));
  }
  ['dashboardTunnel', 'webuiTunnel'].forEach(id => {
    const el = field(id);
    if (el) {
      el.addEventListener('click', () => {
        if (isUpCloud() && typeof showToast === 'function') {
          showToast('Firewall UpCloud Free Trial memblokir Cloudflare Tunnel (port 7844). Gunakan Direct HTTPS (Port 443).');
        }
      });
    }
  });
  window.addEventListener('pageshow', handleProviderChange);
  update();

  function choices() {
    const ports = new Set([Number(field('rdpPort').value)]);
    if (field('enableSsh').checked) ports.add(Number(field('windowsSshPort').value));
    const endpoints = apps.map(app => {
      const port = Number(field(app.prefix + 'Port').value);
      const isUpCloudShared = isUpCloud() && port === 443;
      if (!Number.isInteger(port) || port < 1 || port > 65535 || (!isUpCloudShared && ports.has(port))) {
        throw Error('Gunakan port berbeda untuk Dashboard, WebUI, RDP dan SSH Windows.');
      }
      if (!isUpCloudShared) ports.add(port);
      if (!field(app.prefix + 'Tunnel').checked) return {app,port,access:'direct'};
      const hostname = field(app.hostname).value.trim().toLowerCase();
      if (hostname.length > 253 || !/^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(hostname)) throw Error('Periksa hostname ' + app.name + '.');
      const input = field(app.credentials);
      if (input.validationMessage) throw Error(input.validationMessage);
      const credentials = parseCredentials(input.value,app.name);
      return {app,port,access:'tunnel',hostname,credentials};
    });
    if (isUpCloud()) {
      for (const endpoint of endpoints) {
        if (endpoint.access === 'tunnel') {
          throw Error('Firewall UpCloud Free Trial memblokir outbound port 7844 (Cloudflare Tunnel). Gunakan mode IP VPS + port (HTTPS).');
        }
      }
    }
    const tunnels = endpoints.filter(endpoint => endpoint.access === 'tunnel');
    if (tunnels.length && !tunnels.some(endpoint => endpoint.credentials)) throw Error('Tempel JSON kredensial tunnel Cloudflare atau pilih file .json.');
    if (tunnels.length === 2 && tunnels[0].hostname === tunnels[1].hostname) throw Error('Gunakan hostname berbeda untuk setiap aplikasi.');
    const file = field('hermesBackup').files[0];
    if (file && (!file.name.toLowerCase().endsWith('.zip') || file.size < 22 || file.size > 64*1024*1024)) throw Error('Pilih ZIP Hermes maksimal 64 MiB.');
    return {endpoints,file};
  }

  function base64(blob) {
    return new Promise((resolve,reject) => {
      const reader = new FileReader();
      reader.onload = () => resolve(reader.result.split(',')[1]);
      reader.onerror = reader.onabort = () => reject(Error('Backup tidak dapat dibaca.'));
      reader.readAsDataURL(blob);
    });
  }

  async function upload(file, connection, progress) {
    const bytes = await file.arrayBuffer();
    const sig = new DataView(bytes).getUint32(0,true);
    if (sig !== 0x04034b50) throw Error('File yang dipilih bukan ZIP Hermes.');
    const ref = {id:hex(crypto.getRandomValues(new Uint8Array(16))),size:file.size,
      sha256:hex(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)))};
    const {ip,sshPort,sshUser,sshKey,sshPassword} = connection;
    const count = Math.ceil(file.size/chunkSize);
    for (let index=0; index<count; index++) {
      progress('Mengunggah backup ' + (index+1) + '/' + count);
      const chunk = await base64(file.slice(index*chunkSize,(index+1)*chunkSize));
      const body = JSON.stringify({ip,sshPort,sshUser,sshKey,sshPassword,upload:ref,index,chunk});
      let done = false;
      for (let attempt=0; attempt<3 && !done; attempt++) {
        let response;
        try { response = await fetch('/api/hermes-upload',{method:'POST',headers:{'Content-Type':'application/json'},body}); }
        catch { if (attempt === 2) throw Error('Koneksi terputus saat mengunggah backup.'); continue; }
        if (response.ok) { done = true; continue; }
        if (response.status < 500 || attempt === 2) throw Error('Upload backup gagal. Periksa file dan akses SSH ke VPS.');
      }
    }
    return ref;
  }

  return {
    summary() {
      if (!field('enableAgentStack').checked) return 'Nonaktif';
      const {endpoints,file} = choices();
      return endpoints.map(({app,hostname,port}) => app.name + ' ' + (hostname || 'HTTPS port ' + port)).join(' · ') + (file ? ' · pulihkan backup' : '');
    },
    async read(connection, progress = () => {}) {
      if (!field('enableAgentStack').checked) return {enableAgentStack:false};
      const {endpoints,file} = choices();
      const result = {enableAgentStack:true,dashboardAdminIp:field('dashboardAdminIp').value.trim()};
      for (const {app,access,port,hostname,credentials} of endpoints) {
        result[app.prefix + 'Access'] = access;
        result[app.prefix + 'Port'] = port;
        if (hostname) result[app.hostname] = hostname;
        if (credentials) result[app.credentials] = credentials;
      }
      if (isUpCloud()) {
        const dashDomain = field('dashboardDomain')?.value?.trim();
        const webDomain = field('webuiDomain')?.value?.trim();
        if (dashDomain) result.dashboardHostname = dashDomain;
        if (webDomain) result.webuiHostname = webDomain;
      }
      if (file) result.hermesUpload = await upload(file,connection,progress);
      return result;
    }
  };
})();
