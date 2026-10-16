const { readStartupAsset, buildStartupPatchSnippet } = require('./windows-startup');

function getGpuScript() {
  return readStartupAsset('enable_software_gpu.ps1');
}

function buildGpuPatchSnippet() {
  return buildStartupPatchSnippet('chrome-warp', getGpuScript());
}

module.exports = { buildGpuPatchSnippet, getGpuScript };
