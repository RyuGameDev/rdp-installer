const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const net = require('node:net');
const tls = require('node:tls');
const { EventEmitter } = require('node:events');
const { spawnSync } = require('node:child_process');
const { publicLogs } = require('../lib/public-logs');
const { normalizeInstall, shellQuote } = require('../lib/install-options');
const { checkRdpReady } = require('../lib/rdp-ready');
const { createNotification, notificationSettings, readNotificationTicket } = require('../lib/notifications');
const root = path.resolve(__dirname, '..');
const body = { ip:'192.0.2.10', sshPassword:'local-test', rdpUser:'RyuTest', rdpPassword:'testing!123' };

function load(name, mocks = {}, globals = {}) {
  const filename = path.join(root, name);
  const module = { exports:{} };
  vm.runInNewContext(fs.readFileSync(filename,'utf8'), {
    module, require: id => mocks[id] || require(id.startsWith('.') ? path.resolve(path.dirname(filename),id) : id),
    Buffer, setTimeout, clearTimeout, URL, Date, process: {env:{}}, ...globals
  });
  return module.exports;
}

function response() {
  return { headers:{}, code:200, setHeader(k,v){this.headers[k]=v;}, status(n){this.code=n;return this;}, json(data){this.data=data;return this;}, end(){} };
}

test('public logs never contain raw URLs, credentials, commands, or unrecognized lines', () => {
  const raw = [
    'Password : testing!123', 'Username : RyuTest', '--password="testing!123"',
    'Download: https://private.example/file.iso?signature=secret',
    'Downloading //cdn.example/test.iso', 'ERROR from ftp://user:pass@server/a.iso',
    'https://api.telegram.org/bot123:SECRET/sendMessage', 'www.private.example',
    'RANDOM PASSWORD WITH NO LABEL', '[RDP_INSTALL_FAILED]'
  ].join('\n');
  const result = publicLogs(raw);
  assert.ok(result.length >= 2);
  assert.doesNotMatch(JSON.stringify(result), /https?|ftp|private|secret|testing|RyuTest|PASSWORD|telegram|www\./i);
});

test('ISO warnings survive reboot and stay scoped to one install without suggesting RDP readiness', async () => {
  const { createIsoReport } = require('../lib/iso-events');
  const report = createIsoReport({PUBLIC_BASE_URL:'https://installer.example.test'});
  assert.equal(createIsoReport({}),null);
  assert.equal(createIsoReport({PUBLIC_BASE_URL:'http://example.test'}),null);
  const poll = load('api/poll.js',{
    '../lib/rdp-ready': {...require('../lib/rdp-ready'),checkRdpReady:async()=>false}
  });
  async function send(body, status=200) {
    const res=response();
    await poll({method:'POST',body},res);
    assert.equal(res.code,status);
    return res.data;
  }
  const read = {ip:'192.0.2.10',isoReportId:report.id};
  const write = {isoReport:'FALLBACK',key:report.key};
  await send({...write,isoReport:'DONE'},400);
  await send({...write,key:'wrong'},400);
  await send({...write,key:report.id});
  assert.equal((await send(read)).logs.length, 0);
  await send(write);
  await send(write);
  const warning = await send(read);
  assert.equal(warning.status,'WAITING_RDP');
  assert.equal(warning.logs.length,1);
  assert.equal(warning.logs[0].type,'warn');
  assert.match(warning.logs[0].text,/Microsoft.*26200\.6584/);
  await send({...write,isoReport:'STOP11'});
  const failure=await send(read);
  assert.equal(failure.status,'ERROR');
  assert.equal(failure.rdpReady,false);
  assert.equal(failure.logs[1].type,'error');
  assert.doesNotMatch(JSON.stringify(failure),/https|\.iso|[a-f0-9]{64}/);
  const stopped = publicLogs('[RDP_ISO_STOP10] gagal https://example.test/secret.iso\n[RDP_INSTALL_FAILED]');
  assert.equal(stopped.length,1);
  assert.match(stopped[0].text,/Windows 10/);
  assert.doesNotMatch(stopped[0].text,/https|secret/);
});

