const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createHash } = require('node:crypto');
const { spawnSync } = require('node:child_process');
const bash = process.env.TEST_BASH || (process.platform === 'win32' ? 'C:/Program Files/Git/bin/bash.exe' : '/bin/bash');
const hash = s => createHash('sha256').update(s).digest('hex');

// Exercise both upstream hooks with tiny stand-ins. No networking, disk setup or reboot.
function fixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(),'rdp-iso-'));
  t.after(() => fs.rmSync(dir, {recursive:true,force:true}));
  const put = (file,body) => fs.writeFileSync(path.join(dir,file),body+'\n',{mode:0o700});
  const source = fs.readFileSync(path.resolve(__dirname,'../scripts/windows_iso.sh'),'utf8');
  put('windows_iso.sh',source.replace('9047330816','7').replace('7736125440','6').replace('4893900800','3')
    .replace(/RDP_ISO_HASH=[a-f0-9]{64}/,'RDP_ISO_HASH='+hash('primary'))
    .replace(/RDP_ISO_BACKUP_HASH=[a-f0-9]{64}/,'RDP_ISO_BACKUP_HASH='+hash('backup'))
    .replace('report_file=/configs/rdp-iso-report','report_file=initrd/configs/rdp-iso-report'));
  put('iso-report','https://installer.example.test/api/poll ' + 'a'.repeat(64));
  put('timeout', [
    '#!/bin/sh','[ "$2" = wget ] || exit 3',
    'for arg do case "$arg" in --post-data=*) echo "${arg#*=}" >> notices ;; esac; done',
    'exit 1' // A failed report must never block the fallback.
  ].join('\n'));
  put('curl', [
    '#!/bin/sh','for arg do url=$arg; done',
    'case "$url" in *microsoft.com*) size=6 ;; *Windows+10.iso) size=3 ;; *) size=7 ;; esac',
    'echo "$size" >> requests',
    'case "$MODE:$size" in offline:*|blocked:7) exit 22 ;; html:7) echo "HTTP/2 200"; echo "Content-Type: text/html"; exit ;; esac',
    'printf "HTTP/2 302\\r\\ncontent-type: text/html\\r\\n\\r\\nHTTP/2 200\\r\\ncontent-type: application/octet-stream\\r\\ncontent-length: %s\\r\\n" "$size"'
  ].join('\n'));
  put('host', [
    'set -eE', 'initrd_dir=initrd',
    'test_url_grace() { [ "$MODE" != badget ] || [ "$1" = "$RDP_ISO_BACKUP" ]; }',
    '    setos_windows() {','                test_url "$iso" iso','    }',
    'setos_windows','echo "$iso" > picked',
    '    chmod a+x $initrd_dir/trans.sh'
  ].join('\n'));
  put('trans', [
    'set -e', 'iso=$(cat picked)',
    '        if ! size_bytes=$(get_link_file_size "$iso"); then','            size_bytes=100','        fi',
    'echo "$size_bytes" > allocated',
    'download() {',
    '  [ "$4" = true ] || exit 32',
    '  case "$1" in',
    '    *microsoft.com*) [ ! -e "$2.aria2" ] && [ ! -e "$2" ] || exit 33; printf backup > "$2"; [ "$MODE" != both ] ;;',
    '    *) touch "$2.aria2"; printf %s "$CONTENTS" > "$2"; [ "$MODE" != late ] && [ "$MODE" != both ] ;;',
    '  esac','}',
    'error_and_exit() { exit 1; }',
    '    download $iso /os/windows.iso','echo mounted'
  ].join('\n'));
  return (preset,mode,contents,expected=0) => {
    const result=spawnSync(bash,['-c',[
      'set -eu','export PATH="$PWD:/usr/bin:/bin:$PATH" RDP_INSTALLER_BOOT_DIR="$PWD"',
      'mkdir -p initrd','cp host reinstall.sh','cp trans initrd/trans.sh',': > requests',': > notices',
      'rm -f example.iso example.iso.aria2',
      '. ./windows_iso.sh','rdp_prepare_iso "$PRESET"',
      'iso=$RDP_ISO_URL bash reinstall.sh',
      "sed 's|/os/windows.iso|example.iso|g;s|/configs/rdp-iso.sh|./initrd/configs/rdp-iso.sh|g' initrd/trans.sh > alpine.sh",
      'unset RDP_INSTALLER_BOOT_DIR','sh alpine.sh'
    ].join('\n')],{cwd:dir,encoding:'utf8',timeout:20000,env:{...process.env,MODE:mode,PRESET:preset,CONTENTS:contents}});
    assert.equal(result.status,expected,result.error?.message || result.stderr || result.stdout);
    assert.equal(result.stdout.includes('mounted'),!expected);
    assert.doesNotMatch(result.stderr,/https?:/);
    const read = file => fs.readFileSync(path.join(dir,file),'utf8').trim();
    const notices = read('notices').split('\n').filter(Boolean).map(line=>JSON.parse(line));
    assert.deepEqual(notices,Array.from(result.stderr.matchAll(/\[RDP_ISO_(\w+)\]/g),
      ([,isoReport])=>({isoReport,key:'a'.repeat(64)})));
    return {log:result.stderr,requests:read('requests'),file:expected?'':read('example.iso'),size:expected?'':read('allocated')};
  };
}

test('Windows 11 tries MediaFire and falls back to the Microsoft ISO before or after reboot', t => {
  const run=fixture(t);
  const ok=run(2,'ok','primary');
  assert.deepEqual(ok,{file:'primary',log:'',requests:'7',size:'7'});
  for (const mode of ['blocked','html','badget','late','corrupt','truncated']) {
    const result=run(2,mode,mode==='corrupt'?'changed':'short');
    assert.equal(result.file,'backup');
    assert.equal(result.size,'7');
    assert.equal(result.requests,['blocked','html','badget'].includes(mode)?'7\n6':'7');
    assert.equal(result.log.match(/RDP_ISO_FALLBACK/g).length,1);
    assert.doesNotMatch(result.log,/STOP11/);
  }
  for (const mode of ['offline','both']) {
    assert.match(run(2,mode,'short',1).log,/RDP_ISO_FALLBACK[\s\S]*RDP_ISO_STOP11/);
  }
});

test('Windows 10 uses only MediaFire, checks completeness without a hash and stops on failure', t => {
  const run=fixture(t);
  assert.deepEqual(run(1,'ok','ten'),{file:'ten',log:'',requests:'3',size:'3'});
  assert.equal(run(1,'ok','new').file,'new');
  for (const mode of ['offline','late','truncated']) {
    const result=run(1,mode,'x',1);
    assert.equal(result.requests,'3');
    assert.match(result.log,/RDP_ISO_STOP10/);
    assert.doesNotMatch(result.log,/FALLBACK/);
  }
});
