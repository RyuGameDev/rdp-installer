/* Configuration for one installation. File contents and bot tokens stay out of session storage. */
const agentStackForm = (() => {
  const field = id => document.getElementById(id);
  const enabled = field('enableAgentStack');
  const telegram = field('hermesTelegramEnabled');
  const maxFileSize = 1024 * 1024;

  function toggle(id, active) {
    const group = field(id);
    group.hidden = !active;
    group.disabled = !active;
  }

  function update() {
    toggle('agentOptions', enabled.checked);
    toggle('hermesTelegramOptions', enabled.checked && telegram.checked);
  }
  enabled.addEventListener('change', update);
  telegram.addEventListener('change', update);
  window.addEventListener('pageshow', update);
  update();

  function backup(id, extension) {
    const file = field(id).files[0];
    if (file && (!file.name.toLowerCase().endsWith(extension) || file.size < 1 || file.size > maxFileSize)) {
      throw new Error('Pilih file ' + extension + ' dengan ukuran maksimal 1 MiB.');
    }
    return file;
  }

  function options() {
    const model = field('hermesModel').value.trim();
    const apiKey = field('hermesApiKey').value.trim();
    if (Boolean(model) !== Boolean(apiKey)) throw new Error('Isi model dan API key 9router berpasangan.');
    const token = telegram.checked ? field('hermesTelegramToken').value.trim() : '';
    const users = telegram.checked ? field('hermesTelegramUsers').value.trim() : '';
    const hermes = backup('hermesBackup', '.zip');
    if (telegram.checked && ((!token && !hermes) || (!users && !hermes) ||
        (token && !/^\d{1,20}:[A-Za-z0-9_-]{20,128}$/.test(token)) ||
        (users && !/^\d{1,20}(?:\s*,\s*\d{1,20}){0,19}$/.test(users)))) {
      throw new Error('Periksa token bot dan ID pengguna Telegram yang diizinkan.');
    }
    return {hermes, router: backup('routerBackup', '.json'), model, apiKey, token, users};
  }

  function fileData(file) {
    if (!file) return null;
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => resolve({name: file.name, base64: reader.result.split(',')[1]});
      reader.onerror = () => reject(new Error('Backup tidak dapat dibaca. Pilih ulang file.'));
      reader.onabort = reader.onerror;
      reader.readAsDataURL(file);
    });
  }

  return {
    summary() {
      if (!enabled.checked) return 'Nonaktif';
      const {hermes, router} = options();
      const selected = ['Pasang keduanya'];
      if (hermes) selected.push('restore Hermes');
      if (router) selected.push('restore 9router');
      if (telegram.checked) selected.push('bot Telegram');
      return selected.join(' · ');
    },
    async read() {
      if (!enabled.checked) return {enableAgentStack: false};
      const {hermes, router, model, apiKey, token, users} = options();
      const [hermesBackup, routerBackup] = await Promise.all([fileData(hermes), fileData(router)]);
      return {
        enableAgentStack: true, hermesBackup, routerBackup,
        hermesModel: model, hermesApiKey: apiKey, hermesTelegramEnabled: telegram.checked,
        hermesTelegramToken: token, hermesTelegramUsers: users
      };
    }
  };
})();
