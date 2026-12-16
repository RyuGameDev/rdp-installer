const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const crypto = require('node:crypto');
const { EventEmitter } = require('node:events');
const { normalizeInstall } = require('../lib/install-options');
const { CHUNK_BYTES, uploadRef } = require('../lib/agent-stack');
const root = path.resolve(__dirname, '..');
const base = {ip:'192.0.2.10',sshPassword:'fixture',enableAgentStack:true};
const credentials = {AccountTag:'a'.repeat(32),TunnelID:'d5219318-5661-4136-8d82-973ab8fc1571',TunnelSecret:Buffer.alloc(32,7).toString('base64')};

test('direct and tunnel provisioning keep secrets out of job metadata and require a scoped tunnel', () => {
  const direct = normalizeInstall(base);
  assert.equal(direct.rdpPassword,'ryudev');
  assert.equal(direct.agentStack.access,'direct');
  assert.equal(direct.agentStack.tunnel,null);
  const tunnel = {webuiAccess:'tunnel',tunnelHostname:'Chat.Example.com',tunnelCredentials:credentials};
  const usingTunnel = normalizeInstall({...base,...tunnel});
  assert.equal(usingTunnel.agentStack.tunnel.hostname,'chat.example.com');
  assert.deepEqual(usingTunnel.agentStack.tunnel.credentials,credentials);
  assert.equal(usingTunnel.tunnelCredentials,undefined);
  for (const invalid of [{webuiPort:3389},{webuiPort:22},{webuiPort:0},{webuiAccess:'fake'},
    {...tunnel,tunnelCredentials:null},{...tunnel,tunnelHostname:'example.com/path'},
    {...tunnel,tunnelCredentials:{...credentials,TunnelID:'bad'}},{hermesTelegramEnabled:true}]) {
    assert.throws(() => normalizeInstall({...base,...invalid}));
  }
  assert.equal(normalizeInstall({...base,enableAgentStack:false,tunnelCredentials:credentials}).agentStack,null);
  assert.throws(() => uploadRef({id:'../dir',size:1,sha256:'c'.repeat(64)}));
});

test('upcloud provider selects direct port 443 by default and rejects Cloudflare tunnel due to port 7844 firewall', () => {
  const upcloud = normalizeInstall({...base, vpsProvider:'upcloud'});
  assert.equal(upcloud.vpsProvider, 'upcloud');
  assert.equal(upcloud.agentStack.access, 'direct');
  assert.equal(upcloud.agentStack.port, 443);
  assert.equal(upcloud.agentStack.tunnel, null);

  // Rejects tunnel mode on UpCloud
  assert.throws(
    () => normalizeInstall({...base, vpsProvider:'upcloud', webuiAccess:'tunnel', tunnelHostname:'chat.example.com', tunnelCredentials:credentials}),
    /Firewall UpCloud Free Trial memblokir outbound port 7844/
  );
  assert.throws(
    () => normalizeInstall({...base, vpsProvider:'upcloud', dashboardAccess:'tunnel', dashboardTunnelHostname:'admin.example.com', dashboardTunnelCredentials:credentials}),
    /Firewall UpCloud Free Trial memblokir outbound port 7844/
  );

  // Allows custom direct port if specified
  const custom = normalizeInstall({...base, vpsProvider:'upcloud', webuiPort:8443});
  assert.equal(custom.agentStack.port, 8443);
  assert.equal(custom.agentStack.access, 'direct');
});

test('upcloud provider supports shared port 443 with SNI subdomains for Dashboard and WebUI', () => {
  const shared = normalizeInstall({
    ...base,
    vpsProvider: 'upcloud',
    dashboardAccess: 'direct',
    webuiAccess: 'direct',
    dashboardAdminIp: '198.51.100.7'
  });
  assert.equal(shared.vpsProvider, 'upcloud');
  assert.equal(shared.agentStack.port, 443);
  assert.equal(shared.agentStack.dashboard.port, 443);
  assert.equal(shared.agentStack.dashboard.hostname, 'dash.192.0.2.10.nip.io');
  assert.equal(shared.agentStack.hostname, 'chat.192.0.2.10.nip.io');

  // Custom subdomains
  const custom = normalizeInstall({
    ...base,
    vpsProvider: 'upcloud',
    dashboardAccess: 'direct',
    webuiAccess: 'direct',
    dashboardAdminIp: '198.51.100.7',
    dashboardHostname: 'my-dash.custom.com',
    webuiHostname: 'my-chat.custom.com'
  });
  assert.equal(custom.agentStack.dashboard.hostname, 'my-dash.custom.com');
  assert.equal(custom.agentStack.hostname, 'my-chat.custom.com');

  // Rejects identical subdomains
  assert.throws(
    () => normalizeInstall({
      ...base,
      vpsProvider: 'upcloud',
      dashboardAccess: 'direct',
      webuiAccess: 'direct',
      dashboardAdminIp: '198.51.100.7',
      dashboardHostname: 'same.custom.com',
      webuiHostname: 'same.custom.com'
    }),
    /Gunakan hostname\/subdomain berbeda/
  );
});

