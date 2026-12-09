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

test('notification ticket is authenticated, expires and contains no credentials', () => {
  const env = { TELEGRAM_BOT_TOKEN:'123456:abcdefghijklmnopqrstuvwxyz_123', TELEGRAM_CHAT_ID:'-10012345', PUBLIC_BASE_URL:'https://example.test' };
  const settings = notificationSettings(env);
  const notification = createNotification(normalizeInstall(body), env);
  assert.equal(notification.notifyUrl,'https://example.test/api/notify-ready');
  assert.doesNotMatch(notification.notifyTicket,/testing!123|RyuTest|abcdefghijklmnopqrstuvwxyz/);
  const job = readNotificationTicket(notification.notifyTicket,settings);
  assert.equal(job.rdpPassword,undefined);
  assert.equal(job.rdpUser,undefined);
  assert.equal(job.includeHost,true);
  assert.equal(readNotificationTicket(createNotification({...body,rdpPassword:'ryudev'},env).notifyTicket,settings).includeHost,false);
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
  let valid = false, ready = false, sends = 0, probes = 0;
  const handler = load('api/notify-ready.js', {
    '../lib/notifications': {
      notificationSettings:()=>({}), readNotificationTicket:()=>{if(!valid)throw Error();return {...body,enableSsh:true};},
      sendReadyNotification:async()=>{sends++;}
    },
    '../lib/rdp-ready':{checkRdpReady:async()=>{probes++;return ready;}},
    '../lib/windows-ssh':{checkWindowsSsh:async()=>false}
  });
  let res=response();
  await handler({method:'POST',body:{ticket:'bad'}},res);
  assert.equal(res.code,403); assert.equal(probes,0); assert.equal(sends,0);
  valid=true;
  res=response(); await handler({method:'POST',body:{ticket:'valid'}},res);
  assert.equal(res.data.ready,false); assert.equal(sends,0);
  ready=true;
  res=response(); await handler({method:'POST',body:{ticket:'valid'}},res);
  assert.equal(res.data.sent,true); assert.equal(sends,1);
  assert.doesNotMatch(JSON.stringify(res),/testing!123|RyuTest/);
});

test('admin notification contains status without user credentials, even for an old ticket', async () => {
  let request;
  const notifications = load('lib/notifications.js',{},{
    AbortSignal, fetch:async(url,options)=>{request={url,body:JSON.parse(options.body)};return {ok:true,json:async()=>({ok:true})};}
  });
  await notifications.sendReadyNotification({...body,includeHost:true,rdpPort:3390,id:'test-id',enableSsh:true,windowsSshPort:2222,osName:'Windows 10 Pro (Original)'},
    {botToken:'token-from-server',chatId:'fixed-admin'},true,{cpu:'4 vCPU',ram:'8 GB RAM',disk:'80 GB'});
  assert.equal(request.body.chat_id,'fixed-admin');
  assert.match(request.body.text,/RDP siap di:/);
  assert.match(request.body.text,/OS: Windows 10 Pro \(Original\)/);
  assert.match(request.body.text,/Spesifikasi: CPU: 4 vCPU \| RAM: 8 GB RAM \| Storage: 80 GB/);
  assert.match(request.body.text,/192\.0\.2\.10:3390/);
  assert.doesNotMatch(request.body.text,/testing!123|RyuTest|password|username|private key/i);
  assert.equal(request.body.protect_content,true);
  await notifications.sendReadyNotification({...body,id:'test-id',rdpPort:3390}, {botToken:'test',chatId:'fixed-admin'},false);
  assert.doesNotMatch(request.body.text,/192\.0\.2\.10|ryudev/i);
  assert.match(request.body.text,/test-id/);
});

