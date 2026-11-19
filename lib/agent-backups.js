const { inflateRawSync } = require('node:zlib');
const { TextDecoder } = require('node:util');
const MAX_BACKUP_BYTES = 1024 * 1024;
const HERMES_FILES = new Set(['config.yaml', '.env', 'auth.json']);

function uploadBytes(upload, extension, label) {
  if (!upload) return null;
  if (typeof upload !== 'object' || typeof upload.name !== 'string' || upload.name.length > 255 ||
      !upload.name.toLowerCase().endsWith(extension) || typeof upload.base64 !== 'string' ||
      upload.base64.length > Math.ceil(MAX_BACKUP_BYTES / 3) * 4 ||
      !/^[A-Za-z0-9+/]*={0,2}$/.test(upload.base64)) {
    throw new Error(`Backup ${label} harus ${extension}, maksimal 1 MiB.`);
  }
  const bytes = Buffer.from(upload.base64, 'base64');
  if (!bytes.length || bytes.length > MAX_BACKUP_BYTES || bytes.toString('base64') !== upload.base64) {
    throw new Error(`Ukuran atau isi backup ${label} tidak valid.`);
  }
  return bytes;
}

function crc32(bytes) {
  let crc = 0xffffffff;
  for (const byte of bytes) {
    crc ^= byte;
    for (let bit = 0; bit < 8; bit++) crc = (crc >>> 1) ^ (0xedb88320 & -(crc & 1));
  }
  return (crc ^ 0xffffffff) >>> 0;
}

// Read only three configuration files; never extract an uploaded tree to disk.
// Bound expansion, reject symlinks/traversal/ambiguous roots, and verify CRC.
function hermesBackup(upload) {
  const bytes = uploadBytes(upload, '.zip', 'Hermes');
  if (!bytes) return [];
  try {
    let end = -1;
    for (let at = bytes.length - 22; at >= Math.max(0, bytes.length - 65557); at--) {
      if (bytes.readUInt32LE(at) === 0x06054b50 && at + 22 + bytes.readUInt16LE(at + 20) === bytes.length) { end = at; break; }
    }
    if (end < 0 || bytes.readUInt32LE(end + 4) !== 0) throw Error();
    const count = bytes.readUInt16LE(end + 10);
    const size = bytes.readUInt32LE(end + 12);
    let at = bytes.readUInt32LE(end + 16);
    if (count < 1 || count > 4096 || count !== bytes.readUInt16LE(end + 8) || at + size !== end) throw Error();
    const candidates = [], paths = new Set();
    for (let n = 0; n < count; n++) {
      if (at + 46 > end || bytes.readUInt32LE(at) !== 0x02014b50) throw Error();
      const flags = bytes.readUInt16LE(at + 8), method = bytes.readUInt16LE(at + 10);
      const crc = bytes.readUInt32LE(at + 16), packed = bytes.readUInt32LE(at + 20), unpacked = bytes.readUInt32LE(at + 24);
      const nameLength = bytes.readUInt16LE(at + 28), extra = bytes.readUInt16LE(at + 30), comment = bytes.readUInt16LE(at + 32);
      const mode = bytes.readUInt32LE(at + 38) >>> 16, local = bytes.readUInt32LE(at + 42);
      const nameBytes = bytes.subarray(at + 46, at + 46 + nameLength);
      const name = new TextDecoder('utf-8', { fatal:true }).decode(nameBytes);
      at += 46 + nameLength + extra + comment;
      if (at > end || flags & 1 || ![0,8].includes(method) || (mode & 0xf000) === 0xa000 ||
          /[\\:\x00-\x1f]/.test(name) || name.startsWith('/') || name.split('/').some(p => p === '..' || p === '.')) throw Error();
      const normalized = name.toLowerCase();
      if (paths.has(normalized)) throw Error();
      paths.add(normalized);
      // Official full backups may contain history/skills; configuration-only restore
      // deliberately leaves those inert. Also accept a single top-level folder.
      const parts = name.split('/');
      if (parts.length > 2 || !HERMES_FILES.has(parts.at(-1))) continue;
      candidates.push({root:parts.length === 2 ? parts[0] : '', name:parts.at(-1), nameBytes, flags, method, crc, packed, unpacked, local});
    }
    if (at !== end || !candidates.length) throw Error();
    // Root config wins in an official full backup, even if an unrelated subfolder has its own .env.
    const rootFiles = candidates.filter(file => !file.root);
    const selected = rootFiles.length ? rootFiles : candidates;
    if (new Set(selected.map(file => file.root)).size !== 1) throw Error();
    let total = 0;
    return selected.map(({name,nameBytes,flags,method,crc,packed,unpacked,local}) => {
      total += unpacked;
      if (total > MAX_BACKUP_BYTES) throw Error();
      if (local + 30 > bytes.length || bytes.readUInt32LE(local) !== 0x04034b50 ||
          bytes.readUInt16LE(local + 6) !== flags || bytes.readUInt16LE(local + 8) !== method) throw Error();
      const localNameLength = bytes.readUInt16LE(local + 26);
      if (!bytes.subarray(local + 30, local + 30 + localNameLength).equals(nameBytes)) throw Error();
      const start = local + 30 + localNameLength + bytes.readUInt16LE(local + 28);
      if (start + packed > bytes.readUInt32LE(end + 16)) throw Error();
      const data = method === 0 ? bytes.subarray(start, start + packed) : inflateRawSync(bytes.subarray(start, start + packed), {maxOutputLength:MAX_BACKUP_BYTES});
      if (data.length !== unpacked || crc32(data) !== crc) throw Error();
      const text = new TextDecoder('utf-8', {fatal:true}).decode(data);
      if (text.includes('\0')) throw Error();
      if (name === 'auth.json') {
        const auth = JSON.parse(text);
        if (!auth || typeof auth !== 'object' || Array.isArray(auth)) throw Error();
      }
      return {name, base64:data.toString('base64')};
    });
  } catch { throw new Error('ZIP Hermes tidak valid. Sertakan config.yaml, .env, atau auth.json di root atau satu folder; hasil ekstraksi maksimal 1 MiB.'); }
}

