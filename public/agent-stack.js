const agentStackForm = (() => {
  const field = id => document.getElementById(id);
  const chunkSize = 2 * 1024 * 1024;
  const hex = bytes => Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('');

  function update() {
    const enabled = field('enableAgentStack').checked;
    const tunnel = field('webuiTunnel').checked;
    for (const [id, active] of [['agentOptions', enabled], ['tunnelOptions', enabled && tunnel]]) {
      field(id).hidden = field(id).disabled = !active;
    }
    field('directHelp').hidden = tunnel;
  }
  ['enableAgentStack','webuiDirect','webuiTunnel'].forEach(id => field(id).addEventListener('change', update));
  window.addEventListener('pageshow', update);
  update();

  function choices() {
    const port = Number(field('webuiPort').value);
    if (!Number.isInteger(port) || port < 1 || port > 65535 || port === Number(field('rdpPort').value) ||
        (field('enableSsh').checked && port === Number(field('windowsSshPort').value))) throw Error('Periksa port dashboard, RDP dan SSH Windows.');
    const file = field('hermesBackup').files[0];
    if (file && (!file.name.toLowerCase().endsWith('.zip') || file.size < 22 || file.size > 64*1024*1024)) throw Error('Pilih ZIP Hermes maksimal 64 MiB.');
    if (!field('webuiTunnel').checked) return {port, file, access:'direct'};
    const hostname = field('tunnelHostname').value.trim().toLowerCase();
    const credentials = field('tunnelCredentials').files[0];
    if (!hostname || !credentials || !credentials.name.toLowerCase().endsWith('.json') || credentials.size > 16384) {
      throw Error('Isi hostname dan unggah JSON kredensial named tunnel Cloudflare.');
    }
    return {port,file,access:'tunnel',hostname,credentials};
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
      const {access,port,file,hostname} = choices();
      return (access === 'tunnel' ? hostname : 'HTTPS port ' + port) + (file ? ' · pulihkan backup' : '');
    },
    async read(connection, progress = () => {}) {
      if (!field('enableAgentStack').checked) return {enableAgentStack:false};
      const {access,port,file,hostname,credentials} = choices();
      const result = {enableAgentStack:true,webuiAccess:access,webuiPort:port};
      if (credentials) {
        try { result.tunnelCredentials = JSON.parse((await credentials.text()).replace(/^\uFEFF/,'')); }
        catch { throw Error('File kredensial Cloudflare bukan JSON yang valid.'); }
        if (!result.tunnelCredentials?.TunnelID || !result.tunnelCredentials?.AccountTag || !result.tunnelCredentials?.TunnelSecret) {
          throw Error('Gunakan JSON named tunnel yang memuat TunnelID, AccountTag dan TunnelSecret.');
        }
        result.tunnelHostname = hostname;
      }
      if (file) result.hermesUpload = await upload(file,connection,progress);
      return result;
    }
  };
})();