test('defaults and explicit opt-outs apply equally to backend requests; reject shell/control inputs', () => {
  const result = normalizeInstall(body);
  assert.equal(result.enableSsh, true);
  assert.equal(result.disableWindowsUpdate, true);
  assert.equal(normalizeInstall({...body, enableSsh:false,disableWindowsUpdate:false}).enableSsh, false);
  assert.equal(normalizeInstall({...body, disableWindowsUpdate:false}).disableWindowsUpdate, false);
  for (const invalid of [{rdpUser:'bad\nuser'}, {rdpUser:'user;command'}, {rdpPort:0}, {windowsSshPort:3389}, {ip:'127.0.0.1'}, {rdpPassword:'abc\n123'}]) {
    assert.throws(() => normalizeInstall({...body,...invalid}));
  }
  assert.equal(shellQuote("x'$(whoami)`test`"), "'x'\\''$(whoami)`test`'");
});

test('notification ticket is authenticated, expires, hides the password, and uses only server configuration', () => {
  const env = { TELEGRAM_BOT_TOKEN:'123456:abcdefghijklmnopqrstuvwxyz_123', TELEGRAM_CHAT_ID:'-10012345', PUBLIC_BASE_URL:'https://example.test' };
  const settings = notificationSettings(env);
  const notification = createNotification(normalizeInstall(body), env);
  assert.equal(notification.notifyUrl,'https://example.test/api/notify-ready');
  assert.doesNotMatch(notification.notifyTicket,/testing!123|RyuTest|abcdefghijklmnopqrstuvwxyz/);
  const job = readNotificationTicket(notification.notifyTicket,settings);
  assert.equal(job.rdpPassword,body.rdpPassword);
  assert.equal(job.rdpUser,body.rdpUser);
  const defaultJob = readNotificationTicket(createNotification(normalizeInstall({...body,rdpPassword:'ryudev'}),env).notifyTicket,settings);
  assert.equal(defaultJob.rdpPassword,'ryudev');
  const data = Buffer.from(notification.notifyTicket,'base64url');
  data[30] ^= 1;
  assert.throws(() => readNotificationTicket(data.toString('base64url'),settings));
  assert.throws(() => readNotificationTicket(notification.notifyTicket,{...settings,botToken:settings.botToken+'x'}));
  assert.equal(createNotification(body,{}).notifyTicket,'');
  assert.throws(() => notificationSettings({...env,PUBLIC_BASE_URL:'http://example.test'}));
  const fakeNow = Object.assign(function(){}, {now:()=>Date.now()+8*86400000});
  const delayed = load('lib/notifications.js',{}, {Date:fakeNow});
  assert.throws(() => delayed.readNotificationTicket(notification.notifyTicket,settings));
});

test('Telegram callback rejects invalid tickets and waits for verified RDP before sending', async () => {
  let valid = false, ready = false, sends = 0, probes = 0, sshProbes = 0, lastSsh = null, currentId = 'fixture-id';
  const handler = load('api/notify-ready.js', {
    '../lib/notifications': {
      notificationSettings:()=>({}), readNotificationTicket:()=>{if(!valid)throw Error();return {...body,id:currentId,enableSsh:true};},
      sendReadyNotification:async(_job,_settings,sshReady)=>{sends++; lastSsh=sshReady;}
    },
    '../lib/rdp-ready':{checkRdpReady:async()=>{probes++;return ready;}},
    '../lib/windows-ssh':{checkWindowsSsh:async()=>{sshProbes++;return true;}}
  });
  let res=response();
  await handler({method:'POST',body:{ticket:'bad'}},res);
  assert.equal(res.code,403); assert.equal(probes,0); assert.equal(sends,0);
  valid=true;
  res=response(); await handler({method:'POST',body:{ticket:'valid'}},res);
  assert.equal(res.data.ready,false); assert.equal(sends,0); assert.equal(sshProbes,0);
  ready=true;
  res=response(); await handler({method:'POST',body:{ticket:'valid',sshServiceReady:false}},res);
  assert.equal(res.data.sent,true); assert.equal(sends,1); assert.equal(sshProbes,0); assert.equal(lastSsh,false);
  currentId='fixture-ssh-id';
  res=response(); await handler({method:'POST',body:{ticket:'valid-ssh'}},res);
  assert.equal(res.data.sent,true); assert.equal(sends,2); assert.equal(sshProbes,1); assert.equal(lastSsh,true);
  assert.doesNotMatch(JSON.stringify(res),/testing!123|RyuTest/);
});