test('two apps support shared, separate and mixed tunnels with independent ports', () => {
  const both = {...base, dashboardAccess:'tunnel',dashboardTunnelHostname:'admin.example.com',
    webuiAccess:'tunnel',tunnelHostname:'chat.example.com',tunnelCredentials:credentials};
  const clientIp = '2001:db8::8';
  const normalize = values => normalizeInstall(values, clientIp);
  const {agentStack} = normalize(both);
  assert.equal(agentStack.dashboard.port, 9119);
  assert.equal(agentStack.port, 8787);
  assert.equal(agentStack.dashboard.adminIp, clientIp);
  assert.deepEqual(agentStack.dashboard.tunnel.credentials, agentStack.tunnel.credentials);
  const second = {...credentials,TunnelID:'48fd7f02-7998-42a4-88c4-fd21890f0749'};
  const separate = normalize({...both,dashboardTunnelCredentials:second});
  assert.equal(separate.dashboardTunnelCredentials,undefined);
  assert.equal(separate.agentStack.dashboard.tunnel.credentials.TunnelID,second.TunnelID);
  for (const [dashboardAccess, webuiAccess] of [['direct','tunnel'],['tunnel','direct'],['direct','direct']]) {
    const stack = normalize({...both,dashboardAdminIp:'198.51.100.7',dashboardTunnelCredentials:second,dashboardAccess,webuiAccess}).agentStack;
    assert.equal(Boolean(stack.dashboard.tunnel),dashboardAccess === 'tunnel');
    assert.equal(Boolean(stack.tunnel),webuiAccess === 'tunnel');
  }
  const otherInput = normalize({...both,tunnelCredentials:undefined,dashboardTunnelCredentials:credentials});
  assert.deepEqual(otherInput.agentStack.tunnel.credentials,credentials);
  assert.equal(normalize({...base,dashboardAccess:'direct',dashboardAdminIp:'198.51.100.7'}).agentStack.dashboard.adminIp,'198.51.100.7');
  assert.equal(normalize(base).agentStack.dashboard,null);
  assert.throws(()=>normalize({...base,dashboardAccess:'direct'}),/IPv4 publik/);
  for (const invalid of [{dashboardPort:8787},{dashboardPort:3389},{dashboardTunnelHostname:'CHAT.EXAMPLE.COM'},
    {tunnelCredentials:null},{dashboardAdminIp:'0.0.0.0/0'},{dashboardTunnelCredentials:{...credentials,TunnelSecret:Buffer.alloc(32,8).toString('base64')}}]) {
    assert.throws(()=>normalize({...both,...invalid}));
  }
});

function formFields() {
  const fields = new Map();
  return id => {
    if (!fields.has(id)) fields.set(id,{
      value:'',checked:false,files:[],validationMessage:'',classList:{add(){},remove(){}},listeners:{},
      addEventListener(event, handler){this.listeners[event]=handler;},
      setCustomValidity(message){this.validationMessage=message;}
    });
    return fields.get(id);
  };
}

