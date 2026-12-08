const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { spawnSync } = require('node:child_process');
const { publicLogs, rebootStarted } = require('../lib/public-logs');

const root = path.resolve(__dirname, '..');
const sh = process.env.TEST_SH || (process.platform === 'win32' ? 'C:/Program Files/Git/usr/bin/dash.exe' : '/bin/sh');
const posix = p => p.replaceAll('\\', '/').replace(/^([A-Za-z]):/, (_, drive) => '/' + drive.toLowerCase());
const uuid = '00112233-4455-6677-8899-aabbccddeeff';
const token = 'linode-ext4:' + uuid + ':53687091200';

function fixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'rdp-linode-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  function put(file, contents) {
    const target = path.join(dir, file);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, contents + '\n', { mode: 0o700 });
  }
  function cmd(name, body) { put('bin/' + name, '#!/bin/sh\nset -eu\n' + body); }
  cmd('cloud-id', 'echo "$CLOUD_ID"');
  cmd('readlink', 'echo "$2"');
  cmd('findmnt', 'case "$*" in *SOURCE*) echo "/dev/$ROOT_DISK" ;; *) echo "8:16" ;; esac');
  cmd('uname', 'case "$1" in -m) echo x86_64 ;; -r) echo "$KERNEL" ;; esac');
  for (const tool of ['grub-reboot', 'grub-mkconfig', 'grub-editenv']) cmd(tool, 'exit 0');
  cmd('lsblk', [
    'case "$*" in',
    '"-dnro NAME,TYPE") cat "$STATE/disks" ;;',
    '"-dnro LOG-SEC "*) echo 512 ;;',
    '"-dnro TYPE "*) cat "$STATE/${3##*/}.type" ;;',
    '"-nr -o TYPE "*) cat "$STATE/${4##*/}.tree" ;;',
    '"-bdnro SIZE,RO "*) cat "$STATE/${3##*/}.size" ;;',
    '"-bdnro SIZE "*) cut -d" " -f1 "$STATE/${3##*/}.size" ;;',
    '*) exit 1 ;; esac'
  ].join('\n'));
  cmd('blkid', 'dev=${4##*/}; [ -f "$STATE/$dev.sig" ] || exit 2; cat "$STATE/$dev.sig"');
  cmd('sfdisk', [
    '[ "$1" = --dump ]',
    'sig="$STATE/${2##*/}.sig"; grep -qx PTTYPE=dos "$sig" || exit 1',
    'echo "label: dos"; sed -n "s/^PTUUID=/label-id: 0x/p" "$sig"'
  ].join('\n'));
  cmd('curl', 'echo "$4" >> "$STATE/downloads"; cp "$STATE/mirror/${4##*/}" "$3"');
  cmd('wget', 'exit 1');
  put('sys/class/dmi/id/sys_vendor', 'Linode');
  put('sys/class/dmi/id/bios_vendor', 'Linode');
  put('proc/cmdline', 'BOOT_IMAGE=/boot/vmlinuz root=UUID=' + uuid);
  put('boot/grub/grub.cfg', 'load_env\nset default="${next_entry}"\nsource $prefix/custom.cfg');
  put('disks', 'sda disk\nsdb disk\nsdc disk');
  put('sda.sig', 'TYPE=swap\nUUID=bbccdde1-bbcc-ddee-ff00-001122334455');
  put('sdb.sig', 'TYPE=ext4\nUUID=' + uuid);
  put('sdc.sig', 'PTTYPE=gpt\nPTUUID=11112233-4455-6677-8899-aabbccddeeff');
  put('sdb.size', '53687091200 0');
  put('sdb.type', 'disk');
  put('sdb.tree', 'disk');
  fs.mkdirSync(path.join(dir, 'stage'));
  const env = { STATE:posix(dir), ROOT_DISK:'sdb', CLOUD_ID:'', KERNEL:'5.15.0-generic',
    RDP_INSTALLER_BOOT_DIR:posix(path.join(dir, 'stage')) };
  const helper = posix(path.join(root, 'scripts/linode_disk.sh'));
  function run(file, args, status = 0) {
    const result = spawnSync(sh, ['-c', 'PATH="$STATE/bin:/usr/bin:/bin:$PATH"; export PATH; exec sh "$@"', 'test', file, ...args], {
      encoding:'utf8', cwd:dir, env:{ ...process.env, ...env }, timeout:30000
    });
    assert.equal(result.status, status, result.error?.message || result.stderr || result.stdout);
    return result;
  }
  const probe = (status = 0) => run(helper, ['probe', posix(dir)], status);
  const resolve = (status = 0, id = '') => run(helper, ['resolve', token, id], status);
  return { dir, put, cmd, env, run, probe, resolve, helper };
}

