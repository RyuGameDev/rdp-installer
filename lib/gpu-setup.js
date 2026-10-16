const fs = require('fs');
const path = require('path');

function getGpuScript() {
  return fs.readFileSync(path.join(__dirname, '..', 'scripts', 'enable_software_gpu.ps1'), 'utf8').replace(/\r\n/g, '\n');
}

function buildGpuPatchSnippet() {
  const prepare = fs.readFileSync(path.join(__dirname, '..', 'scripts', 'prepare_gpu.sh'), 'utf8').replace(/\r\n/g, '\n');
  return `
echo "[*] Menyiapkan Chrome ANGLE / D3D11 WARP..."
GPU_SETUP_DIR=$(mktemp -d) || exit 1
cat <<'EOF_RDP_GPU_PREPARE' > "$GPU_SETUP_DIR/prepare_gpu.sh"
${prepare}
EOF_RDP_GPU_PREPARE
cat <<'EOF_RDP_GPU_POWERSHELL' > "$GPU_SETUP_DIR/enable_software_gpu.ps1"
${getGpuScript()}
EOF_RDP_GPU_POWERSHELL
sh "$GPU_SETUP_DIR/prepare_gpu.sh" reinstall.sh "$GPU_SETUP_DIR/enable_software_gpu.ps1" || exit 1
`;
}

module.exports = { buildGpuPatchSnippet, getGpuScript };
