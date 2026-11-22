const agentStackForm = (() => {
  const field = id => document.getElementById(id);
  const chunkSize = 2 * 1024 * 1024;
  const hex = bytes => Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('');
  const apps = [
    {name:'Dashboard', prefix:'dashboard', options:'dashboardTunnelOptions', help:'dashboardDirectHelp', hostname:'dashboardTunnelHostname', credentials:'dashboardTunnelCredentials'},
    {name:'WebUI', prefix:'webui', options:'tunnelOptions', help:'directHelp', hostname:'tunnelHostname', credentials:'tunnelCredentials'}
  ];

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
  ['enableAgentStack','dashboardDirect','dashboardTunnel','webuiDirect','webuiTunnel'].forEach(id => field(id).addEventListener('change', update));
  window.addEventListener('pageshow', update);
  update();

  function choices() {
    const ports = new Set([Number(field('rdpPort').value)]);
    if (field('enableSsh').checked) ports.add(Number(field('windowsSshPort').value));
    const endpoints = apps.map(app => {
      const port = Number(field(app.prefix + 'Port').value);
      if (!Number.isInteger(port) || port < 1 || port > 65535 || ports.has(port)) {
        throw Error('Gunakan port berbeda untuk Dashboard, WebUI, RDP dan SSH Windows.');
      }
      ports.add(port);
      if (!field(app.prefix + 'Tunnel').checked) return {app,port,access:'direct'};
      const hostname = field(app.hostname).value.trim().toLowerCase();
      if (hostname.length > 253 || !/^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(hostname)) throw Error('Periksa hostname ' + app.name + '.');
      const credentials = field(app.credentials).files[0];
      if (credentials && (!credentials.name.toLowerCase().endsWith('.json') || credentials.size > 16384)) throw Error('Pilih JSON kredensial named tunnel untuk ' + app.name + '.');
      return {app,port,access:'tunnel',hostname,credentials};
    });
    const tunnels = endpoints.filter(endpoint => endpoint.access === 'tunnel');
    if (tunnels.length && !tunnels.some(endpoint => endpoint.credentials)) throw Error('Unggah JSON kredensial named tunnel Cloudflare.');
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
        if (!credentials) continue;
        let json;
        try { json = JSON.parse((await credentials.text()).replace(/^\uFEFF/,'')); }
        catch { throw Error('File kredensial Cloudflare bukan JSON yang valid.'); }
        if (!json?.TunnelID || !json?.AccountTag || !json?.TunnelSecret) {
          throw Error('Gunakan JSON named tunnel yang memuat TunnelID, AccountTag dan TunnelSecret.');
        }
        result[app.credentials] = json;
      }
      if (file) result.hermesUpload = await upload(file,connection,progress);
      return result;
    }
  };
})();