test('Linode follows the mounted root and resolves a renamed disk independently in Alpine', t => {
  const f = fixture(t);
  assert.equal(f.probe().stdout.trim(), 'linode sdb ' + token);
  f.put('disks', 'vda disk\nsda disk\nsdc disk');
  f.put('vda.sig', 'TYPE=ext4\nUUID=' + uuid);
  f.put('vda.size', '53687091200 0');
  f.put('vda.tree', 'disk');
  assert.equal(f.resolve().stdout.trim(), 'vda');
  f.put('vda.sig', 'PTTYPE=dos\nPTUUID=1234abcd');
  f.put('vda.tree', 'disk\npart\npart');
  assert.equal(f.resolve(0, '1234abcd').stdout.trim(), 'vda');
  assert.equal(f.run(f.helper, ['partition-id','vda',token]).stdout.trim(), '1234abcd');
  assert.match(f.resolve(1).stderr, /DISK_UNSAFE/);
  f.put('sdc.sig', 'PTTYPE=dos\nPTUUID=1234abcd');
  assert.match(f.resolve(1, '1234abcd').stderr, /DISK_UNSAFE/);
});

test('Linode refuses a missing, duplicated, read-only, resized or partitioned target and invalid boot profiles', t => {
  const f = fixture(t);
  for (const [name, bad, good] of [
    ['sdb.size','53687091200 1','53687091200 0'],
    ['sdb.tree','disk\npart','disk'], ['sdb.sig','TYPE=swap','TYPE=ext4\nUUID=' + uuid],
    ['sdc.sig','TYPE=ext4\nUUID=' + uuid,'PTTYPE=gpt']
  ]) {
    f.put(name,bad);
    assert.match(f.probe(1).stderr, /DISK_UNSAFE/);
    f.put(name,good);
  }
  f.put('sdb.size','10737418240 0');
  assert.match(f.resolve(1).stderr, /DISK_UNSAFE/);
  f.put('sdb.size','53687091200 0');
  f.env.KERNEL = '6.8-linode';
  assert.match(f.probe(1).stderr, /BOOT_UNSUPPORTED/);
  f.env.KERNEL = '5.15.0-generic';
  f.put('proc/cmdline','root=/dev/sdb');
  assert.match(f.probe(1).stderr, /BOOT_UNSUPPORTED/);
  f.put('proc/cmdline','BOOT_IMAGE=/vmlinuz');
  f.put('boot/grub/grub.cfg','unsupported config');
  assert.match(f.probe(1).stderr, /BOOT_UNSUPPORTED/);
});

test('UpCloud keeps the original upstream script byte-for-byte; partitioned Linode uses standard detection', t => {
  const f = fixture(t);
  f.put('sdb.type','part');
  assert.equal(f.probe().stdout.trim(), 'standard');
  f.put('sys/class/dmi/id/sys_vendor', 'UpCloud');
  f.put('sys/class/dmi/id/bios_vendor', 'SeaBIOS');
  f.env.CLOUD_ID = 'linode'; // A cloned installation may have stale cloud-init data.
  f.cmd('findmnt','exit 90');
  assert.equal(f.probe().stdout.trim(), 'standard');
  // Pass only the test system root to the real provider probe.
  f.put('probe.sh','exec sh "$HELPER" probe "$STATE"');
  f.env.HELPER = f.helper;
  f.put('mirror/reinstall.sh','#!/bin/bash\n# upstream fixture, includes literal escapes: \\n \\t');
  const prepare = posix(path.join(root, 'scripts/prepare_reinstall.sh'));
  f.run(prepare, [posix(path.join(f.dir,'probe.sh'))]);
  assert.deepEqual(fs.readFileSync(path.join(f.dir,'reinstall.sh')),fs.readFileSync(path.join(f.dir,'mirror/reinstall.sh')));
  assert.match(fs.readFileSync(path.join(f.dir,'downloads'),'utf8'), /\/main\/reinstall\.sh\n$/);
  assert.equal(fs.existsSync(path.join(f.dir,'stage/linode-trans.sh')),false);

  f.put('probe.sh','echo "linode sdb ' + token + '"');
  f.put('mirror/trans.sh','# wrong version');
  f.put('mirror/windows-setup.bat','rem wrong version');
  f.run(prepare, [posix(path.join(f.dir,'probe.sh'))], 1);
  assert.deepEqual(fs.readFileSync(path.join(f.dir,'reinstall.sh')),fs.readFileSync(path.join(f.dir,'mirror/reinstall.sh')));
});

