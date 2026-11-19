const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const {parseEnv} = require('node:util');
const YAML = require('yaml');
const {normalizeInstall} = require('../lib/install-options');
const {hermesBackup, routerBackup} = require('../lib/agent-backups');
const {configureHermes} = require('../lib/hermes-profile');

// ZIP_DEFLATED fixture from Python zipfile, including a skill and an old bot configuration.
const zip = {name:'hermes.zip', base64:'UEsDBBQAAAAIALm8c12XzwTRYAAAAHgAAAALAAAAY29uZmlnLnlhbWw1y0EKg1AMhOF9ThFcFnqBXEWKBBwtNCGSF7G9vT6Km+FbzO8xw4TD5qd3UtQbKfwBNlq1cOhPiFnN4piunfaGbMKVO2gzrSXSW78UDGuqdzPjW6l/3vWS4cLj8BhedAJQSwMEFAAAAAgAubxzXVa5KnSAAAAAkAAAAAQAAAAuZW52C3H1cXUPcvSNd/IPiQ/x93b1szU0MjYxNbMqKEoty8wvLY4vyc9OzYtPyy+KT8usKCktSo3Pz8up5AqB6XT08fEPd3WJDw12DQq2NTHSMTfmcncMcQ13jITIgUiobElRaSqXf4iHa1C8t2ukbUFRZlliSapuSWpxiW5KYkkiFwBQSwMEFAAAAAgAubxzXR2TWPYXAAAAFQAAAAkAAABhdXRoLmpzb26rVkqtSMwtyElVslJKy6woKS1KVaoFAFBLAwQUAAAACAC5vHNdkP4siRYAAAAUAAAAEAAAAHNraWxscy91bnVzZWQubWTLLS0uUcjLL1FISlUoSi0uyS9KTQEAUEsBAhQAFAAAAAgAubxzXZfPBNFgAAAAeAAAAAsAAAAAAAAAAAAAAIABAAAAAGNvbmZpZy55YW1sUEsBAhQAFAAAAAgAubxzXVa5KnSAAAAAkAAAAAQAAAAAAAAAAAAAAIABiQAAAC5lbnZQSwECFAAUAAAACAC5vHNdHZNY9hcAAAAVAAAACQAAAAAAAAAAAAAAgAErAQAAYXV0aC5qc29uUEsBAhQAFAAAAAgAubxzXZD+LIkWAAAAFAAAABAAAAAAAAAAAAAAAIABaQEAAHNraWxscy91bnVzZWQubWRQSwUGAAAAAAQABADgAAAArQEAAAAA'};
const options = {ip:'192.0.2.10', sshPassword:'linux-fixture', rdpPassword:'windows-fixture', enableAgentStack:true};
const encoded = value => Buffer.from(value).toString('base64');
const read = (files,name) => Buffer.from(files.find(file => file.name === name).base64,'base64').toString('utf8');

test('optional setup handles a fresh install, backup-only, and explicit bot overrides', () => {
  const off = normalizeInstall({...options, enableAgentStack:false, hermesBackup:{base64:'bad'}, hermesTelegramToken:'stale'});
  assert.equal(off.agentStack, null);
  assert.equal(off.hermesBackup, undefined);
  assert.equal(normalizeInstall(options).agentStack.gatewayEnabled, false);
  const restored = normalizeInstall({...options, hermesBackup:zip}).agentStack;
  assert.deepEqual(restored.hermesFiles.map(file => file.name).sort(), ['.env','auth.json','config.yaml']);
  assert.equal(restored.gatewayEnabled, false);
  assert.deepEqual(JSON.parse(read(restored.hermesFiles,'auth.json')), {example:'fixture'});
  const token = '777777:only_for_testing_not_a_real_token';
  const changed = normalizeInstall({...options, hermesBackup:zip, hermesTelegramEnabled:true,
    hermesTelegramToken:token, hermesModel:'provider/name', hermesApiKey:'dummy-key'}).agentStack;
  const env = parseEnv(read(changed.hermesFiles,'.env'));
  const config = YAML.parse(read(changed.hermesFiles,'config.yaml'));
  assert.equal(env.TELEGRAM_BOT_TOKEN,token);
  assert.equal(env.OTHER_KEY,'private-test-data');
  assert.equal(env.GATEWAY_ALLOW_ALL_USERS,'false');
  assert.equal(changed.gatewayEnabled,true);
  assert.deepEqual(config.gateway.platforms.telegram.extra.allow_from,['42','73']);
  assert.equal(config.platforms.telegram, undefined);
  assert.equal(config.other,'keep');
  assert.deepEqual(config.model,{provider:'custom',default:'provider/name',base_url:'http://127.0.0.1:20128/v1',api_key:'dummy-key'});
  const fromBackup = normalizeInstall({...options, hermesBackup:zip, hermesTelegramEnabled:true}).agentStack;
  assert.equal(parseEnv(read(fromBackup.hermesFiles,'.env')).TELEGRAM_BOT_TOKEN, '123456:previous_token_for_fixture_only');
});

