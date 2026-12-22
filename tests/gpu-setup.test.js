const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const { EventEmitter } = require('node:events');
const { spawnSync } = require('node:child_process');
const { buildGpuPatchSnippet, getGpuScript } = require('../lib/gpu-setup');
const { buildWindowsPolicyPatchSnippet, getWindowsPolicyScript, isEnabled } = require('../lib/windows-policy');
const { buildWindowsAccessPatchSnippet } = require('../lib/windows-access');
const { buildAgentStackPatchSnippet } = require('../lib/agent-stack');
const { normalizeInstall } = require('../lib/install-options');

const root = path.resolve(__dirname, '..');
const shell = process.env.TEST_SH || (process.platform === 'win32' ? 'C:/Program Files/Git/usr/bin/dash.exe' : '/bin/sh');
const bash = process.env.TEST_BASH || (process.platform === 'win32' ? 'C:/Program Files/Git/bin/bash.exe' : '/bin/bash');
const unixPath = p => p.replaceAll('\\', '/').replace(/^([A-Za-z]):/, (_, drive) => '/' + drive.toLowerCase());
const quote = value => "'" + value.replaceAll("'", "'\\''") + "'";

function fixture(t, content) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'rdp-warp-test-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  fs.mkdirSync(path.join(dir, 'initrd'));
  fs.writeFileSync(path.join(dir, 'initrd/trans.sh'), content);
  fs.writeFileSync(path.join(dir, 'reinstall.sh'), '#!/bin/sh\n# keep literal \\n and \\t\nchmod a+x $initrd_dir/trans.sh $initrd_dir/initrd-network.sh\n');
  return dir;
}

function run(dir, command, expected = 0, executable = shell) {
  if (process.platform === 'win32') command = 'PATH=/usr/bin:/bin:$PATH; export PATH; ' + command;
  const result = spawnSync(executable, ['-c', command], {
    cwd: dir, encoding: 'utf8', env: { ...process.env, TMPDIR: unixPath(dir) }, timeout: 30000
  });
  assert.equal(result.status, expected, result.error?.message || result.stderr || result.stdout);
  return result.stdout;
}

function patcher(dir) {
  const reinstall = fs.readFileSync(path.join(dir, 'reinstall.sh'), 'utf8');
  assert.ok(reinstall.includes('chmod a+x $initrd_dir/trans.sh $initrd_dir/initrd-network.sh'));
  const match = reinstall.match(/sh "([^"]+)" "\$initrd_dir\/trans.sh"/);
  assert.ok(match, 'initrd hook must be present');
  return match[1];
}

const original = '#!/bin/sh\n# 中文 comment with literal \\n \\t \\\\ escapes\n' +
  'bats="windows-set-netconf-eth0.bat"\nuse_gpo=false\n' +
  'unix2dos() { :; }\n    if $use_gpo; then\n        :\n    fi\n# tail without newline';

test('web payload survives both shell layers; network setup precedes WARP; reruns are idempotent', t => {
  const dir = fixture(t, original);
  fs.writeFileSync(path.join(dir, 'bundle.sh'), buildGpuPatchSnippet());
  run(dir, 'sh bundle.sh');
  const hook = patcher(dir);
  run(dir, 'sh ' + quote(hook) + ' initrd/trans.sh');
  const trans = fs.readFileSync(path.join(dir, 'initrd/trans.sh'), 'utf8');
  assert.ok(trans.includes('# 中文 comment with literal \\n \\t \\\\ escapes'));
  assert.ok(trans.endsWith('# tail without newline\n'));
  assert.ok(trans.indexOf('windows-set-netconf-eth0.bat') < trans.indexOf('RDP_CHROME_WARP_PAYLOAD'));
  run(dir, 'sh ' + quote(hook) + ' initrd/trans.sh');
  assert.equal(fs.readFileSync(path.join(dir, 'initrd/trans.sh'), 'utf8'), trans);
  fs.mkdirSync(path.join(dir, 'windows drive'));
  run(dir, 'os_dir=' + quote(unixPath(path.join(dir, 'windows drive'))) + '; export os_dir; sh initrd/trans.sh');
  assert.equal(fs.readFileSync(path.join(dir, 'windows drive/enable_software_gpu.ps1'), 'utf8'), getGpuScript() + '\n\n');
  const bat = fs.readFileSync(path.join(dir, 'windows drive/windows-gpu.bat'), 'utf8');
  assert.match(bat, /-File "%~dp0enable_software_gpu.ps1" -Unattended/);
  assert.match(bat, /if not "%setup_exit%"=="0" exit \/b %setup_exit%/);
  assert.doesNotMatch(bat, /https?:|\biex\b|ExecutionPolicy Bypass/);
});

test('CLI preparation carries the same PowerShell file without a network download', t => {
  const dir = fixture(t, original);
  const prepare = unixPath(path.join(root, 'scripts/prepare_gpu.sh'));
  const payload = unixPath(path.join(root, 'scripts/enable_software_gpu.ps1'));
  run(dir, 'sh ' + quote(prepare) + ' reinstall.sh ' + quote(payload));
  const first = fs.readFileSync(path.join(dir, 'reinstall.sh'), 'utf8');
  run(dir, 'sh ' + quote(prepare) + ' reinstall.sh ' + quote(payload));
  assert.equal(fs.readFileSync(path.join(dir, 'reinstall.sh'), 'utf8'), first);
  run(dir, 'sh ' + quote(patcher(dir)) + ' initrd/trans.sh');
  fs.mkdirSync(path.join(dir, 'windows'));
  run(dir, 'os_dir=' + quote(unixPath(path.join(dir, 'windows'))) + '; export os_dir; sh initrd/trans.sh');
  assert.equal(fs.readFileSync(path.join(dir, 'windows/enable_software_gpu.ps1'), 'utf8'), getGpuScript() + '\n');
});

