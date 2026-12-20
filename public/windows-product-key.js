// Shared by the browser and the start endpoint. Format alone cannot verify a license.
function normalizeWindowsProductKey(value, os = '1', customIso = '') {
  if (value == null || (typeof value === 'string' && !value.trim())) return '';
  if (!['1', '2', 1, 2].includes(os) || customIso) {
    throw new Error('Product key hanya tersedia untuk Windows 10 Pro dan Windows 11 Pro.');
  }
  if (typeof value !== 'string' || !/^(?:[a-zA-Z0-9]{25}|(?:[a-zA-Z0-9]{5}-){4}[a-zA-Z0-9]{5})$/.test(value.trim())) {
    throw new Error('Isi 25 huruf atau angka untuk product key, dengan atau tanpa tanda hubung.');
  }
  return value.trim().toUpperCase().replaceAll('-', '').match(/.{5}/g).join('-');
}

// IndexedDB can persist a non-exportable CryptoKey. The same browser profile
// and scripts on this origin can still use it, so persistence is opt-in.
function createWindowsKeyStore(dbFactory, webCrypto) {
  function transaction(mode, action) {
    return new Promise((resolve, reject) => {
      const open = dbFactory.open('rdp-installer.windows-license', 1);
      open.onupgradeneeded = () => open.result.createObjectStore('keys');
      open.onerror = open.onblocked = () => reject(new Error('Storage unavailable'));
      open.onsuccess = () => {
        const db = open.result;
        try {
          const tx = db.transaction('keys', mode);
          const request = action(tx.objectStore('keys'));
          tx.oncomplete = () => resolve(request.result);
          tx.onabort = () => reject(tx.error);
        } catch (error) { reject(error); }
        finally { db.close(); }
      };
    });
  }
  return {
    async save(value) {
      const normalized = normalizeWindowsProductKey(value);
      if (!normalized) throw new Error('Missing key');
      const key = await webCrypto.subtle.generateKey({name: 'AES-GCM', length: 256}, false, ['encrypt','decrypt']);
      const iv = webCrypto.getRandomValues(new Uint8Array(12));
      const data = await webCrypto.subtle.encrypt({name: 'AES-GCM', iv}, key, new TextEncoder().encode(normalized));
      await transaction('readwrite', store => store.put({key, iv, data}, 'pro'));
    },
    async load() {
      const record = await transaction('readonly', store => store.get('pro'));
      if (!record) return '';
      const bytes = await webCrypto.subtle.decrypt({name: 'AES-GCM', iv: record.iv}, record.key, record.data);
      return normalizeWindowsProductKey(new TextDecoder().decode(bytes));
    },
    remove() { return transaction('readwrite', store => store.delete('pro')); }
  };
}

function bindWindowsProductKeyForm() {
  const input = document.getElementById('windowsProductKey');
  const remember = document.getElementById('rememberWindowsProductKey');
  const forget = document.getElementById('forgetWindowsProductKey');
  const help = document.getElementById('windowsProductKeyHelp');
  const hint = help.textContent;
  const savedHint = 'Key tersimpan untuk Windows 10/11 Pro di profil browser ini. Pastikan lisensi berlaku untuk VPS tujuan.';
  let store;
  try {
    if (window.crypto?.subtle && window.indexedDB) store = createWindowsKeyStore(window.indexedDB, window.crypto);
  } catch { /* Private browsing or security settings may block storage. */ }
  let pending = Promise.resolve();
  let revision = 0;
  let visible;
  function queue(action) {
    // Serialize writes so a late save can never undo a subsequent deletion.
    const current = ++revision;
    pending = pending.then(async () => {
      const saved = await action();
      if (current !== revision) return;
      if (typeof saved === 'string') input.value = saved;
      remember.checked = Boolean(saved);
      forget.hidden = !saved;
      help.textContent = saved ? savedHint : hint;
    }).catch(() => {
      if (current !== revision) return;
      remember.checked = false;
      forget.hidden = false;
      help.textContent = 'Penyimpanan key tidak bisa diakses. Kamu tetap bisa mengisi key untuk sekali instalasi.';
    });
  }
  function syncEdition() {
    const os = document.querySelector('input[name="os"]:checked')?.value;
    const supported = ['1','2'].includes(os) && !document.getElementById('customIso').value.trim();
    if (supported === visible) return;
    visible = supported;
    ++revision;
    input.disabled = document.getElementById('windowsProductKeyWrap').hidden = !supported;
    remember.disabled = !supported || !store;
    remember.checked = false;
    forget.hidden = true;
    input.value = '';
    help.textContent = store ? hint : 'Penyimpanan lokal tidak tersedia. Isi key untuk sekali instalasi.';
    if (supported && store) queue(() => store.load());
  }
  function save() {
    ++revision; // Never overwrite new input with a pending read.
    if (!remember.checked || !visible) return;
    let value;
    try { value = normalizeWindowsProductKey(input.value); } catch { return; }
    if (!value) return;
    queue(async () => { await store.save(value); return true; });
  }
  input.addEventListener('input', save);
  remember.addEventListener('change', () => {
    if (remember.checked) save();
    else queue(() => store.remove());
  });
  forget.addEventListener('click', () => {
    input.value = '';
    remember.checked = false;
    queue(() => store.remove());
  });
  document.getElementById('osList').addEventListener('click', syncEdition);
  document.getElementById('osList').addEventListener('change', syncEdition);
  document.getElementById('customIso').addEventListener('input', syncEdition);
  window.addEventListener('pageshow', event => {
    if (event.persisted) { visible = undefined; syncEdition(); }
  });
  syncEdition();
  return { settled: () => pending };
}

if (typeof module !== 'undefined') module.exports = { normalizeWindowsProductKey, createWindowsKeyStore, bindWindowsProductKeyForm };