test('concurrent or repeated callbacks share a send, and a failed send can retry', async () => {
  let sends = 0;
  let fail = true;
  const handler = load('api/notify-ready.js', {
    '../lib/notifications': {
      notificationSettings: () => ({}),
      readNotificationTicket: id => ({...body, id}),
      sendReadyNotification: async () => {
        sends++;
        await new Promise(setImmediate);
        if (fail) throw new Error('offline');
      }
    },
    '../lib/rdp-ready': {checkRdpReady: async () => true}
  });
  async function post(ticket) {
    const res = response();
    await handler({method:'POST', body:{ticket}}, res);
    return res;
  }
  const failed = await Promise.all([post('one'), post('one')]);
  assert.ok(failed.every(res => res.code === 503 && res.data.sent === false));
  assert.equal(sends, 1);
  fail = false;
  const retried = await Promise.all([post('one'), post('one')]);
  assert.ok(retried.every(res => res.code === 200 && res.data.sent === true));
  assert.equal((await post('one')).data.sent, true);
  assert.equal(sends, 2);
  assert.equal((await post('another')).data.sent, true);
  assert.equal(sends, 3);
});

test('Telegram sends credentials only to the configured chat and does not expose upstream failures', async () => {
  let request;
  let telegramOk = true;
  const notifications = load('lib/notifications.js',{},{
    AbortSignal, fetch:async(url,options)=>{request={url,body:JSON.parse(options.body)};return {ok:telegramOk,json:async()=>({ok:telegramOk,description:'secret'})};}
  });
  await notifications.sendReadyNotification({...body,rdpPort:3390,id:'test-id',enableSsh:true,windowsSshPort:2222,osName:'Windows 10 Pro (Original)'},
    {botToken:'token-from-server',chatId:'fixed-admin'},true,{cpu:'4 vCPU',ram:'8 GB RAM',disk:'80 GB'});
  assert.equal(request.body.chat_id,'fixed-admin');
  assert.match(request.body.text,/RDP siap di:/);
  assert.match(request.body.text,/OS: Windows 10 Pro \(Original\)/);
  assert.match(request.body.text,/Spesifikasi: CPU: 4 vCPU \| RAM: 8 GB RAM \| Storage: 80 GB/);
  assert.match(request.body.text,/^Host: 192\.0\.2\.10:3390\nUsername: RyuTest\nPassword: testing!123$/m);
  assert.match(request.body.text,/SSH: 192\.0\.2\.10:2222 \(akun dan password sama dengan RDP\)/);
  assert.ok(request.body.text.endsWith('ID instalasi: test-id'));
  assert.equal(request.body.protect_content,true);

  await notifications.sendReadyNotification({...body,rdpPassword:'ryudev',rdpPort:3389,id:'default-id',enableSsh:true,windowsSshPort:22},
    {botToken:'token-from-server',chatId:'fixed-admin'},false);
  assert.match(request.body.text,/^RDP siap di:\nHost: 192\.0\.2\.10:3389\nUsername: RyuTest\nPassword: ryudev$/m);
  assert.match(request.body.text,/SSH: belum terverifikasi; periksa konfigurasi melalui RDP\./);

  const env = {TELEGRAM_BOT_TOKEN:'123456:abcdefghijklmnopqrstuvwxyz_123',TELEGRAM_CHAT_ID:'12345678',PUBLIC_BASE_URL:'https://example.test'};
  const settings = notifications.notificationSettings(env);
  const upcloudTicket = notifications.createNotification({
    ...normalizeInstall({...body,rdpPassword:'ryudev',vpsProvider:'upcloud',enableAgentStack:true,dashboardAccess:'direct',dashboardAdminIp:'198.51.100.7',webuiAccess:'direct'}),
    chatId:'999999', botToken:'attacker', osName:'Windows 11 Pro'
  }, env).notifyTicket;
  const upcloudJob = notifications.readNotificationTicket(upcloudTicket, settings);
  await notifications.sendReadyNotification(upcloudJob, settings, false);
  assert.equal(request.body.chat_id, '12345678');
  assert.match(request.body.text, /Provider: UpCloud \(Khusus Free Trial\)/);
  assert.match(request.body.text, /Host: 192\.0\.2\.10:3389\nUsername: RyuTest\nPassword: ryudev/);
  assert.match(request.body.text, /Hermes WebUI: https:\/\/chat\.192\.0\.2\.10\.nip\.io/);
  assert.match(request.body.text, /Hermes Dashboard: https:\/\/dash\.192\.0\.2\.10\.nip\.io/);

  telegramOk = false;
  await assert.rejects(() => notifications.sendReadyNotification(upcloudJob, settings, false), /^Error: Notification unavailable$/);
});