for (const [name, content] of [
  ['missing anchor', '#!/bin/sh\n# different upstream\n'],
  ['duplicate anchor', original + '\nif $use_gpo; then\n:; fi\n'],
  ['legacy GPU injection', original + '\n# windows-gpu.bat\n']
]) {
  test('rejects ' + name + ' without changing trans.sh', t => {
    const dir = fixture(t, content);
    fs.writeFileSync(path.join(dir, 'bundle.sh'), buildGpuPatchSnippet());
    run(dir, 'sh bundle.sh');
    run(dir, 'sh ' + quote(patcher(dir)) + ' initrd/trans.sh', 1);
    assert.equal(fs.readFileSync(path.join(dir, 'initrd/trans.sh'), 'utf8'), content);
  });
}

test('rejects changed initrd anchor before writing reinstall.sh', t => {
  const dir = fixture(t, original);
  fs.writeFileSync(path.join(dir, 'reinstall.sh'), '#!/bin/sh\n# changed hook\n');
  fs.writeFileSync(path.join(dir, 'bundle.sh'), buildGpuPatchSnippet());
  run(dir, 'sh bundle.sh', 1);
  assert.equal(fs.readFileSync(path.join(dir, 'reinstall.sh'), 'utf8'), '#!/bin/sh\n# changed hook\n');
});

function loadApi(captured, env = {}) {
  class FakeClient extends EventEmitter {
    connect() { queueMicrotask(() => this.emit('ready')); }
    end() {}
    exec(command, callback) {
      captured.push(command);
      const stream = new EventEmitter();
      stream.end = input => {
        captured.push(input);
        queueMicrotask(() => { stream.emit('data', Buffer.from('LAUNCHED')); stream.emit('close'); });
      };
      callback(null, stream);
    }
  }
  const module = { exports: {} };
  vm.runInNewContext(fs.readFileSync(path.join(root, 'api/start.js'), 'utf8'), {
    module, require(name) {
      if (name === 'ssh2') return { Client: FakeClient };
      const dependency = require(path.resolve(root, 'api', name));
      if (name === '../lib/notifications') return {createNotification: options => dependency.createNotification(options, env)};
      return dependency;
    },
    Buffer, setTimeout, clearTimeout, Date, process:{env}
  });
  return module.exports;
}

for (const enabled of [false, true]) for (const updates of [false, true]) for (const crash of [false, true]) {
  test(`Vercel options: WARP=${enabled}, update=${updates}, crash=${crash}`, async t => {
    const captured = [];
    let response;
    const res = { setHeader() {}, status(code) { assert.equal(code, 200); return this; }, json(data) { response = data; } };
    await loadApi(captured)({ method: 'POST', body: { ip: '192.0.2.10', sshPassword: 'test-only', enableGpu: enabled, disableWindowsUpdate: updates, disableCrashReboot: crash } }, res);
    assert.equal(response.success, true);
    assert.equal(response.data.enableGpu, enabled);
    assert.equal(response.data.disableWindowsUpdate, updates);
    assert.equal(response.data.disableCrashReboot, crash);
    assert.ok(captured[0].includes('cat > "$tmp"'));
    const runner = captured[1];
    assert.equal(runner.includes('Chrome ANGLE / D3D11 WARP configuration'), enabled);
    assert.equal(runner.includes('function Set-RdpWindowsPolicy'), updates || crash);
    assert.doesNotMatch(runner, /raw\.githubusercontent\.com\/RyuGameDev/);
    const dir = fixture(t, original);
    fs.writeFileSync(path.join(dir, 'runner.sh'), runner);
    run(dir, 'bash -n runner.sh', 0, bash);
  });
}

test('only Pro presets bundle the ISO helper and return a read-only notice ID', async () => {
  for (const [os,customIso] of [['1',''],['2',''],['2','https://example.test/custom.iso'],['3',''],['4',''],['5',''],['6',''],['7','https://example.test/own.iso']]) {
    const captured = [];
    let data;
    await loadApi(captured, {PUBLIC_BASE_URL:'https://installer.example.test'})({
      method:'POST',body:{ip:'192.0.2.10',sshPassword:'fixture',os,customIso}
    },{ setHeader(){},status(code){assert.equal(code,200);return this;},json(result){data=result.data;} });
    const runner = captured[1];
    const preset = !customIso && ['1','2'].includes(os);
    assert.equal(runner.includes('rdp_prepare_iso ' + os),preset);
    assert.equal(runner.includes('mediafire.com'),preset);
    assert.equal(runner.includes('Windows10Pro.iso'),false);
    if (customIso) assert.ok(runner.includes(customIso));
    assert.doesNotMatch(JSON.stringify(data), /mediafire|https:|iso-report/);
    if (preset) {
      const writeKey = runner.match(/https:\/\/installer\.example\.test\/api\/poll ([0-9a-f]{64})/)[1];
      assert.equal(data.isoReportId,require('node:crypto').createHash('sha256').update(writeKey).digest('hex'));
      assert.ok(!JSON.stringify(data).includes(writeKey));
    } else assert.equal(data.isoReportId, undefined);
  }
});

