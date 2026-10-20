const { readStartupAsset, buildStartupPatchSnippet } = require('./windows-startup');

function buildWindowsAccessPatchSnippet(options = {}) {
  if (!options.enableSsh && !options.notifyTicket) return '';
  const config = JSON.stringify({
    enableSsh: Boolean(options.enableSsh), windowsSshPort: options.windowsSshPort || 22,
    rdpUser: options.rdpUser, rdpPort: options.rdpPort || 3389,
    notifyUrl: options.notifyUrl || '', notifyTicket: options.notifyTicket || ''
  }).replace(/[\u007f-\uffff]/g, c => '\\u' + c.charCodeAt(0).toString(16).padStart(4, '0'));
  const payload = readStartupAsset('configure_windows_access.ps1').replace(
    '$RdpAccessConfiguration = $null # RDP_ACCESS_CONFIGURATION',
    `$RdpAccessConfiguration = @'\n${config}\n'@ | ConvertFrom-Json`
  );
  return buildStartupPatchSnippet('windows-access', payload);
}

module.exports = { buildWindowsAccessPatchSnippet };