test('form preserves the RDP default, retries identical chunks, and saves no migration secrets', async () => {
  const byId = formFields();
  const html = fs.readFileSync(path.join(root,'public/index.html'),'utf8');
  const password = html.match(/<input[^>]+id="rdpPassword"[^>]+>/)[0].match(/value="([^"]+)"/)[1];
  byId('rdpPassword').value = password;
  let saved, payload;
  const parts = [];
  const ctx = vm.createContext({
    document:{getElementById:byId,querySelectorAll:()=>[],querySelector:()=>null},
    crypto:crypto.webcrypto, Blob, window:{addEventListener(){},location:{}},
    FormData:class { get(id){return byId(id).value;} getAll(){return [];} },
    FileReader:class {async readAsDataURL(file){this.result='data:;base64,'+Buffer.from(await file.arrayBuffer()).toString('base64');this.onload();}},
    browserHistory:{start(session){saved=session;return {url:'/console.html?job=test-install'};}},setTimeout(){},
    async fetch(url,req) {
      const body=JSON.parse(req.body);
      if(url==='/api/hermes-upload') {parts.push(body); return {ok:parts.length!==1,status:parts.length===1?502:200};}
      payload=body;
      return {status:200,json:async()=>({success:true})};
    }
  });
  vm.runInContext(fs.readFileSync(path.join(root,'public/agent-stack.js'),'utf8'),ctx);
  vm.runInContext(html.match(/<script>([\s\S]*?)<\/script>/)[1],ctx);
  assert.equal(byId('rdpPassword').value,'ryudev');
  vm.runInContext('genPass()',ctx);
  assert.notEqual(byId('rdpPassword').value,'ryudev');
  byId('rdpPassword').value='edited password';
  byId('enableAgentStack').checked=byId('webuiTunnel').checked=byId('dashboardTunnel').checked=true;
  byId('dashboardPort').value='9119';
  byId('dashboardTunnelHostname').value='admin.example.com';
  byId('webuiPort').value='8787';
  byId('ip').value=base.ip;
  byId('sshPassword').value=base.sshPassword;
  byId('tunnelHostname').value='chat.example.com';
  byId('tunnelCredentials').value='\uFEFF' + JSON.stringify({...credentials,unrelated:'fixture-private'},null,2) + '\n';
  const data=Buffer.alloc(CHUNK_BYTES+54,3); data.writeUInt32LE(0x04034b50);
  byId('hermesBackup').files=[Object.assign(new Blob([data]),{name:'hermes.zip'})];
  assert.match(vm.runInContext('agentStackForm.summary()',ctx),/Dashboard admin\.example\.com.*WebUI chat\.example\.com/);
  await vm.runInContext('submitInstall()',ctx);
  assert.equal(payload.rdpPassword,'edited password');
  assert.deepEqual(parts.map(p=>p.index),[0,0,1]);
  assert.deepEqual(parts[0],parts[1]);
  assert.equal(payload.hermesUpload.sha256,crypto.createHash('sha256').update(data).digest('hex'));
  assert.deepEqual(payload.tunnelCredentials,credentials);
  assert.equal(payload.dashboardAccess,'tunnel');
  assert.equal(payload.dashboardTunnelHostname,'admin.example.com');
  assert.deepEqual(normalizeInstall({...base,...payload},'192.0.2.5').agentStack.dashboard.tunnel.credentials,credentials);
  assert.equal(parts[0].tunnelCredentials,undefined);
  assert.doesNotMatch(JSON.stringify(saved),/TunnelSecret|hermesUpload|tunnelCredentials|chunk|fixture-private/);
});

test('paste and file selection use the editable JSON in each active tunnel field', async () => {
  const byId = formFields();
  const toasts = [];
  const ctx = vm.createContext({Blob,document:{getElementById:byId},window:{addEventListener(){}},showToast:m=>toasts.push(m)});
  const form = vm.runInContext(fs.readFileSync(path.join(root,'public/agent-stack.js'),'utf8')+'\nagentStackForm',ctx);
  byId('enableAgentStack').checked=byId('dashboardTunnel').checked=byId('webuiTunnel').checked=true;
  byId('dashboardPort').value='9119'; byId('webuiPort').value='8787';
  byId('dashboardTunnelHostname').value='admin.example.com'; byId('tunnelHostname').value='chat.example.com';
  const text = byId('dashboardTunnelCredentials');
  const file = byId('dashboardTunnelCredentialsFile');
  function paste(value) { text.value=value; text.listeners.input(); }
  function pick(blob) { file.files=[blob]; return file.listeners.change(); }
  const original = JSON.stringify(credentials,null,2);
  const other = {...credentials,TunnelID:'48fd7f02-7998-42a4-88c4-fd21890f0749'};
  await pick(Object.assign(new Blob([original]),{name:'creds.json'}));
  assert.equal(text.value,original);
  let payload = await form.read({});
  assert.deepEqual(normalizeInstall({...base,...payload},'192.0.2.8').agentStack.tunnel.credentials,credentials);
  byId('tunnelCredentials').value=JSON.stringify(credentials);
  paste(JSON.stringify(other));
  payload=await form.read({});
  assert.equal(payload.dashboardTunnelCredentials.TunnelID,other.TunnelID);
  assert.equal(payload.tunnelCredentials.TunnelID,credentials.TunnelID);
  for (const value of ['{"TunnelSecret":"private-fixture",','null','{"TunnelID":"x"}','x'.repeat(16385)]) {
    paste(value);
    assert.throws(()=>form.summary(), err=>err.message.includes('Dashboard') && !err.message.includes('private-fixture'));
    await assert.rejects(()=>form.read({}));
  }
  let finishRead;
  const pending=pick({name:'slow.json',size:100,text:()=>new Promise(resolve=>{finishRead=resolve;})});
  assert.throws(()=>form.summary(),/selesai dibaca/);
  paste(JSON.stringify(other));
  finishRead(original); await pending;
  assert.equal((await form.read({})).dashboardTunnelCredentials.TunnelID,other.TunnelID);
  await pick({name:'large.json',size:16385});
  assert.throws(()=>form.summary(),/16 KiB/);
  assert.equal(toasts.length,1);
  byId('dashboardTunnel').checked=false;
  assert.equal((await form.read({})).dashboardTunnelCredentials,undefined);
  byId('dashboardTunnel').checked=true;
  paste(''); byId('tunnelCredentials').value='';
  assert.throws(()=>form.summary(),/Tempel JSON/);
});

