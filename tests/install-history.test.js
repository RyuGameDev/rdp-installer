const test = require('node:test');
const assert = require('node:assert/strict');
const {createInstallHistory} = require('../public/install-history');
const {catalog} = require('../public/developer-tools');
const events = require('../public/install-events');

function storage() {
  const entries = new Map();
  return {entries, get length(){return entries.size;}, key(i){return [...entries.keys()][i];},
    getItem:k=>entries.get(k) ?? null, setItem:(k,v)=>entries.set(k,v), removeItem:k=>entries.delete(k)};
}
let counter=0;
const history = (local,tab) => createInstallHistory(local,tab,()=> 'test-run-'+(++counter),catalog,events);
const sample = {ip:'192.0.2.5', startTime:1, sshUser:'root', rdpUser:'dev', sshKey:'private-pem', rdpPassword:'private-pass',
  tunnelCredentials:'private-json',customIso:'private-url',hermesBackup:'private-zip',developerTools:['node','python']};

test('preferences and job metadata only keep allowed fields, with a separate record per installation', () => {
  const local=storage(), tab=storage(), manager=history(local,tab);
  manager.setPreferences({...sample,os:'2',enableGpu:false,enableAgentStack:true,authMethod:'key',developerTools:['node','bad']});
  const prefs=manager.getPreferences();
  assert.deepEqual(prefs.developerTools,['node']);
  assert.equal(prefs.authMethod,'key');
  assert.equal(prefs.enableGpu,false);
  const a=manager.start(sample).job;
  const b=manager.start({...sample,startTime:2,rdpPassword:'another-secret'}).job;
  assert.notEqual(a.id,b.id);
  assert.equal(manager.open(a.id).session.rdpPassword,'private-pass');
  assert.equal(manager.open(b.id).session.rdpPassword,'another-secret');
  const reopened=history(local,storage());
  assert.equal(reopened.open(null).job.id,b.id);
  assert.equal(reopened.open(a.id).session.sshKey,undefined);
  manager.progress(a,{checkedAt:10,status:'RAM_BOOT',lastStep:1},[{code:'reboot',at:10},{code:'private-url',at:10}]);
  assert.deepEqual(reopened.open(a.id).job.logs.map(log=>log.code),['connect','reboot']);
  assert.equal(reopened.open(b.id).job.status,'CONNECTING');
  assert.doesNotMatch(JSON.stringify([...local.entries]), /private-|another-secret|sshKey|rdpPassword|tunnelCredentials|hermesBackup|customIso/);
  assert.equal(reopened.open('missing-job'),null);
  assert.equal(reopened.open('../unsafe?'),null);
  manager.forget(a.id);
  manager.progress(a,{status:'DONE',checkedAt:100,readyAt:100},[]);
  assert.equal(reopened.open(a.id),null);
});

test('a new browser session resumes the last console the user opened', () => {
  const local = storage(), manager = history(local,storage());
  const first = manager.start(sample).job;
  const second = manager.start({...sample,startTime:2}).job;
  const otherTab = history(local,storage());
  otherTab.rememberConsole(first.id);
  assert.equal(manager.open(null).job.id,first.id);
  manager.progress(second,{status:'RAM_BOOT',checkedAt:4},[{code:'reboot',at:4}]);
  const reopened = history(local,storage());
  assert.equal(reopened.open(null).job.id,first.id);
  assert.equal(reopened.open(null).session.rdpPassword,undefined);
  assert.equal(reopened.consoleUrl(first.id,true),'/console?job='+first.id+'#log');
  reopened.forget(first.id);
  assert.equal(reopened.open(null).job.id,second.id);
  assert.equal(reopened.open(first.id),null);
  local.setItem('rdp-installer.v1.current', JSON.stringify('missing-job'));
  assert.equal(reopened.open(null).job.id,second.id);
  reopened.forget(second.id);
  assert.equal(reopened.open(null),null);
});

test('saved ISO notices and the read ID survive reopening, but write keys and URLs do not', () => {
  const local=storage(), manager=history(local,storage());
  const isoReportId='b'.repeat(64);
  const job=manager.start({...sample,isoReportId,isoReportKey:'private-key'}).job;
  manager.progress(job,{checkedAt:10,status:'WAITING_RDP'},[{code:'isoFallback',at:10}]);
  const reopened=history(local,storage()).open(job.id);
  assert.equal(reopened.session.isoReportId,isoReportId);
  assert.equal(reopened.job.logs.at(-1).code,'isoFallback');
  assert.doesNotMatch(JSON.stringify([...local.entries]),/private-|isoReportKey/);
});

test('history is bounded and survives corrupt data or denied browser storage', () => {
  const local=storage(), manager=history(local,storage());
  for(let i=0;i<11;i++) manager.start({...sample,startTime:i+1});
  assert.deepEqual(manager.list().map(j=>j.startTime),[11,10,9,8,7,6,5,4]);
  local.setItem('rdp-installer.v1.job.broken-job','{');
  assert.equal(manager.list().length,8);
  const missing=history(null,null);
  const fallback=missing.start(sample);
  const uri=new URL(fallback.url,'http://localhost');
  const data=JSON.parse(new URLSearchParams(uri.hash.slice(1)).get('resume'));
  assert.equal(missing.open(uri.searchParams.get('job'),data).session.ip,sample.ip);
  assert.doesNotMatch(decodeURIComponent(fallback.url),/private-/);
});
