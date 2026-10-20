const { Client } = require('ssh2');

function checkWindowsSsh(options, timeoutMs = 2500) {
  return new Promise(resolve => {
    const client = new Client();
    let done = false;
    const finish = success => {
      if (done) return;
      done = true;
      clearTimeout(timer);
      client.end();
      resolve(success);
    };
    const timer = setTimeout(() => finish(false), timeoutMs);
    client.on('error', () => finish(false));
    client.on('close', () => finish(false));
    client.on('ready', () => {
      // A fresh Windows account must accept the same credentials and command.
      client.exec('powershell.exe -NoLogo -NoProfile -NonInteractive -Command "if ([Environment]::OSVersion.Platform -eq \'Win32NT\') { Write-Output \'RDP_WINDOWS_SSH_READY\' }"', (err, stream) => {
        if (err) return finish(false);
        let output = '';
        stream.on('data', chunk => { output += chunk.toString(); });
        stream.on('close', () => finish(output.trim() === 'RDP_WINDOWS_SSH_READY'));
        stream.on('error', () => finish(false));
      });
    });
    try {
      client.connect({ host: options.ip, port: Number(options.windowsSshPort) || 22,
        username: options.rdpUser, password: options.rdpPassword, readyTimeout: timeoutMs - 100 });
    } catch { finish(false); }
  });
}

module.exports = { checkWindowsSsh };
