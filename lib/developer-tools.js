const { normalize } = require('../public/developer-tools');
const { buildStartupPatchSnippet, readStartupAsset } = require('./windows-startup');

function buildDeveloperToolsPatchSnippet(options) {
  const tools = normalize(options.developerTools);
  // Hermes has its own form and private configuration. Only its CLI belongs
  // to the machine installer, never the backup or the account credentials.
  if (options.enableAgentStack) tools.push('hermes');
  if (!tools.length) return '';
  const selection = Buffer.from(JSON.stringify({user: options.rdpUser, tools}), 'utf8').toString('base64');
  const payload = readStartupAsset('configure_developer_tools.ps1').replace('@@DEVELOPER_SELECTION@@', selection);
  return buildStartupPatchSnippet('developer-tools', payload);
}

module.exports = { buildDeveloperToolsPatchSnippet };
