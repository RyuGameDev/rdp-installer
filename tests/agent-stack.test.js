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

test('form preserves the RDP default, retries identical chunks, and saves no migration secrets', async () => {
  const fields = new Map();
  const byId = id => {
    if (!fields.has(id)) fields.set(id,{value:'',checked:false,files:[],classList:{add(){},remove(){}},addEventListener(){}});
    return fields.get(id);
  };
  const html = fs.readFileSync(path.join(root,'public/index.html'),'utf8');
  const password = html.match(/<input[^>]+id="rdpPassword"[^>]+>/)[0].match(/value="([^"]+)"/)[1];
  byId('rdpPassword').value = password;
  let saved, payload;
  const parts = [];
  const ctx = vm.createContext({
    document:{getElementById:byId,querySelectorAll:()=>[],querySelector:()=>null},
    crypto:crypto.webcrypto, window:{addEventListener(){},location:{}},
    FormData:class { get(id){return byId(id).value;} },
    FileReader:class {async readAsDataURL(file){this.result='data:;base64,'+Buffer.from(await file.arrayBuffer()).toString('base64');this.onload();}},
    sessionStorage:{setItem(_,data){saved=JSON.parse(data);}},setTimeout(){},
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
  byId('enableAgentStack').checked=byId('webuiTunnel').checked=true;
  byId('webuiPort').value='8787';
  byId('ip').value=base.ip;
  byId('tunnelHostname').value='chat.example.com';
  byId('tunnelCredentials').files=[Object.assign(new Blob([JSON.stringify(credentials)]),{name:'tunnel.json'})];
  const data=Buffer.alloc(CHUNK_BYTES+54,3); data.writeUInt32LE(0x04034b50);
  byId('hermesBackup').files=[Object.assign(new Blob([data]),{name:'hermes.zip'})];
  await vm.runInContext('submitInstall()',ctx);
  assert.equal(payload.rdpPassword,'edited password');
  assert.deepEqual(parts.map(p=>p.index),[0,0,1]);
  assert.deepEqual(parts[0],parts[1]);
  assert.equal(payload.hermesUpload.sha256,crypto.createHash('sha256').update(data).digest('hex'));
  assert.deepEqual(payload.tunnelCredentials,credentials);
  assert.equal(parts[0].tunnelCredentials,undefined);
  assert.doesNotMatch(JSON.stringify(saved),/TunnelSecret|hermesUpload|tunnelCredentials|chunk/);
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