function routerBackup(upload, dashboardPassword) {
  const bytes = uploadBytes(upload, '.json', '9router');
  if (!bytes) return null;
  let data;
  try { data = JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes).replace(/^\uFEFF/, '')); }
  catch { throw new Error('Backup 9router bukan JSON UTF-8 yang valid.'); }
  const arrays = ['providerConnections','providerNodes','proxyPools','apiKeys','combos','customModels'];
  const objects = ['settings','modelAliases','mitmAlias','pricing'];
  if (!data || typeof data !== 'object' || Array.isArray(data) || !('settings' in data) ||
      !arrays.some(key => key in data) || Object.keys(data).some(key => !arrays.includes(key) && !objects.includes(key))) {
    throw new Error('Gunakan file JSON dari Export Database 9router.');
  }
  for (const key of arrays) if (key in data && (!Array.isArray(data[key]) || data[key].some(row => !row || typeof row !== 'object' || Array.isArray(row)))) throw new Error('Struktur backup 9router tidak valid.');
  for (const key of objects) if (key in data && (!data[key] || typeof data[key] !== 'object' || Array.isArray(data[key]))) throw new Error('Struktur pengaturan 9router tidak valid.');
  const required = {providerConnections:['id','provider'], providerNodes:['id'], proxyPools:['id'],
    apiKeys:['id','key'], combos:['id','name'], customModels:['id','providerAlias']};
  for (const [table, keys] of Object.entries(required)) {
    if (data[table]?.some(row => keys.some(key => typeof row[key] !== 'string' || !row[key]))) {
      throw new Error('Ada entri backup 9router yang kehilangan ID atau nilai wajib.');
    }
  }
  for (const {access} of data.apiKeys || []) {
    if (access !== undefined && (!access || typeof access.restricted !== 'boolean' ||
        !Array.isArray(access.allow) || access.allow.length > 200 ||
        access.allow.some(entry => typeof entry !== 'string' || !entry.trim() || entry.length > 256))) {
      throw new Error('Aturan akses API key di backup 9router tidak valid.');
    }
  }
  delete data.settings.password;
  data.settings.requireLogin = true;
  data.settings.authMode = 'password';
  data.settings.cloudEnabled = data.settings.tunnelEnabled = data.settings.tailscaleEnabled = false;
  data.password = dashboardPassword;
  return Buffer.from(JSON.stringify(data)).toString('base64');
}

module.exports = { MAX_BACKUP_BYTES, hermesBackup, routerBackup, crc32 };
