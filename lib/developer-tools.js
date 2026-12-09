const { normalize } = require('../public/developer-tools');
const { buildStartupPatchSnippet, readStartupAsset } = require('./windows-startup');

function buildDeveloperToolsPatchSnippet(options) {
  const tools = normalize(options.developerTools);
  if (!tools.length) return '';
  const selection = Buffer.from(JSON.stringify({user: options.rdpUser, tools}), 'utf8').toString('base64');
  const payload = readStartupAsset('configure_developer_tools.ps1').replace('@@DEVELOPER_SELECTION@@', selection);
  return buildStartupPatchSnippet('developer-tools', payload);
}

module.exports = { buildDeveloperToolsPatchSnippet };
