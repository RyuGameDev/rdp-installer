// Shared by the form and the installer. Only these identifiers may reach the target.
const developerTools = (() => {
  const catalog = [
    {id: 'vscode', label: 'Visual Studio Code', group: 'Aplikasi'},
    {id: 'antigravity', label: 'Google Antigravity IDE', group: 'Aplikasi'},
    {id: 'chatgpt', label: 'ChatGPT Desktop', group: 'Aplikasi', note: 'ChatGPT baru dengan Codex untuk semua akun. Memerlukan Windows 10 build 19041 atau lebih baru dengan dukungan MSIX.'},
    {id: 'node', label: 'Node.js LTS + npm', group: 'Bahasa dan CLI', note: 'Versi Node dikelola dengan nvm-windows.'},
    {id: 'python', label: 'Python + uv', group: 'Bahasa dan CLI', note: 'CPython 3.13. Versi lain bisa dipasang lewat uv.'},
    {id: 'rust', label: 'Rust + Cargo', group: 'Bahasa dan CLI', note: 'Termasuk MSVC Build Tools dan Windows SDK. Unduhan beberapa GB.'},
    {id: 'go', label: 'Go', group: 'Bahasa dan CLI'},
    {id: 'php', label: 'PHP CLI', group: 'Bahasa dan CLI'},
    {id: 'git', label: 'Git untuk Windows', group: 'Bahasa dan CLI'}
  ];
  function normalize(value = []) {
    if (!Array.isArray(value) || value.length > catalog.length || value.some(id => !catalog.some(tool => tool.id === id))) {
      throw new Error('Pilihan developer tools tidak valid.');
    }
    return catalog.filter(tool => value.includes(tool.id)).map(tool => tool.id);
  }
  function labels(ids) { return catalog.filter(tool => ids.includes(tool.id)).map(tool => tool.label); }
  return {catalog, normalize, labels};
})();
if (typeof module !== 'undefined') module.exports = developerTools;