test('Windows activation is optional, validates before SSH, and only accepts the two Pro images', async () => {
  const sample = 'AAAAA-BBBBB-CCCCC-DDDDD-EEEEE';
  for (const [os, key, customIso, expected] of [
    ['1', '', '', 200], ['2', undefined, '', 200], ['6', '', '', 200],
    ['1', sample, '', 200], ['2', sample.toLowerCase().replaceAll('-', ''), '', 200],
    ...['3','4','5','6','7','unknown'].map(os => [os, sample, '', 400]),
    ['1', sample, 'https://example.test/other.iso', 400], ['2', [sample], '', 400],
    ['2', sample + '\necho bad', '', 400], ['1', 'invalid', '', 400]
  ]) {
    const captured = [];
    const body = {ip:'192.0.2.10',sshPassword:'test',os,customIso,windowsProductKey:key};
    await loadApi(captured)({method:'POST',body},{
      setHeader(){},status(code){assert.equal(code,expected);return this;},
      json(result){assert.equal(result.success,expected===200);assert.ok(!JSON.stringify(result).includes(sample));}
    });
    if (expected === 400) { assert.deepEqual(captured, []); continue; }
    const [command, input] = captured;
    assert.ok(!command.includes(sample));
    assert.equal(input.includes('Menyiapkan windows-activation'), !!key);
    assert.equal(input.startsWith(sample + '\n#!/usr/bin/env bash'), !!key);
    if (!key) assert.ok(input.startsWith('#!/usr/bin/env bash'));
  }
});

