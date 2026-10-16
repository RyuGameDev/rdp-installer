const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const { EventEmitter } = require('node:events');
const { spawnSync } = require('node:child_process');
const { buildGpuPatchSnippet, getGpuScript } = require('../lib/gpu-setup');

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
  assert.match(bat, /if not "%gpu_exit%"=="0" exit \/b %gpu_exit%/);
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

function loadApi(captured) {
  class FakeClient extends EventEmitter {
    connect() { queueMicrotask(() => this.emit('ready')); }
    end() {}
    exec(command, callback) {
      captured.push(command);
      const stream = new EventEmitter();
      callback(null, stream);
      queueMicrotask(() => { stream.emit('data', Buffer.from('LAUNCHED')); stream.emit('close'); });
    }
  }
  const module = { exports: {} };
  vm.runInNewContext(fs.readFileSync(path.join(root, 'api/start.js'), 'utf8'), {
    module, require: name => name === 'ssh2' ? { Client: FakeClient } : require(path.resolve(root, 'api', name)),
    Buffer, setTimeout, clearTimeout, Date
  });
  return module.exports;
}

for (const enabled of [false, true]) {
  test('Vercel start emits a complete installer with WARP ' + (enabled ? 'on' : 'off'), async t => {
    const captured = [];
    let response;
    const res = { setHeader() {}, status(code) { assert.equal(code, 200); return this; }, json(data) { response = data; } };
    await loadApi(captured)({ method: 'POST', body: { ip: '192.0.2.10', sshPassword: 'test-only', enableGpu: enabled } }, res);
    assert.equal(response.success, true);
    assert.equal(response.data.enableGpu, enabled);
    const encoded = captured[0].match(/^echo "([A-Za-z0-9+/=]+)"/)[1];
    const runner = Buffer.from(encoded, 'base64').toString('utf8');
    assert.equal(runner.includes('RDP_CHROME_WARP_PAYLOAD'), enabled);
    assert.doesNotMatch(runner, /raw\.githubusercontent\.com\/RyuGameDev/);
    const dir = fixture(t, original);
    fs.writeFileSync(path.join(dir, 'runner.sh'), runner);
    run(dir, 'bash -n runner.sh', 0, bash);
  });
}

test('download endpoint returns the actual source and rejects non-GET requests', () => {
  const handler = require('../api/gpu-script');
  for (const method of ['GET', 'POST']) {
    const headers = {};
    let status, body;
    handler({ method }, { setHeader(k,v) { headers[k] = v; }, status(n) { status = n; return this; }, end(s) { body = s; } });
    assert.equal(status, method === 'GET' ? 200 : 405);
    if (method === 'GET') { assert.equal(body, getGpuScript()); assert.match(headers['Content-Disposition'], /attachment/); }
  }
});

test('Express installation uses the shared payload and honors the disabled option', () => {
  const routes = new Map();
  const captured = [];
  const app = { use() {}, post(url, handler) { routes.set(url, handler); }, get() {} };
  const express = Object.assign(() => app, { json() {}, urlencoded() {}, static() {} });
  class FakeClient extends EventEmitter {
    connect() { this.emit('ready'); }
    end() {}
    exec(command, options, callback) { captured.push(command); callback(null, new EventEmitter()); }
  }
  const module = { exports: {} };
  vm.runInNewContext(fs.readFileSync(path.join(root, 'server.js'), 'utf8'), {
    module, __dirname: root, console, process: { env: {} },
    require: name => {
      if (name === 'express') return express;
      if (name === 'cors') return () => {};
      if (name === 'ssh2') return { Client: FakeClient };
      return require(name.startsWith('.') ? path.resolve(root, name) : name);
    }
  });
  for (const enableGpu of [false, true]) {
    routes.get('/api/install')({ body: { ip: '192.0.2.10', sshPassword: 'test-only', enableGpu } }, { json(data) { assert.equal(data.success, true); } });
    const runner = captured.at(-1);
    assert.equal(runner.includes(buildGpuPatchSnippet()), enableGpu);
    assert.doesNotMatch(runner, /raw\.githubusercontent\.com\/RyuGameDev/);
  }
});

test('browser inline scripts compile after replacing the execute button with a download', () => {
  for (const name of ['index', 'console']) {
    const html = fs.readFileSync(path.join(root, 'public', name + '.html'), 'utf8');
    for (const match of html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/g)) new vm.Script(match[1]);
  }
});
