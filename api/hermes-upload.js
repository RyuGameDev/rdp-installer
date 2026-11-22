const { Client } = require('ssh2');
const { normalizeInstall } = require('../lib/install-options');
const { CHUNK_BYTES, uploadRef } = require('../lib/agent-stack');

async function putChunk(connection, ref, index, bytes) {
  const directory = '/root/.rdp-hermes-' + ref.id;
  // The only variable path segments are a validated hex ID and a bounded integer.
  const command = 'set -eu; umask 077; dir=' + directory +
    '; if mkdir "$dir" 2>/dev/null; then ' +
    '(nohup sh -c \'sleep 86400; rm -f "$1"/chunk-* "$1"/.part.* "$1"/profile.zip; rmdir "$1" 2>/dev/null || :\' sh "$dir" </dev/null >/dev/null 2>&1 &); fi; ' +
    'test -d "$dir" && test ! -L "$dir"; tmp=$(mktemp "$dir/.part.XXXXXX"); trap \'rm -f "$tmp"\' EXIT; ' +
    'cat > "$tmp"; test "$(wc -c < "$tmp")" -eq ' + bytes.length + '; mv -f "$tmp" "$dir/chunk-' + index + '"';
  return new Promise((resolve, reject) => {
    const client = new Client();
    const finish = error => { clearTimeout(timer); client.end(); if (error) reject(error); else resolve(); };
    const timer = setTimeout(() => finish(new Error('timeout')), 24000);
    client.on('error', finish).on('ready', () => {
      client.exec(command, (error, stream) => {
        if (error) return finish(error);
        stream.on('error', finish).on('close', code => finish(code === 0 ? null : new Error('upload')));
        stream.end(bytes);
      });
    });
    client.connect({host:connection.ip,port:connection.sshPort,username:connection.sshUser,readyTimeout:6500,
      ...(connection.sshKey ? {privateKey:connection.sshKey.trim()} : {password:connection.sshPassword})});
  });
}

module.exports = async (req,res) => {
  res.setHeader('Cache-Control','no-store');
  if (req.method !== 'POST') return res.status(405).json({success:false});
  let ref, index, bytes, connection;
  try {
    const body = req.body;
    connection = normalizeInstall({ip:body.ip,sshPort:body.sshPort,sshUser:body.sshUser,sshPassword:body.sshPassword,sshKey:body.sshKey});
    ref = uploadRef(body.upload);
    index = body.index;
    if (!Number.isInteger(index) || index < 0 || index >= Math.ceil(ref.size/CHUNK_BYTES)) throw Error();
    const size = Math.min(CHUNK_BYTES, ref.size - index*CHUNK_BYTES);
    if (typeof body.chunk !== 'string' || body.chunk.length !== Math.ceil(size/3)*4) throw Error();
    bytes = Buffer.from(body.chunk,'base64');
    if (bytes.length !== size || bytes.toString('base64') !== body.chunk) throw Error();
  } catch { return res.status(400).json({success:false,message:'Bagian backup atau tujuan SSH tidak valid.'}); }
  try {
    await putChunk(connection,ref,index,bytes);
    return res.status(200).json({success:true});
  } catch { return res.status(502).json({success:false,message:'Upload ke VPS gagal. Periksa koneksi dan akses SSH.'}); }
};
