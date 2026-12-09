(() => {
  const panel = document.getElementById('privateDeliveryPanel');
  const description = document.getElementById('privateDeliveryText');
  const activate = document.getElementById('activatePrivateDelivery');
  const choice = document.getElementById('privateDeliveryChoice');
  const checkbox = document.getElementById('sendPrivateRdp');
  const forget = document.getElementById('forgetPrivateDelivery');
  let invite = new URLSearchParams(location.hash.slice(1)).get('telegram-pribadi');
  if (invite) history.replaceState(null, '', location.pathname + location.search);

  async function request(body) {
    const options = body ? {method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify(body)} : {};
    const res = await fetch('/api/telegram-private', {...options, cache:'no-store', credentials:'same-origin'});
    if (!res.ok) throw Error('Tautan belum bisa digunakan. Buka tautan terbaru dari chat pribadimu.');
    return res.json();
  }
  function display(paired) {
    panel.hidden = !paired;
    activate.hidden = true;
    choice.hidden = forget.hidden = !paired;
    checkbox.checked = paired;
    if (paired) description.textContent = 'Browser ini terhubung ke chat Telegram pribadimu untuk pengiriman detail login.';
  }
  async function init() {
    if (!invite) { display((await request()).paired === true); return; }
    panel.hidden = false;
    const preview = await request({action:'preview',invite});
    description.textContent = 'Aktifkan pengiriman detail login ke chat pribadi Telegram berakhiran ' + preview.destination +
      ' untuk instalasi dari browser ini selama 30 hari. Pilihannya bisa dimatikan setiap kali memasang Windows.';
    activate.hidden = false;
  }
  activate.addEventListener('click', async () => {
    activate.disabled = true;
    try {
      await request({action:'pair',invite});
      const state = await request();
      if (!state.paired) throw Error('Browser perlu mengizinkan cookie untuk menyimpan pilihan ini.');
      invite = null;
      display(true);
    } catch (err) { description.textContent = err.message; }
    finally { activate.disabled = false; }
  });
  forget.addEventListener('click', async () => {
    try { await request({action:'unpair'}); display(false); } catch (err) { description.textContent = err.message; }
  });
  init().catch(err => { if (invite) description.textContent = err.message; });
})();