test('a Pro key travels via SSH stdin and a separate protected file, never in script text', async t => {
  const dir = fixture(t, original);
  const sample = 'AAAAA-BBBBB-CCCCC-DDDDD-EEEEE';
  const captured = [];
  await loadApi(captured)({method:'POST',body:{ip:'192.0.2.10',sshPassword:'test-only',os:'2',enableGpu:false,windowsProductKey:sample}},{
    setHeader(){},status(code){assert.equal(code,200);return this;},json(data){assert.equal(data.success,true);}
  });
  const [command, input] = captured;
  const runner = input.slice(input.indexOf('\n') + 1);
  assert.ok(!runner.includes(sample) && !command.includes(sample));
  assert.ok(command.includes('-eq ' + Buffer.byteLength(runner) + ';'));

  // Exercise the SSH framing against a harmless stand-in, entirely in the fixture.
  const stub = '#!/bin/sh\numask 077\ncat > windows-pro.key\n';
  const local = command.replaceAll('/root/','./').replace('/var/log/rdp_install.log','./fixture.log')
    .replace('nohup /bin/bash', 'sh').replace('2>&1 &)', '2>&1)')
    .replace('-eq ' + Buffer.byteLength(runner) + ';', '-eq ' + Buffer.byteLength(stub) + ';');
  assert.doesNotMatch(local, /\/root\/|\/var\/|nohup|reboot/);
  fs.writeFileSync(path.join(dir,'launch.sh'),local);
  fs.writeFileSync(path.join(dir,'stream'),input.slice(0,input.indexOf('\n') + 1) + stub);
  assert.match(run(dir,'cat stream | sh launch.sh'),/LAUNCHED/);
  assert.equal(fs.readFileSync(path.join(dir,'run_rdp.sh'),'utf8'),stub);
  assert.equal(fs.readFileSync(path.join(dir,'windows-pro.key'),'utf8'),sample);

  const start = runner.indexOf('echo "[*] Menyiapkan windows-activation..."');
  const end = runner.indexOf('echo "[*] Menjalankan instalasi Windows..."');
  assert.ok(start > 0 && end > start);
  fs.writeFileSync(path.join(dir,'bundle.sh'),runner.slice(start,end));
  fs.writeFileSync(path.join(dir,'initrd/initrd-network.sh'),'');
  const output = run(dir,'export RDP_INSTALLER_BOOT_DIR=.; sh bundle.sh && initrd_dir=initrd sh reinstall.sh');
  assert.ok(!output.includes(sample));
  const trans = fs.readFileSync(path.join(dir,'initrd/trans.sh'),'utf8');
  assert.ok(!trans.includes(sample));
  fs.writeFileSync(path.join(dir,'mounted.sh'),trans.replaceAll('/configs/rdp-windows-pro.key','initrd/configs/rdp-windows-pro.key'));
  const target = path.join(dir,'windows/Windows/System32/config');
  fs.mkdirSync(target,{recursive:true});
  run(dir,'os_dir=windows sh mounted.sh');
  assert.equal(fs.readFileSync(path.join(target,'rdp-windows-pro.key'),'utf8'),sample);
  assert.ok(!fs.existsSync(path.join(dir,'initrd/configs/rdp-windows-pro.key')));
  const bat = fs.readFileSync(path.join(dir,'windows/windows-activation.bat'),'utf8');
  const ps = fs.readFileSync(path.join(target,'rdp-activate-windows.ps1'),'utf8');
  assert.ok(!bat.includes(sample) && !ps.includes(sample));
  assert.match(bat, /\\System32\\config\\rdp-activate-windows\.ps1" -Unattended/);
  assert.match(ps, /Invoke-CimMethod.*InstallProductKey/);
});

test('selected developer tools travel through API, initrd and protected Windows startup file', async t => {
  const captured = [];
  const options = {ip:'192.0.2.10',sshPassword:'test-only',rdpUser:'Code.User',
    enableSsh:false,enableGpu:false,disableWindowsUpdate:false,developerTools:['python','node','python','antigravity']};
  const res = {setHeader(){},status(code){this.code=code;return this;},json(value){this.body=value;}};
  await loadApi(captured)({method:'POST',body:options},res);
  assert.equal(res.code,200);
  assert.deepEqual(Array.from(res.body.data.developerTools),['antigravity','node','python']);
  const bundle = require('../lib/developer-tools').buildDeveloperToolsPatchSnippet(normalizeInstall(options));
  assert.ok(captured[1].includes(bundle));
  assert.equal(require('../lib/developer-tools').buildDeveloperToolsPatchSnippet({}), '');
  const dir=fixture(t,original);
  fs.writeFileSync(path.join(dir,'bundle.sh'),bundle);
  run(dir,'sh bundle.sh');
  run(dir,'sh ' + quote(patcher(dir)) + ' initrd/trans.sh');
  const drive=path.join(dir,'Windows disk');
  fs.mkdirSync(path.join(drive,'Windows/System32'),{recursive:true});
  run(dir,'os_dir=' + quote(unixPath(drive)) + '; export os_dir; sh initrd/trans.sh');
  const ps=fs.readFileSync(path.join(drive,'Windows/System32/rdp-developer-tools.ps1'),'utf8');
  const selection=ps.match(/FromBase64String\('([A-Za-z0-9+/=]+)'\)/)[1];
  assert.deepEqual(JSON.parse(Buffer.from(selection,'base64')), {user:'Code.User',tools:['antigravity','node','python']});
  assert.doesNotMatch(ps,/test-only|@@DEVELOPER_SELECTION@@/);
  assert.ok(fs.readFileSync(path.join(drive,'windows-developer-tools.bat'),'utf8').includes('"%SystemRoot%\\System32\\rdp-developer-tools.ps1" -Register'));
  for(const invalid of ['node',['unknown'],['git;whoami'],[{}]]) {
    const unexpected=[];
    await loadApi(unexpected)({method:'POST',body:{...options,developerTools:invalid}},res);
    assert.equal(res.code,400);
    assert.equal(unexpected.length,0);
  }
});

test('machine setup includes only selected tools and keeps private Hermes data out of the shared worker', () => {
  const {buildDeveloperToolsPatchSnippet} = require('../lib/developer-tools');
  for (const developerTools of [[], ['chatgpt'], ['node', 'git']]) {
    const bundle = buildDeveloperToolsPatchSnippet({
      enableAgentStack:true, developerTools, rdpUser:'Owner', rdpPassword:'private-test-password',
      agentStack:{backup:'private-test-backup', tunnel:{credentials:'private-test-tunnel'}}
    });
    const encoded = bundle.match(/FromBase64String\('([A-Za-z0-9+/=]+)'\)/)[1];
    const selection = JSON.parse(Buffer.from(encoded,'base64'));
    assert.deepEqual(selection, {user:'Owner', tools:[...developerTools, 'hermes']});
    assert.doesNotMatch(bundle,/private-test-|9NT1R1C2HH7J|OpenAI\.ChatGPT/);
    assert.match(bundle,/9PLM9XGG6VKS/);
    assert.match(bundle,/OpenAI\.Codex_2p2nqsd0c76g0/);
  }
});

test('download endpoint returns the actual source and rejects non-GET requests', () => {
  for (const [handler, expected] of [[require('../api/gpu-script'), getGpuScript()], [require('../api/windows-policy-script'), getWindowsPolicyScript()]]) {
  for (const method of ['GET', 'POST']) {
    const headers = {};
    let status, body;
    handler({ method }, { setHeader(k,v) { headers[k] = v; }, status(n) { status = n; return this; }, end(s) { body = s; } });
    assert.equal(status, method === 'GET' ? 200 : 405);
    if (method === 'GET') { assert.equal(body, expected); assert.match(headers['Content-Disposition'], /attachment/); }
  }
  }
});

test('form defaults enable update policy and SSH, and submits actual choices', async () => {
  const html = fs.readFileSync(path.join(root, 'public/index.html'), 'utf8').replace(/\r\n/g, '\n');
  for (const id of ['disableWindowsUpdate', 'disableCrashReboot', 'enableSsh']) {
    const input = html.match(new RegExp('<input[^>]+id="' + id + '"[^>]*>'))[0];
    assert.equal(/\bchecked\b/.test(input), id !== 'disableCrashReboot');
  }
  const submit = html.match(/async function submitInstall\(\) \{[\s\S]*?\n    \}\n  <\/script>/)[0].replace(/\n  <\/script>$/, '');
  for (const updates of [false, true]) for (const crash of [false, true]) for (const ssh of [false, true]) {
    let request, session;
    const fields = { ip:'192.0.2.10', sshUser:'root', sshPort:'22', sshPassword:'test-only', os:'1', rdpUser:'test', rdpPassword:'test-only', rdpPort:'3389', windowsSshPort:'2222' };
    const elements = { btnConfirmSubmit:{}, installForm:{}, enableGpu:{checked:false}, enableAgentStack:{checked:false}, disableWindowsUpdate:{checked:updates}, disableCrashReboot:{checked:crash}, enableSsh:{checked:ssh} };
    await vm.runInNewContext('(' + submit + ')()', {
      FormData: class { get(name) { return fields[name] || ''; } getAll() { return ['node','python']; } },
      document: { getElementById(id) { return elements[id]; }, querySelector() { return {textContent:'Windows 10 Pro'}; } },
      currentAuthMethod:'password', agentStackForm:{read:async()=>({enableAgentStack:false})},
      browserHistory:{start(value) { session=value; return {url:'/console.html?job=test-install'}; }},
      window:{location:{}}, fetch:async (url, options) => { request=JSON.parse(options.body); return {status:200,json:async()=>({success:true})}; },
      alert(message) { throw new Error(message); }
    });
    for (const actual of [request, session]) {
      assert.equal(actual.disableWindowsUpdate, updates);
      assert.equal(actual.disableCrashReboot, crash);
      assert.equal(actual.enableSsh, ssh);
      assert.equal(actual.windowsSshPort, 2222);
      assert.equal(Array.from(actual.developerTools).join(','), 'node,python');
    }
  }
});

test('Windows settings are visible, only developer tools fold, and deployment only requires SSH', async () => {
  const html = fs.readFileSync(path.join(root, 'public/index.html'), 'utf8').replace(/\r\n/g, '\n');
  const form = html.match(/<form id="installForm">([\s\S]*?)<\/form>/)[1];
  const [connection, rest] = form.split('<h2 class="windows-options-heading">Pengaturan Windows (opsional)</h2>');
  for (const id of ['ip', 'sshPort', 'sshUser', 'sshPassword', 'sshKey']) assert.ok(connection.includes('id="' + id + '"'));
  const [options, dev] = rest.split('<details class="card developer-details" id="developerToolsPanel">');
  const [tools, submitButton] = dev.split('</details>');
  assert.doesNotMatch(options, /<details\b/);
  for (const id of ['enableAgentStack','agentOptions','developerChoice']) assert.ok(tools.includes('id="' + id + '"'));
  assert.match(tools, /type="checkbox" name="developerTools"/);
  for (const id of ['rdpUser', 'rdpPort', 'rdpPassword', 'windowsSshPort']) {
    assert.doesNotMatch(options.match(new RegExp('<input[^>]*id="' + id + '"[^>]*>'))[0], /\brequired\b/);
  }
  assert.ok(submitButton.includes('id="btnOpenConfirm"'));
  const submit = html.match(/async function submitInstall\(\) \{[\s\S]*?\n    \}\n  <\/script>/)[0].replace(/\n  <\/script>$/, '');
  for (const method of ['password', 'key']) {
    let request;
    const fields = { ip:'192.0.2.10', sshPort:'22', sshUser:'root', sshPassword:'test-only', sshKey:'test-key' };
    await vm.runInNewContext('(' + submit + ')()', {
      FormData: class { get(k) { return fields[k] || ''; } getAll() { return []; } },
      document: { getElementById:()=>({checked:false}), querySelector:()=>null },
      currentAuthMethod:method, agentStackForm:{read:async()=>({enableAgentStack:false})},
      browserHistory:{start:()=>({url:'/console.html?job=test-install'})}, window:{location:{}},
      fetch:async (url, opts) => { request=JSON.parse(opts.body); return {status:200,json:async()=>({success:true})}; },
      alert:msg=>{throw Error(msg);}
    });
    assert.equal(request.sshPassword, method === 'password' ? fields.sshPassword : '');
    assert.equal(request.sshKey, method === 'key' ? fields.sshKey : '');
    assert.equal(normalizeInstall(request).rdpPassword, 'ryudev');
    assert.equal(request.rdpUser,'Ryudev');
    assert.equal(request.rdpPort,3389);
  }
});

test('Express routes use the same detached installer and honor choices', async () => {
  const routes = new Map();
  const captured = [];
  const app = { use() {}, post(url, handler) { routes.set(url, handler); }, get(url, handler) { routes.set(url, handler); } };
  const express = Object.assign(() => app, { json() {}, urlencoded() {}, static() {} });
  const startHandler = loadApi(captured);
  const module = { exports: {} };
  vm.runInNewContext(fs.readFileSync(path.join(root, 'server.js'), 'utf8'), {
    module, __dirname: root, console, process: { env: {} },
    setInterval() { return { unref() {} }; }, setTimeout() { return { unref() {} }; },
    require: name => {
      if (name === 'express') return express;
      if (name === 'cors') return () => {};
      if (name === './api/start') return startHandler;
      return require(name.startsWith('.') ? path.resolve(root, name) : name);
    }
  });
  for (const enableGpu of [false, true]) for (const disableWindowsUpdate of [false, true]) for (const disableCrashReboot of [false, true]) {
    await routes.get('/api/install')({ method:'POST', body: { ip: '192.0.2.10', sshPassword: 'test-only', enableGpu, disableWindowsUpdate, disableCrashReboot } }, { setHeader() {}, status() {return this;}, json(data) { assert.equal(data.success, true); } });
    const runner = captured.at(-1);
    assert.equal(runner.includes(buildGpuPatchSnippet()), enableGpu);
    assert.equal(runner.includes('function Set-RdpWindowsPolicy'), disableWindowsUpdate || disableCrashReboot);
    assert.doesNotMatch(runner, /raw\.githubusercontent\.com\/RyuGameDev/);
  }
  assert.equal(routes.get('/api/install'), routes.get('/api/start'));
  assert.equal(routes.get('/api/poll'), require('../api/poll'));
});

test('policy options default to off and accept only explicit true values', () => {
  for (const value of [undefined, null, false, 'false', 0, '0', '', 'yes']) assert.equal(isEnabled(value), false);
  for (const value of [true, 'true', 1, '1']) assert.equal(isEnabled(value), true);
  assert.equal(buildWindowsPolicyPatchSnippet(), '');
});

test('lockout and UAC choices start unchecked and only apply to the confirmed installation', async () => {
  const html = fs.readFileSync(path.join(root, 'public/index.html'), 'utf8');
  for (const id of ['disableAccountLockout', 'autoApproveAdminPrompts']) {
    const input = html.match(new RegExp('<input[^>]+id="' + id + '"[^>]*>'))[0];
    assert.match(input, /type="checkbox"/);
    assert.match(input, /autocomplete="off"/);
    assert.doesNotMatch(input, /\bchecked\b/);
    assert.ok(!require('../public/install-history').preferenceFields.checks.includes(id));
  }
  const fields = {};
  const field = id => fields[id] ??= {value:'', checked:false, classList:{add(){},remove(){}}};
  field('ip').value = '192.0.2.10';
  field('sshPassword').value = 'fixture-only';
  field('sshUser').value = 'root';
  field('rdpPassword').value = 'fixture-only';
  let request, session;
  const ctx = vm.createContext({
    FormData:class { get(id){return field(id).value;} getAll(){return [];} },
    document:{getElementById:field, querySelectorAll:()=>[], querySelector:()=>null},
    agentStackForm:{read:async()=>({}),summary:()=>''}, developerTools:{labels:()=>[]},
    browserHistory:{start(value){session=value;return {url:'/console'};}}, window:{location:{}},
    fetch:async (url,opts)=>{request=JSON.parse(opts.body);return {status:200,json:async()=>({success:true})};},
    alert(message){throw Error(message);}
  });
  vm.runInContext(html.match(/<script>([\s\S]*?)<\/script>/)[1],ctx);
  for (const [selected, auto] of [[false,false],[true,false],[false,true],[true,true],[false,false]]) {
    if (selected) field('disableAccountLockout').checked = true;
    if (auto) field('autoApproveAdminPrompts').checked = true;
    vm.runInContext('showConfirmModal()',ctx);
    assert.equal(field('sumLockout').textContent, selected ? 'Nonaktif untuk semua akun lokal' : 'Bawaan Windows');
    assert.equal(field('sumAdminPrompts').textContent, auto ? 'Otomatis untuk semua admin' : 'Bawaan Windows');
    assert.equal(field('sumAdminPrompts').className, auto ? 'policy-warning' : '');
    await vm.runInContext('submitInstall()',ctx);
    assert.equal(request.disableAccountLockout, selected ? true : undefined);
    assert.equal(request.autoApproveAdminPrompts, auto ? true : undefined);
    assert.equal(session.disableAccountLockout, undefined);
    assert.equal(session.autoApproveAdminPrompts, undefined);
    assert.equal(field('disableAccountLockout').checked, false);
    assert.equal(field('autoApproveAdminPrompts').checked, false);
  }
});

test('changing the target or restoring a page clears security exceptions', () => {
  const fields = new Map();
  const field = id => {
    if (!fields.has(id)) fields.set(id, new EventTarget());
    return fields.get(id);
  };
  field('installForm').querySelectorAll = () => [];
  field('jobHistoryList').replaceChildren = () => {};
  const window = Object.assign(new EventTarget(), {location:{search:'?setup=1'}});
  vm.runInNewContext(fs.readFileSync(path.join(root, 'public/installer-form.js'), 'utf8'), {
    window, URLSearchParams, document:{getElementById:field},
    browserHistory:{open:()=>null, getPreferences:()=>null, list:()=>[]},
    developerTools:{catalog:[]}, bindWindowsProductKeyForm:()=>({})
  });
  for (const [target, event] of [[field('ip'),'input'], [field('sshPort'),'input'], [window,'pageshow']]) {
    field('disableAccountLockout').checked = true;
    field('autoApproveAdminPrompts').checked = true;
    target.dispatchEvent(new Event(event));
    assert.equal(field('disableAccountLockout').checked, false);
    assert.equal(field('autoApproveAdminPrompts').checked, false);
  }
});

test('UAC auto-approval needs explicit boolean consent and is independent of the other policies', async t => {
  const body = {ip:'192.0.2.10',sshPassword:'fixture-only',disableWindowsUpdate:false,disableCrashReboot:false,enableGpu:false,enableSsh:false};
  for (const choice of [undefined, null, false, 'false', 'true', 1, [], {}, true]) {
    const captured = [];
    await loadApi(captured)({method:'POST',body:{...body,autoApproveAdminPrompts:choice}},{
      setHeader(){},status(code){assert.equal(code,200);return this;},
      json(result){assert.equal(result.data.autoApproveAdminPrompts, choice===true);}
    });
    const runner = captured[1];
    assert.equal(runner.includes('function Set-RdpWindowsPolicy'), choice===true);
    if (choice===true) assert.ok(runner.includes(buildWindowsPolicyPatchSnippet({autoApproveAdminPrompts:true})));
  }
  for (const combined of [false,true]) {
    const dir = fixture(t, original);
    const snippet = buildWindowsPolicyPatchSnippet({autoApproveAdminPrompts:true,
      disableWindowsUpdate:combined, disableCrashReboot:combined, disableAccountLockout:combined});
    fs.writeFileSync(path.join(dir,'bundle.sh'),snippet);
    run(dir,'sh bundle.sh');
    run(dir,'sh ' + quote(patcher(dir)) + ' initrd/trans.sh');
    fs.mkdirSync(path.join(dir,'windows'));
    run(dir,'os_dir=windows sh initrd/trans.sh');
    const bat = fs.readFileSync(path.join(dir,'windows/windows-policy.bat'),'utf8');
    assert.match(bat, / -AutoApproveAdminPrompts /);
    for (const option of ['DisableWindowsUpdate','DisableCrashReboot','DisableAccountLockout']) {
      assert.equal(bat.includes('-' + option), combined);
    }
    assert.doesNotMatch(bat, /-Restore/);
  }
});

test('only an explicit opt-in can pass the standalone lockout switch from the API to Windows', async t => {
  const body = {ip:'192.0.2.10',sshPassword:'fixture-only',disableWindowsUpdate:false,disableCrashReboot:false,enableGpu:false,enableSsh:false};
  for (const choice of [undefined, false, 'false', 'true', 1, [], {}, true]) {
    const captured = [];
    await loadApi(captured)({method:'POST',body:{...body,disableAccountLockout:choice}},{
      setHeader(){},status(code){assert.equal(code,200);return this;},
      json(result){assert.equal(result.data.disableAccountLockout, choice===true);}
    });
    const runner = captured[1];
    assert.equal(runner.includes('function Set-RdpWindowsPolicy'),choice===true);
    if (choice !== true) continue;
    const dir = fixture(t, original);
    const snippet = buildWindowsPolicyPatchSnippet({disableAccountLockout:true});
    assert.ok(runner.includes(snippet));
    fs.writeFileSync(path.join(dir,'bundle.sh'),snippet);
    run(dir,'sh bundle.sh');
    run(dir,'sh ' + quote(patcher(dir)) + ' initrd/trans.sh');
    fs.mkdirSync(path.join(dir,'windows'));
    run(dir,'os_dir=windows sh initrd/trans.sh');
    const bat = fs.readFileSync(path.join(dir,'windows/windows-policy.bat'),'utf8');
    assert.match(bat, /-Unattended -DisableAccountLockout /);
    assert.doesNotMatch(bat, /-DisableWindowsUpdate|-DisableCrashReboot|-AutoApproveAdminPrompts/);
  }
});

for (const lockout of [false, true]) for (const [updates, crash] of [[true, false], [false, true], [true, true]]) {
  test(`policy and Chrome hooks coexist: update=${updates}, crash=${crash}, lockout=${lockout}`, t => {
    const dir = fixture(t, original);
    const options = { disableWindowsUpdate: updates, disableCrashReboot: crash, disableAccountLockout: lockout };
    fs.writeFileSync(path.join(dir, 'bundle.sh'), buildWindowsPolicyPatchSnippet(options) + buildGpuPatchSnippet());
    run(dir, 'sh bundle.sh');
    const reinstall = fs.readFileSync(path.join(dir, 'reinstall.sh'), 'utf8');
    const hooks = [...reinstall.matchAll(/sh "([^"]+)" "\$initrd_dir\/trans.sh"/g)].map(m => m[1]);
    assert.equal(hooks.length, 2);
    for (const hook of hooks) run(dir, 'sh ' + quote(hook) + ' initrd/trans.sh');
    const trans = fs.readFileSync(path.join(dir, 'initrd/trans.sh'), 'utf8');
    for (const hook of hooks) run(dir, 'sh ' + quote(hook) + ' initrd/trans.sh');
    assert.equal(fs.readFileSync(path.join(dir, 'initrd/trans.sh'), 'utf8'), trans);
    fs.mkdirSync(path.join(dir, 'windows'));
    const order = run(dir, 'os_dir=' + quote(unixPath(path.join(dir, 'windows'))) + '; export os_dir; . ./initrd/trans.sh; printf "%s" "$bats"');
    assert.equal(order, 'windows-set-netconf-eth0.bat windows-policy.bat windows-gpu.bat');
    const bat = fs.readFileSync(path.join(dir, 'windows/windows-policy.bat'), 'utf8');
    assert.equal(bat.includes('-DisableWindowsUpdate'), updates);
    assert.equal(bat.includes('-DisableCrashReboot'), crash);
    assert.equal(bat.includes('-DisableAccountLockout'), lockout);
    assert.doesNotMatch(bat, /-AutoApproveAdminPrompts/);
    assert.equal(fs.readFileSync(path.join(dir, 'windows/configure_windows_policy.ps1'), 'utf8'), getWindowsPolicyScript() + '\n\n');
  });
}

test('browser inline scripts compile after replacing the execute button with a download', () => {
  for (const name of ['index', 'console']) {
    const html = fs.readFileSync(path.join(root, 'public', name + '.html'), 'utf8');
    for (const match of html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/g)) new vm.Script(match[1]);
  }
});