test('upload API validates references and writes a bounded chunk to the authenticated VPS',async()=>{
  let opened=0, command, transferred;
  class Client extends EventEmitter {
    connect(config){opened++;assert.equal(config.host,base.ip);this.emit('ready');}
    exec(cmd,cb){command=cmd;const stream=new EventEmitter();stream.end=bytes=>{transferred=bytes;stream.emit('close',0);};cb(null,stream);}
    end(){}
  }
  const file=path.join(root,'api/hermes-upload.js');
  const mod={exports:{}};
  vm.runInNewContext(fs.readFileSync(file,'utf8'),{module:mod,Buffer,setTimeout,clearTimeout,
    require:id=>id==='ssh2'?{Client}:require(path.resolve(path.dirname(file),id))});
  const ref={id:'a'.repeat(32),size:4,sha256:'0'.repeat(64)};
  const response=()=>({code:200,setHeader(){},status(n){this.code=n;return this;},json(data){this.data=data;}});
  for(const body of [{upload:{...ref,id:'../no'}},{index:1},{chunk:'invalid'}]){
    const res=response();await mod.exports({method:'POST',body:{...base,upload:ref,index:0,chunk:'dGVzdA==',...body}},res);assert.equal(res.code,400);
  }
  assert.equal(opened,0);
  const res=response();await mod.exports({method:'POST',body:{...base,upload:ref,index:0,chunk:'dGVzdA=='}},res);
  assert.equal(res.code,200);assert.equal(transferred.toString(),'test');
  assert.ok(command.includes('umask 077'));assert.ok(command.includes('chunk-0'));
  assert.doesNotMatch(command,/dGVzdA|fixture/);
});

test('provider selector lives inside Hermes options and only activates when Hermes is checked', async () => {
  const html = fs.readFileSync(path.join(root, 'public/index.html'), 'utf8').replace(/\r\n/g, '\n');
  const [beforeAgent, agentSection] = html.split('<fieldset class="agent-options" id="agentOptions" hidden disabled>');
  assert.doesNotMatch(beforeAgent, /id="providerList"|name="vpsProvider"|Target Provider VPS/);
  assert.match(agentSection, /^[\s\S]*?<fieldset[^>]+id="agentProviderOptions"[\s\S]*?id="providerList"[\s\S]*?id="upcloudSniOptions"/);
  assert.match(beforeAgent, /<span class="num">2<\/span>\s*<span>Pilih Edisi Windows<\/span>/);
  assert.match(beforeAgent, /<span class="num">6<\/span>\s*<span>Akses SSH Windows<\/span>/);

  const byId = formFields();
  byId('ip').value = base.ip;
  byId('sshPassword').value = base.sshPassword;
  byId('rdpPassword').value = 'ryudev';
  byId('rdpPort').value = '3389';
  byId('windowsSshPort').value = '22';
  byId('dashboardPort').value = '443';
  byId('webuiPort').value = '443';
  let payload;
  const ctx = vm.createContext({
    document: {
      getElementById: byId,
      querySelectorAll: () => [],
      querySelector: sel => sel === 'input[name="vpsProvider"]:checked' ? {value: 'upcloud'} : null
    },
    crypto: crypto.webcrypto, Blob, window: {addEventListener(){}, location:{}},
    FormData: class { get(id){return byId(id).value;} getAll(){return [];} },
    developerTools: {labels(){return [];}},
    browserHistory: {start(){return {url:'/console.html?job=test'};}}, setTimeout(){},
    async fetch(_url, req) { payload = JSON.parse(req.body); return {status:200, json:async()=>({success:true})}; }
  });
  vm.runInContext(fs.readFileSync(path.join(root, 'public/agent-stack.js'), 'utf8'), ctx);
  vm.runInContext(html.match(/<script>([\s\S]*?)<\/script>/)[1], ctx);

  byId('enableAgentStack').checked = false;
  vm.runInContext('showConfirmModal()', ctx);
  assert.equal(byId('sumProviderRow').hidden, true);
  await vm.runInContext('submitInstall()', ctx);
  assert.equal(payload.vpsProvider, 'standard');

  byId('enableAgentStack').checked = true;
  vm.runInContext('showConfirmModal()', ctx);
  assert.equal(byId('sumProviderRow').hidden, false);
  assert.equal(byId('sumProvider').textContent, 'UpCloud (Khusus Free Trial)');
  await vm.runInContext('submitInstall()', ctx);
  assert.equal(payload.vpsProvider, 'upcloud');
});
