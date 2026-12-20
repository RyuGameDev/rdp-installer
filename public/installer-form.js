(() => {
  const savedSession = browserHistory.open(null);
  const explicitSetup = new URLSearchParams(window.location.search).get('setup') === '1';
  if (savedSession && !explicitSetup) {
    window.location.replace(browserHistory.consoleUrl(savedSession.job.id, true));
    return;
  }
  const form = document.getElementById('installForm');
  const field = id => document.getElementById(id);
  const toolBoxes = new Map();
  const groups = new Map([['Aplikasi', field('developerApps')]]);
  for (const tool of developerTools.catalog) {
    if (!groups.has(tool.group)) {
      const group = document.createElement('fieldset');
      group.className = 'tool-group';
      const legend = document.createElement('legend');
      legend.textContent = tool.group;
      const list = document.createElement('div');
      list.className = 'tool-list';
      group.append(legend, list);
      field('developerOptions').append(group);
      groups.set(tool.group, list);
    }
    const label = field('developerChoice').content.firstElementChild.cloneNode(true);
    const input = label.querySelector('input');
    input.value = tool.id;
    label.querySelector('.gpu-title').textContent = tool.label;
    if (tool.note) {
      const note = document.createElement('span');
      note.className = 'gpu-desc';
      note.textContent = tool.note;
      label.querySelector('.gpu-toggle-info').append(note);
    }
    groups.get(tool.group).append(label);
    toolBoxes.set(tool.id, input);
  }

  const saved = browserHistory.getPreferences();
  if (saved) {
    for (const name of preferenceFields.radios) {
      const radio = Array.from(form.querySelectorAll('input[name="' + name + '"]')).find(el => el.value === saved[name]);
      if (radio) {
        radio.checked = true;
        radio.dispatchEvent(new Event('change', {bubbles: true}));
        const card = radio.closest('.os-item,.provider-item');
        if (card) form.querySelectorAll('input[name="' + name + '"]').forEach(el => {
          el.closest('.os-item,.provider-item')?.classList.toggle('selected', el.checked);
        });
      }
    }
    for (const key of preferenceFields.text) if (field(key) && saved[key] !== undefined) field(key).value = saved[key];
    for (const key of preferenceFields.checks) {
      if (field(key) && saved[key] !== undefined) {
        field(key).checked = saved[key];
        field(key).dispatchEvent(new Event('change', {bubbles: true}));
      }
    }
    setAuthMethod(saved.authMethod);
    for (const [id, box] of toolBoxes) box.checked = saved.developerTools.includes(id);
  }

  // Never carry security exceptions over to another VPS or a restored form.
  function resetSecurityChoices() {
    field('disableAccountLockout').checked = false;
    field('autoApproveAdminPrompts').checked = false;
  }
  field('ip').addEventListener('input', resetSecurityChoices);
  field('sshPort').addEventListener('input', resetSecurityChoices);
  window.addEventListener('pageshow', resetSecurityChoices);

  window.windowsProductKeyForm = bindWindowsProductKeyForm();

  function savePreferences() {
    const values = {authMethod: currentAuthMethod, developerTools: Array.from(toolBoxes).filter(([, el]) => el.checked).map(([id]) => id)};
    for (const key of preferenceFields.text) if (field(key)) values[key] = field(key).value;
    for (const key of preferenceFields.checks) if (field(key)) values[key] = field(key).checked;
    for (const name of preferenceFields.radios) values[name] = form.querySelector('input[name="' + name + '"]:checked')?.value;
    browserHistory.setPreferences(values);
  }
  function showSelectedCount() {
    const total = form.querySelectorAll('#developerToolsPanel .gpu-toggle-card input:checked').length;
    field('selectedDeveloperCount').textContent = total ? total + ' dipilih' : '';
  }
  showSelectedCount();
  field('developerToolsPanel').addEventListener('change', showSelectedCount);
  form.addEventListener('input', savePreferences);
  form.addEventListener('change', savePreferences);
  for (const id of ['tabPass','tabKey']) field(id).addEventListener('click', savePreferences);
  form.querySelectorAll('.os-item,.provider-item').forEach(el => el.addEventListener('click', savePreferences));

  function renderHistory() {
    const jobs = browserHistory.list();
    const box = field('jobHistoryList');
    field('jobHistory').hidden = !jobs.length;
    box.replaceChildren();
    for (const job of jobs) {
      const row = document.createElement('div');
      row.className = 'saved-job';
      const link = document.createElement('a');
      link.href = browserHistory.consoleUrl(job.id, true);
      link.textContent = job.ip + ' · ' + job.osName;
      const detail = document.createElement('small');
      detail.textContent = installStates[job.status] + ' · ' + new Date(job.checkedAt || job.startTime).toLocaleString('id-ID');
      link.append(detail);
      const remove = document.createElement('button');
      remove.type = 'button';
      remove.textContent = 'Hapus riwayat';
      remove.setAttribute('aria-label', 'Hapus riwayat lokal ' + job.ip);
      remove.addEventListener('click', () => { browserHistory.forget(job.id); renderHistory(); });
      row.append(link, remove);
      box.append(row);
    }
  }
  renderHistory();
  window.addEventListener('pageshow', renderHistory);
  window.addEventListener('storage', renderHistory);
})();
