const net = require('node:net');
const tls = require('node:tls');

function isPublicIpv4(ip) {
  if (net.isIP(ip) !== 4) return false;
  const [a, b] = ip.split('.').map(Number);
  return !(a === 0 || a === 10 || a === 127 || a >= 224 ||
    (a === 169 && b === 254) || (a === 172 && b >= 16 && b <= 31) ||
    (a === 192 && b === 168) || (a === 100 && b >= 64 && b <= 127) ||
    (a === 198 && (b === 18 || b === 19)));
}

function validPort(port) {
  return Number.isInteger(Number(port)) && Number(port) >= 1 && Number(port) <= 65535;
}

// A listening TCP port is insufficient: require an X.224 RDP negotiation
// response followed by a TLS handshake. Self-signed RDP certificates are normal.
// This verifies the service, not a complete interactive Windows login.
function checkRdpReady(ip, port, timeoutMs = 2500) {
  return new Promise(resolve => {
    const socket = new net.Socket();
    let secureSocket;
    let finished = false;
    let data = Buffer.alloc(0);
    const finish = ready => {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      secureSocket?.destroy();
      socket.destroy();
      resolve(ready);
    };
    const timer = setTimeout(() => finish(false), timeoutMs);
    socket.on('error', () => finish(false));
    socket.on('end', () => finish(false));
    socket.on('close', () => { if (!secureSocket) finish(false); });
    socket.on('connect', () => {
      socket.write(Buffer.from('030000130ee000000000000100080003000000', 'hex'));
    });
    const onData = chunk => {
      data = Buffer.concat([data, chunk]);
      if (data.length < 4) return;
      const length = data.readUInt16BE(2);
      if (data[0] !== 3 || data[1] !== 0 || length < 19 || length > 256) return finish(false);
      if (data.length < length) return;
      if (data[5] !== 0xd0 || data[11] !== 2 || data.readUInt16LE(13) !== 8 ||
          ![1, 2, 8].includes(data.readUInt32LE(15))) return finish(false);
      socket.removeListener('data', onData);
      try {
        secureSocket = tls.connect({ socket, rejectUnauthorized: false, minVersion: 'TLSv1.2' });
        secureSocket.once('secureConnect', () => finish(true));
        secureSocket.once('error', () => finish(false));
        secureSocket.once('close', () => finish(false));
      } catch { finish(false); }
    };
    socket.on('data', onData);
    try { socket.connect(Number(port), ip); } catch { finish(false); }
  });
}

module.exports = { checkRdpReady, isPublicIpv4, validPort };