test('pinned Linode installer carries the verified disk identity and resolver into Alpine before formatting', t => {
  const f = fixture(t);
  const fixtureDir = process.env.RDP_TEST_UPSTREAM_DIR;
  if (fixtureDir) {
    fs.mkdirSync(path.join(f.dir, 'mirror'));
    for (const file of ['reinstall.sh', 'trans.sh', 'windows-setup.bat']) {
      fs.copyFileSync(path.join(fixtureDir, file), path.join(f.dir, 'mirror', file));
    }
  } else {
    // Minimal upstream hook points make the normal suite independent of the network.
    // With the real upstream inputs, preparation also verifies the production checksums.
    f.cmd('sha256sum', '[ "$1" = -c ] && cat >/dev/null');
    f.put('mirror/reinstall.sh', [
      'confhome=old','confhome_cn=old','find_main_disk() {','    :','}',
      '    curl -Lo $initrd_dir/trans.sh $confhome/trans.sh',
      '    chmod a+x $initrd_dir/trans.sh $initrd_dir/initrd-network.sh'
    ].join('\n'));
    f.put('mirror/trans.sh', [
      'find_xda() {','    exit 99','}', 'trans() {','    if [ -z "$xda" ]; then',
      '        find_xda','    fi','            create_part','            mount_part_for_iso_installer',
      '    download $confhome/windows-setup.bat $startnet_cmd',
      '        info "Unmount install.wim"',
      '        grub-install --target i386-pc --boot-directory="$(get_path_in_correct_case /os/boot)" /dev/$xda',
      '        cat <<EOF >/os/boot/grub/grub.cfg','old menu','EOF','}'
    ].join('\n'));
    f.put('mirror/windows-setup.bat', [
      '(if "%BootType%"=="efi" (','    echo create part primary',') else (',
      '    echo select part 1','    echo delete part override','    echo create part primary',
      '    echo format fs=ntfs quick','    echo active',')) > X:\\diskpart.txt'
    ].join('\r\n'));
  }
  f.env.HELPER = f.helper;
  f.put('source.sh','case "$1" in probe) exec sh "$HELPER" probe "$STATE" ;; rom-prepare) test "$2" = /configs/rdp-linode-rom ;; *) exec sh "$HELPER" "$@" ;; esac');
  f.run(posix(path.join(root,'scripts/prepare_reinstall.sh')), [posix(path.join(f.dir,'source.sh'))]);
  const host = fs.readFileSync(path.join(f.dir,'reinstall.sh'),'utf8');
  assert.ok(host.includes('xda=sdb\nmain_disk=' + token + '\n_bootloader_type=grub\nfind_main_disk()'));
  assert.ok(!host.includes('curl -Lo $initrd_dir/trans.sh'));
  assert.match(host,/chmod a\+x \$initrd_dir\/trans\.sh \$initrd_dir\/initrd-network\.sh/);
  fs.mkdirSync(path.join(f.dir, 'initrd'));
  const copies = host.match(/^    cp "\$RDP_INSTALLER_BOOT_DIR\/linode-trans[^\n]*\n[^\n]*\n[^\n]*\n[^\n]*/m)[0];
  f.put('initrd.sh', 'initrd_dir="$STATE/initrd"\n' + copies);
  f.run(posix(path.join(f.dir,'initrd.sh')), []);
  const trans = fs.readFileSync(path.join(f.dir,'initrd/trans.sh'),'utf8');
  const bat = fs.readFileSync(path.join(f.dir,'initrd/configs/rdp-linode-startnet.cmd'),'utf8').replace(/\r/g,'');
  const bios = bat.match(/\(if "%BootType%"=="efi" \([\s\S]*?^\) else \(([\s\S]*?)^\)\) > X:\\diskpart\.txt/m)[1];
  assert.match(bios,/echo select part 1[\s\S]*echo format fs=ntfs quick[\s\S]*echo active/);
  assert.doesNotMatch(bios,/echo (delete|create) part/);
  assert.match(trans,/cp \/configs\/rdp-linode-startnet\.cmd "\$startnet_cmd"/);
  assert.match(trans,/unset xda\n    if \[ -z "\$xda" \]; then\n        find_xda/);
  assert.match(trans,/create_part\n\s+new_id=\$\(sh \/configs\/rdp-linode-disk\.sh partition-id [^\n]+\n\s+set_config rdp-linode-ptuuid "\$new_id"\n\s+mount_part_for_iso_installer/);
  assert.match(trans,/windows-grub [^\n]+\n\s+info "Unmount install\.wim"/);
  assert.match(trans,/windows-grub "\$win_grub"[^\n]+\n\s+sh [^\n]+ rom-install "\$xda" "\$\(xda os\)"/);
  assert.doesNotMatch(trans,/grub-install --target i386-pc --boot-directory="\$\(get_path_in_correct_case \/os\/boot\)"/);
  f.put('syntax.sh','bash -n reinstall.sh && bash -n initrd/trans.sh');
  f.run(posix(path.join(f.dir,'syntax.sh')), []);
  const resolver = trans.match(/^find_xda\(\) \{[\s\S]*?^\}/m)[0];
  f.put('alpine.sh', [
    'apk() { :; }', 'error_and_exit() { exit 1; }','get_config() { return 1; }',
    resolver.replaceAll('/configs/rdp-linode-disk.sh','"$STATE/initrd/configs/rdp-linode-disk.sh"'),
    'main_disk=' + token,'xda=sda','find_xda','echo "$xda"'
  ].join('\n'));
  assert.equal(f.run(posix(path.join(f.dir,'alpine.sh')), []).stdout.trim(), 'sdb');
  f.put('sdb.sig', 'TYPE=swap');
  f.run(posix(path.join(f.dir,'alpine.sh')), [], 1);
});

test('Windows image contains a GRUB entry that follows the reformatted Windows partition by marker', t => {
  const f = fixture(t);
  const directory = path.join(f.dir, 'Windows image/Boot/grub');
  f.put('i386-pc/ntldr.mod','ntldr fixture');
  f.put('i386-pc/ntfs.mod','ntfs fixture');
  f.put('i386-pc/moddep.lst','module dependencies');
  const args = ['windows-grub', posix(directory), token, posix(path.join(f.dir,'i386-pc'))];
  f.run(f.helper,args);
  const cfg = fs.readFileSync(path.join(directory,'grub.cfg'),'utf8');
  const marker = 'rdp-linode-' + uuid + '.tag';
  assert.ok(fs.existsSync(path.join(directory,marker)));
  assert.equal(fs.readFileSync(path.join(directory,'i386-pc/ntfs.mod'),'utf8'),'ntfs fixture\n');
  assert.ok(cfg.includes('if [ -f /rdp-linode/' + marker));
  assert.match(cfg,/for loader in \/bootmgr \/BOOTMGR/);
  assert.match(cfg,/ntldr "\$loader"/);
  f.run(f.helper,args);
  fs.unlinkSync(path.join(directory,marker));
  assert.match(f.run(f.helper,args,1).stderr,/BOOT_UNSUPPORTED/);
});

test('progress waits for an explicit reboot and reports a fixed Linode preflight error', () => {
  const config = 'Restart crash   : Bawaan Windows\nPlease reboot your system to start installation';
  assert.equal(rebootStarted.test(config),false);
  assert.deepEqual(publicLogs(config),[]);
  for (const message of ['[RDP_REBOOTING]', 'Install selesai! VPS akan reboot...']) {
    assert.equal(rebootStarted.test(config + '\n' + message + '\n'),true);
    assert.equal(publicLogs(message)[0].type,'system');
  }
  const entries = publicLogs('[RDP_LINODE_DISK_UNSAFE] private.example');
  assert.equal(entries[0].type,'error');
  assert.doesNotMatch(entries[0].text,/private\.example/);
});