test('startup registers notifications, SSH and developer tools before the Chrome download', async t => {
  const dir = fixture(t, original);
  const captured = [];
  const env = {TELEGRAM_BOT_TOKEN:'100000:testing_only_bot_token_123456',TELEGRAM_CHAT_ID:'123456',PUBLIC_BASE_URL:'https://example.test'};
  const body = {ip:'192.0.2.10',sshPassword:'fixture-only',rdpUser:'RyuTest',rdpPort:3390,windowsSshPort:2222,
    enableSsh:true,enableGpu:true,disableWindowsUpdate:true,developerTools:['rust','git']};
  await loadApi(captured,env)({method:'POST',body},{
    setHeader(){},status(code){assert.equal(code,200);return this;},json(result){assert.equal(result.success,true);}
  });
  const runner = captured[1];
  assert.ok(!runner.includes(env.TELEGRAM_BOT_TOKEN));
  const start = runner.indexOf('echo "[*] Menyiapkan windows-policy..."');
  const end = runner.indexOf('echo "[*] Menjalankan instalasi Windows..."');
  assert.ok(start > 0 && end > start);
  fs.writeFileSync(path.join(dir, 'bundle.sh'), runner.slice(start,end));
  run(dir, 'sh bundle.sh');
  const hooks = [...fs.readFileSync(path.join(dir,'reinstall.sh'),'utf8').matchAll(/sh "([^"]+)" "\$initrd_dir\/trans.sh"/g)].map(m => m[1]);
  assert.equal(hooks.length, 4);
  for (const hook of hooks) run(dir, 'sh ' + quote(hook) + ' initrd/trans.sh');
  fs.mkdirSync(path.join(dir,'windows/Windows/System32'),{recursive:true});
  const order = run(dir, 'os_dir=' + quote(unixPath(path.join(dir,'windows'))) + '; export os_dir; . ./initrd/trans.sh; printf "%s" "$bats"');
  assert.equal(order, 'windows-set-netconf-eth0.bat windows-policy.bat windows-access.bat windows-developer-tools.bat windows-gpu.bat');
  const payload = fs.readFileSync(path.join(dir,'windows/configure_windows_access.ps1'),'utf8');
  const config = JSON.parse(payload.match(/\$RdpAccessConfiguration = @'\n(.*)\n'@/)[1]);
  assert.equal(config.windowsSshPort, 2222);
  assert.equal(config.rdpUser, 'RyuTest');
  assert.equal(config.notifyUrl, 'https://example.test/api/notify-ready');
  const notifications = require('../lib/notifications');
  const job = notifications.readNotificationTicket(config.notifyTicket, notifications.notificationSettings(env));
  assert.equal(job.rdpPort,3390);
  assert.equal(job.ip,body.ip);
  assert.match(payload,/RdpInstaller-NotifyReady/);
  assert.match(fs.readFileSync(path.join(dir,'windows/Windows/System32/rdp-developer-tools.ps1'),'utf8'), /Register-DevMachineTask/);
  assert.doesNotMatch(payload, /TELEGRAM_BOT_TOKEN|api\.telegram\.org/);
  assert.equal(buildWindowsAccessPatchSnippet({enableSsh:false}), '');
});