test('poll API forwards safe summaries, never infers ready from elapsed time, and requires TLS readiness', async () => {
  let ready=false, connect=true, ssh=true, raw='Downloading https://secret.example/windows.iso\nPassword: testing!123';
  class FakeClient extends EventEmitter {
    connect(){queueMicrotask(()=>this.emit(connect?'ready':'error',new Error('https://secret.example')));}
    end(){}
    exec(command,callback){const stream=new EventEmitter();callback(null,stream);queueMicrotask(()=>{stream.emit('data',Buffer.from(raw));stream.emit('close');});}
  }
  const handler=load('api/poll.js',{
    ssh2:{Client:FakeClient}, '../lib/windows-ssh':{checkWindowsSsh:async()=>ssh},
    '../lib/rdp-ready':{...require('../lib/rdp-ready'),checkRdpReady:async()=>ready}
  });
  let res=response();
  await handler({method:'POST',body:{...body,enableSsh:true}},res);
  assert.equal(res.data.rdpReady,false);
  assert.doesNotMatch(JSON.stringify(res),/https|secret|testing!123/);
  connect=false;
  res=response(); await handler({method:'POST',body:{...body,startTime:Date.now()-86400000}},res);
  assert.equal(res.data.status,'WAITING_RDP'); assert.equal(res.data.rdpReady,false);
  ready=true;
  res=response(); await handler({method:'POST',body:{...body,enableSsh:true}},res);
  assert.equal(res.data.status,'DONE'); assert.equal(res.data.rdpReady,true); assert.equal(res.data.sshReady,true);
});

test('actual socket probe rejects an open non-RDP port, invalid negotiation, and absent TLS', async t => {
  for (const reply of [null,Buffer.from('HTTP/1.1 200 OK\r\n\r\n'),Buffer.from('030000130ed000001234000300080001000000','hex'),Buffer.from('030000130ed000001234000200080002000000','hex')]) {
    const sockets=new Set();
    const server=net.createServer(socket=>{sockets.add(socket);socket.on('error',()=>{});socket.once('data',()=>{if(reply)socket.write(reply);});});
    await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
    assert.equal(await checkRdpReady('127.0.0.1',server.address().port,180),false);
    for(const socket of sockets)socket.destroy();
    await new Promise(resolve=>server.close(resolve));
  }
});