test('backup and option errors are rejected before starting SSH', () => {
  for (const invalid of [{hermesTelegramEnabled:true}, {hermesBackup:zip,hermesTelegramEnabled:true,hermesTelegramUsers:'*'},
    {hermesModel:'not-paired'}, {rdpPort:20128}, {windowsSshPort:20128}]) {
    assert.throws(() => normalizeInstall({...options,...invalid}));
  }
  const traversal = 'UEsDBBQAAAAAALm8c10Mfn/YBAAAAAQAAAAOAAAALi4vY29uZmlnLnlhbWx0ZXN0UEsBAhQAFAAAAAAAubxzXQx+f9gEAAAABAAAAA4AAAAAAAAAAAAAAIABAAAAAC4uL2NvbmZpZy55YW1sUEsFBgAAAAABAAEAPAAAADAAAAAAAA==';
  assert.throws(() => hermesBackup({...zip,base64:traversal}), /ZIP Hermes/);
  for (const corrupt of [
    (buf,at) => buf.writeUInt32LE(0,at+16),
    (buf,at) => buf.writeUInt32LE(1024*1024+1,at+24),
    (buf,at) => buf.writeUInt32LE(0xa0000000,at+38)
  ]) {
    const bytes = Buffer.from(zip.base64,'base64');
    corrupt(bytes,bytes.indexOf(Buffer.from([0x50,0x4b,0x01,0x02])));
    assert.throws(() => hermesBackup({...zip,base64:bytes.toString('base64')}),/ZIP Hermes/);
  }
  assert.throws(() => configureHermes([{name:'config.yaml',base64:encoded('model: [broken')}],{}),/config.yaml/);
  assert.throws(() => routerBackup({name:'backup.json',base64:encoded('{"unrelated":true}')}),/9router/);
});

test('9router import keeps provider data, Unicode and key restrictions; restores local password access', () => {
  const access = {restricted:true,allow:['test/model']};
  const data = {settings:{password:'previous-hash',authMode:'sso',tunnelEnabled:true}, apiKeys:[{id:'a',key:'test-key',access}],
    modelAliases:{'contoh':'provider/一'},providerConnections:[{id:'p',provider:'example',metadata:'x'.repeat(450000)}]};
  const value = routerBackup({name:'database.json',base64:encoded(JSON.stringify(data))},options.rdpPassword);
  const result = JSON.parse(Buffer.from(value,'base64'));
  assert.deepEqual(result.apiKeys[0].access,access);
  assert.deepEqual(result.providerConnections,data.providerConnections);
  assert.deepEqual(result.modelAliases,data.modelAliases);
  assert.equal(result.settings.password,undefined);
  assert.equal(result.settings.authMode,'password');
  assert.equal(result.settings.tunnelEnabled,false);
  assert.equal(result.password,options.rdpPassword);
  assert.throws(() => routerBackup({name:'db.json',base64:encoded('a'.repeat(1024*1024+1))}));
});

test('browser submits backups and bot token only once, and never saves them in the console session', async () => {
  const root = path.resolve(__dirname,'..','public');
  const fields = new Map();
  const byId = id => {
    if (!fields.has(id)) fields.set(id,{value:'',checked:false,files:[],classList:{add(){},remove(){}},addEventListener(){}});
    return fields.get(id);
  };
  const html = fs.readFileSync(path.join(root,'index.html'),'utf8');
  let payload, saved;
  const ctx = vm.createContext({
    document:{getElementById:byId,querySelectorAll:()=>[],querySelector:()=>null},
    crypto:require('node:crypto').webcrypto,window:{addEventListener(){},location:{}},
    FormData:class { get(id) { return byId(id).value; } },
    FileReader:class { readAsDataURL(file) { this.result = 'data:application/octet-stream;base64,' + file.data; this.onload(); } },
    sessionStorage:{setItem(_,data){saved=JSON.parse(data);}},setTimeout(){},
    async fetch(_,request) { payload=JSON.parse(request.body);return {status:200,json:async()=>({success:true})}; }
  });
  vm.runInContext(fs.readFileSync(path.join(root,'agent-stack.js'),'utf8'),ctx);
  vm.runInContext(html.match(/<script>([\s\S]*?)<\/script>/)[1],ctx);
  assert.equal(byId('agentOptions').hidden,true);
  Object.assign(byId('enableAgentStack'),{checked:true});
  Object.assign(byId('hermesTelegramEnabled'),{checked:true});
  byId('ip').value=options.ip;
  byId('hermesTelegramToken').value='123456:private_dummy_bot_token_value';
  byId('hermesTelegramUsers').value='42';
  byId('hermesBackup').files=[{name:zip.name, size:700, data:zip.base64}];
  await vm.runInContext('submitInstall()',ctx);
  assert.equal(payload.hermesBackup.base64,zip.base64);
  assert.equal(payload.hermesTelegramToken,byId('hermesTelegramToken').value);
  assert.equal(saved.enableAgentStack,true);
  assert.doesNotMatch(JSON.stringify(saved),/hermesBackup|hermesTelegram|routerBackup|hermesApiKey|private_dummy|UEsDB/);
  byId('enableAgentStack').checked=false;
  assert.deepEqual(JSON.parse(JSON.stringify(await vm.runInContext('agentStackForm.read()',ctx))), {enableAgentStack:false});
});