test('Windows startup receives tunnel credentials through SSH stdin only', async t => {
  const dir = fixture(t, original);
  const tunnelCredentials = {TunnelID:'d5219318-5661-4136-8d82-973ab8fc1571',AccountTag:'a'.repeat(32),TunnelSecret:Buffer.alloc(32,3).toString('base64')};
  const options = {ip:'192.0.2.10',sshPassword:'dummy-linux',rdpUser:'test',rdpPassword:"fixture $&' test",
    webuiAccess:'tunnel',tunnelHostname:'chat.example.com',tunnelCredentials,enableAgentStack:true,
    dashboardAccess:'tunnel',dashboardTunnelHostname:'admin.example.com'};
  const captured = [];
  let response;
  await loadApi(captured,{VERCEL:'1'})({method:'POST',headers:{'x-forwarded-for':'192.0.2.25'},body:options},{
    setHeader(){},status(code){assert.equal(code,200);return this;},json(data){response=data;}
  });
  assert.equal(response.data.enableAgentStack,true);
  assert.doesNotMatch(JSON.stringify(response),/dummy-linux|fixture|TunnelSecret/);
  const [command,runner]=captured;
  assert.ok(command.length<1024 && command.includes(' -eq '+Buffer.byteLength(runner)+';'));
  const snippet=buildAgentStackPatchSnippet(normalizeInstall(options,'192.0.2.25'));
  assert.ok(runner.includes(snippet));
  fs.writeFileSync(path.join(dir,'bundle.sh'),snippet);
  run(dir,'sh bundle.sh');
  run(dir,'sh '+quote(patcher(dir))+' initrd/trans.sh');
  const protectedDir=path.join(dir,'windows/Windows/System32/config');
  fs.mkdirSync(protectedDir,{recursive:true});
  run(dir,'os_dir='+quote(unixPath(path.join(dir,'windows')))+'; export os_dir; sh initrd/trans.sh');
  const script=fs.readFileSync(path.join(protectedDir,'rdp-configure_agent_stack.ps1'),'utf8');
  const config=JSON.parse(script.match(/\$AgentStackConfiguration = @'\n(.*)\n'@/)[1]);
  assert.equal(config.rdpPassword,options.rdpPassword);
  assert.deepEqual(config.tunnel.credentials,tunnelCredentials);
  assert.equal(config.dashboard.tunnel.hostname,'admin.example.com');
  assert.equal(config.dashboard.adminIp,'192.0.2.25');
  assert.deepEqual(config.dashboard.tunnel.credentials,tunnelCredentials);
  assert.ok(script.includes('def complete_marker(') && !script.includes('# RDP_TLS_PYTHON'));
  assert.equal(buildAgentStackPatchSnippet({enableAgentStack:false}),'');
});

