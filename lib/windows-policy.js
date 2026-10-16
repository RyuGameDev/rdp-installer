const { readStartupAsset, buildStartupPatchSnippet } = require('./windows-startup');

function isEnabled(value) {
  return value === true || value === 'true' || value === 1 || value === '1';
}

function getWindowsPolicyScript() {
  return readStartupAsset('configure_windows_policy.ps1');
}

function buildWindowsPolicyPatchSnippet(options = {}) {
  const updates = isEnabled(options.disableWindowsUpdate);
  const crash = isEnabled(options.disableCrashReboot);
  if (!updates && !crash) return '';
  return buildStartupPatchSnippet('windows-policy', getWindowsPolicyScript(), `${updates} ${crash}`);
}

module.exports = { isEnabled, getWindowsPolicyScript, buildWindowsPolicyPatchSnippet };