test('actual RDP negotiation and TLS handshake succeed with fragmented TCP response', async t => {
  const directory=fs.mkdtempSync(path.join(os.tmpdir(),'rdp-tls-test-'));
  t.after(()=>fs.rmSync(directory,{recursive:true,force:true}));
  const openssl=process.platform==='win32'?'C:/Program Files/Git/usr/bin/openssl.exe':'openssl';
  const certificate=spawnSync(openssl,['req','-x509','-newkey','rsa:2048','-nodes','-keyout','key.pem','-out','cert.pem','-days','1','-subj','/CN=localhost'],{cwd:directory,encoding:'utf8'});
  assert.equal(certificate.status,0,certificate.stderr);
  const context=tls.createSecureContext({key:fs.readFileSync(path.join(directory,'key.pem')),cert:fs.readFileSync(path.join(directory,'cert.pem'))});
  const sockets=new Set();
  const server=net.createServer(socket=>{
    sockets.add(socket); socket.on('error',()=>{});
    socket.once('data',request=>{
      assert.equal(request[5],0xe0);
      const reply=Buffer.from('030000130ed000001234000200080002000000','hex');
      socket.write(reply.subarray(0,7));
      setTimeout(()=>{
        socket.write(reply.subarray(7));
        const secure=new tls.TLSSocket(socket,{isServer:true,secureContext:context});
        secure.on('error',()=>{});
      },10);
    });
  });
  await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
  t.after(()=>{for(const socket of sockets)socket.destroy();server.close();});
  assert.equal(await checkRdpReady('127.0.0.1',server.address().port,2000),true);
});

function browserHarness(options = {}) {
  const html=fs.readFileSync(path.join(root,'public/console.html'),'utf8');
  const elements=new Map();
  function element() {
    const classes=new Set();
    return {textContent:'-',style:{},hidden:false,children:[],attributes:{},
      classList:{add(...items){items.forEach(x=>classes.add(x));},remove(...items){items.forEach(x=>classes.delete(x));},contains:x=>classes.has(x),toggle(x,on){if(on)classes.add(x);else classes.delete(x);}},
      appendChild(child){this.children.push(child);},setAttribute(k,v){this.attributes[k]=v;},removeAttribute(k){delete this.attributes[k];},
      getBoundingClientRect(){return {left:0,width:120};},scrollIntoView(options){this.lastScroll=options;}
    };
  }
  const nodes=Array.from({length:5},(_,i)=>Object.assign(element(),{getBoundingClientRect(){return {left:i*150,width:120};}}));
  const separators=Array.from({length:4},element);
  const wrap={scrollLeft:0,clientWidth:300,lastScroll:null,getBoundingClientRect(){return {left:0};},scrollTo(value){this.lastScroll=value;}};
  const legacy={...body,rdpPort:3389,enableGpu:false,osName:'Windows',startTime:Date.now()};
  const local=options.local || new Map(), tab=options.tab || new Map([['rdp_session',JSON.stringify(legacy)]]);
  const storage = store => ({get length(){return store.size;}, key:i=>Array.from(store.keys())[i],
    getItem:k=>store.get(k)??null, setItem:(k,v)=>store.set(k,v), removeItem:k=>store.delete(k)});
  const context=vm.createContext({
    Date,Set,JSON,document:{getElementById(id){if(!elements.has(id))elements.set(id,element());return elements.get(id);},
      querySelectorAll(selector){return selector==='.step-node'?nodes:separators;},querySelector(){return wrap;},createElement:element},
    window:{matchMedia:()=>({matches:false}),location:{search:options.search || '', hash:''},history:{replaceState(){}},
      localStorage:storage(local),sessionStorage:storage(tab)},
    URLSearchParams,crypto:require('node:crypto').webcrypto,setInterval:()=>1,clearInterval(){},setTimeout(){},
    fetch:options.fetch || (()=>new Promise(()=>{}))
  });
  for(const file of ['developer-tools','install-events','install-history'])
    vm.runInContext(fs.readFileSync(path.join(root,'public',file+'.js'),'utf8'),context);
  vm.runInContext(html.match(/<script>([\s\S]*?)<\/script>/)[1],context);
  return {context,elements,wrap,nodes,html};
}