test('the same ready message includes the private admin profile only for its exact installation and recipient', async () => {
  let sent;
  const notifications = load('lib/notifications.js', {}, {
    AbortSignal, fetch: async (_, request) => {
      sent = JSON.parse(request.body);
      return {ok:true, json:async () => ({ok:true})};
    }
  });
  const profile = {chatId:'123456', ip:body.ip, port:3389, user:'RyuTest', password:'ryudev'};
  const env = {TELEGRAM_CHAT_ID:profile.chatId, TELEGRAM_BOT_TOKEN:'123456:abcdefghijklmnopqrstuvwxyz_123',
    PUBLIC_BASE_URL:'https://example.test', TELEGRAM_ADMIN_RDPS:JSON.stringify([profile])};
  const install = {...normalizeInstall(body), rdpUser:'ryutest', rdpPassword:profile.password, osName:'Windows 11 Pro'};
  const settings = notifications.notificationSettings(env);
  const ticket = (options, environment = env) => notifications.createNotification(options, environment).notifyTicket;
  const job = notifications.readNotificationTicket(ticket(install), settings);
  assert.ok(job.profileTag);
  assert.doesNotMatch(JSON.stringify(job), /ryutest|ryudev/i);
  await notifications.sendReadyNotification(job, settings, true);
  assert.match(sent.text, /RDP siap di:\nOS: Windows 11 Pro/);
  assert.match(sent.text, /Host: 192\.0\.2\.10:3389\nUsername: RyuTest\nPassword: ryudev/);
  assert.equal(sent.chat_id, profile.chatId);
  assert.equal(sent.protect_content, true);
  for (const change of [{ip:'192.0.2.12'}, {rdpPort:3390}, {rdpUser:'Another'}, {rdpPassword:'different'}]) {
    const other = notifications.readNotificationTicket(ticket({...install, ...change}), settings);
    assert.equal(other.profileTag, undefined);
    await notifications.sendReadyNotification(other, settings, false);
    assert.doesNotMatch(sent.text, /Username:|Password:/);
    if (!change.rdpPassword) assert.doesNotMatch(sent.text, /Host:/);
  }
  for (const change of [{TELEGRAM_ADMIN_RDPS:'[]'}, {TELEGRAM_CHAT_ID:'99999'}, {TELEGRAM_CHAT_ID:'-123456'},
    {TELEGRAM_ADMIN_RDPS:JSON.stringify([{...profile,password:'rotated'}])}]) {
    await notifications.sendReadyNotification(job, notifications.notificationSettings({...env, ...change}), false);
    assert.doesNotMatch(sent.text, /Username:|Password:|Host:/);
  }
  assert.throws(() => notifications.notificationSettings({...env, TELEGRAM_ADMIN_RDPS:'bad JSON'}), /TELEGRAM_ADMIN_RDPS/);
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

test('only a confirmed private browser can send the chosen RDP login to its paired Telegram chat', async () => {
  const env={TELEGRAM_BOT_TOKEN:'123456:abcdefghijklmnopqrstuvwxyz_123',TELEGRAM_CHAT_ID:'12345678',PUBLIC_BASE_URL:'https://example.test'};
  const settings=notificationSettings(env);
  const pairing=require('../lib/private-telegram');
  const api=load('api/telegram-private.js',{'../lib/notifications':{notificationSettings:()=>settings}});
  const invite=new URL(pairing.invitation(settings).inline_keyboard[0][0].url).hash.split('=')[1];
  assert.equal(pairing.valid(settings,'browser',invite),false);
  assert.equal(pairing.valid({...settings,chatId:'87654321'},'invite',invite),false);
  assert.equal(pairing.valid({...settings,chatId:'-123'},'invite',invite),false);
  assert.equal(pairing.valid(settings,'invite',invite+'A'),false);
  const headers={host:'example.test',origin:'https://example.test'};
  let res=response();
  api({method:'POST',headers:{...headers,origin:'https://other.test'},body:{action:'pair',invite}},res);
  assert.equal(res.code,403);
  res=response();api({method:'POST',headers,body:{action:'preview',invite}},res);
  assert.equal(res.data.destination,'5678');assert.equal(res.headers['Set-Cookie'],undefined);
  res=response();api({method:'POST',headers,body:{action:'pair',invite}},res);
  assert.equal(res.data.paired,true);
  const cookie=res.headers['Set-Cookie'];assert.match(cookie,/HttpOnly; SameSite=Strict/);
  const req={headers:{...headers,cookie:cookie.split(';')[0]}};
  res=response();api({...req,method:'GET'},res);assert.equal(res.data.paired,true);
  const options={...normalizeInstall(body),sendPrivateRdp:true};
  assert.throws(()=>createNotification(options,env,{headers}),/Sambungkan/);
  assert.throws(()=>createNotification(options,env,{headers:{...req.headers,origin:'https://other.test'}}),/Sambungkan/);
  let sent;
  const notifications=load('lib/notifications.js',{},{AbortSignal,fetch:async(_,options)=>{
    sent=JSON.parse(options.body);return {ok:true,json:async()=>({ok:true})};
  }});
  const ticket=createNotification(options,env,req).notifyTicket;
  assert.doesNotMatch(ticket,/testing!123|RyuTest|local-test/);
  await notifications.sendReadyNotification(readNotificationTicket(ticket,settings),settings,true);
  assert.match(sent.text,/Host: 192\.0\.2\.10:3389/);
  assert.match(sent.text,/Username: RyuTest/);
  assert.match(sent.text,/Password: testing!123/);
  assert.doesNotMatch(sent.text,/local-test/);
  assert.equal(sent.chat_id,settings.chatId);assert.equal(sent.protect_content,true);
  assert.ok(sent.reply_markup.inline_keyboard.length);
  const changed={...settings,chatId:'87654321'};
  await notifications.sendReadyNotification(readNotificationTicket(ticket,changed),changed,false);
  assert.doesNotMatch(sent.text,/Username:|Password:/);
  assert.equal(sent.reply_markup,undefined);
  const profile={ip:body.ip,port:3389,user:body.rdpUser,password:body.rdpPassword,chatId:settings.chatId};
  const configured={...env,TELEGRAM_ADMIN_RDPS:JSON.stringify([profile])};
  const off=readNotificationTicket(createNotification({...options,sendPrivateRdp:false},configured,req).notifyTicket,notificationSettings(configured));
  assert.equal(off.profileTag,undefined);assert.equal(off.privateDelivery,undefined);
  res=response();api({method:'POST',headers,body:{action:'unpair'}},res);
  assert.match(res.headers['Set-Cookie'],/Max-Age=0/);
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
      getBoundingClientRect(){return {left:0,width:120};}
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
  assert.doesNotMatch(form,/TELEGRAM_BOT_TOKEN|TELEGRAM_CHAT_ID|notifyTicket/);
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