test('profile bytes travel separately through the initrd configs directory and protected Windows staging',t=>{
  const dir=fixture(t,original);
  fs.copyFileSync(path.join(root,'scripts/prepare_startup.sh'),path.join(dir,'prepare.sh'));
  const data=Buffer.alloc(220000,197);
  fs.writeFileSync(path.join(dir,'source.zip'),data);
  fs.writeFileSync(path.join(dir,'payload.ps1'),'# fixture');
  fs.writeFileSync(path.join(dir,'initrd/initrd-network.sh'),'');
  run(dir,'sh prepare.sh reinstall.sh payload.ps1 agent-stack source.zip');
  run(dir,'initrd_dir=initrd sh reinstall.sh');
  assert.deepEqual(fs.readFileSync(path.join(dir,'initrd/configs/rdp-hermes-profile.zip')),data);
  const trans=fs.readFileSync(path.join(dir,'initrd/trans.sh'),'utf8');
  assert.ok(trans.includes('cp /configs/rdp-hermes-profile.zip'));
  // Simulate the installer switching root into Alpine without touching the host's /configs.
  fs.writeFileSync(path.join(dir,'mounted.sh'),trans.replace('cp /configs/rdp-hermes-profile.zip','cp initrd/configs/rdp-hermes-profile.zip'));
  const dest=path.join(dir,'windows/Windows/System32/config');
  fs.mkdirSync(dest,{recursive:true});
  run(dir,'os_dir=windows sh mounted.sh');
  assert.deepEqual(fs.readFileSync(path.join(dest,'rdp-hermes-profile.zip')),data);
});