test('console keeps credentials empty until verified readiness and scrolls only its stepper', () => {
  const ui=browserHarness();
  vm.runInContext("updateStepStatus('RAM_BOOT'); updateStepStatus('WAITING_RDP')",ui.context);
  assert.equal(ui.elements.get('statusBadge').textContent,'Menunggu respons RDP');
  assert.equal(ui.nodes[1].attributes['aria-current'],'step');
  assert.equal(ui.nodes[3].attributes['aria-current'],undefined);
  for (const status of ['CONNECTING','RAM_BOOT','DOWNLOADING_OS','INSTALLING_OS','ERROR','DONE']) {
    vm.runInContext(`updateStepStatus('${status}', false)`,ui.context);
    assert.equal(ui.elements.get('rdpCard').classList.contains('show'),false);
    assert.equal(ui.elements.get('rdpPass').textContent,'-');
  }
  vm.runInContext("updateStepStatus('DONE', true)",ui.context);
  assert.equal(ui.elements.get('rdpCard').classList.contains('show'),true);
  assert.equal(ui.elements.get('rdpPass').textContent,'testing!123');
  assert.ok(ui.wrap.lastScroll.left>0);
  assert.equal(ui.nodes[4].attributes['aria-current'],'step');
  vm.runInContext("updateStepStatus('ERROR', false)",ui.context);
  assert.equal(ui.elements.get('rdpPass').textContent,'-');
  assert.doesNotMatch(ui.html,/ram-notice-banner|notice-icon/);
  const form=fs.readFileSync(path.join(root,'public/index.html'),'utf8');
  assert.match(form,/tunnelCredentials/);
  assert.doesNotMatch(form,/hermesTelegramToken|9router/i);
  assert.doesNotMatch(form,/TELEGRAM_BOT_TOKEN|TELEGRAM_CHAT_ID|notifyTicket|telegram-private|privateDeliveryPanel|Hubungkan browser/i);
});

test('a reopened console restores last activity, polls without saved secrets, and rechecks readiness', async () => {
  const local=new Map();
  const first=browserHarness({local,fetch:async()=>({ok:true,json:async()=>({status:'RAM_BOOT',rdpReady:false,
    logs:[{text:'Installer meminta VPS reboot. Menunggu Windows.'},{text:'https://secret.example/raw'}]})})});
  await new Promise(setImmediate);
  const id=vm.runInContext('job.id',first.context);
  const progressText=first.elements.get('logList').children.map(el=>el.innerHTML);
  assert.equal(progressText.length,2);
  assert.doesNotMatch(JSON.stringify([...local]),/test-only|local-test|testing!123|secret\.example|sshPassword|rdpPassword|sshKey/);
  let complete,request;
  const restored=browserHarness({local,tab:new Map(),search:'?job='+id,fetch:async(url,opts)=>{
    request=JSON.parse(opts.body);
    return new Promise(resolve=>{complete=resolve;});
  }});
  assert.equal(restored.elements.get('statusBadge').textContent,'2. Masuk RAM Engine · tersimpan');
  assert.deepEqual(restored.elements.get('logList').children.map(el=>el.innerHTML),progressText);
  assert.equal(restored.elements.get('log').lastScroll.block, 'start');
  assert.equal(restored.elements.get('rdpPass').textContent,'-');
  assert.equal(request.ip,body.ip);
  assert.equal(Object.hasOwn(request,'sshKey') || Object.hasOwn(request,'rdpPassword'),false);
  complete({ok:true,json:async()=>({status:'DONE',rdpReady:true,logs:[]})});
  await new Promise(setImmediate);
  assert.equal(restored.elements.get('rdpCard').classList.contains('show'),true);
  assert.equal(restored.elements.get('copyRdpPass').hidden,true);
  assert.match(restored.elements.get('rdpPass').textContent,/password yang dipilih/);
  const again=browserHarness({local,tab:new Map(),search:'?job='+id});
  assert.match(again.elements.get('statusBadge').textContent,/tersimpan/);
  assert.equal(again.elements.get('rdpCard').classList.contains('show'),false);
});
