const fs = require('fs');
const path = require('path');

function readStartupAsset(name) {
  return fs.readFileSync(path.join(__dirname, '..', 'scripts', name), 'utf8').replace(/\r\n/g, '\n');
}

function buildStartupPatchSnippet(component, payload, args = '') {
  // component/args are fixed values supplied by our builders, never request text.
  return `
echo "[*] Menyiapkan ${component}..."
STARTUP_DIR=$(mktemp -d) || exit 1
cat <<'EOF_RDP_PREPARE' > "$STARTUP_DIR/prepare_startup.sh"
${readStartupAsset('prepare_startup.sh')}
EOF_RDP_PREPARE
cat <<'EOF_RDP_POWERSHELL' > "$STARTUP_DIR/payload.ps1"
${payload}
EOF_RDP_POWERSHELL
sh "$STARTUP_DIR/prepare_startup.sh" reinstall.sh "$STARTUP_DIR/payload.ps1" ${component} ${args} || exit 1
`;
}

module.exports = { readStartupAsset, buildStartupPatchSnippet };
