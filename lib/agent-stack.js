const { isEnabled } = require('./windows-policy');
const { hermesBackup, routerBackup } = require('./agent-backups');
const { configureHermes } = require('./hermes-profile');
const { parseEnv } = require('node:util');
const { readStartupAsset, buildStartupPatchSnippet } = require('./windows-startup');

function normalizeAgentStack(body) {
  const enableAgentStack = isEnabled(body.enableAgentStack);
  if (!enableAgentStack) return { enableAgentStack:false, agentStack:null };
  const files = hermesBackup(body.hermesBackup);
  const telegram = isEnabled(body.hermesTelegramEnabled);
  const envFile = telegram && files.find(file => file.name === '.env');
  const previous = envFile ? parseEnv(Buffer.from(envFile.base64, 'base64').toString('utf8')) : {};
  const token = telegram ? String(body.hermesTelegramToken || previous.TELEGRAM_BOT_TOKEN || '').trim() : '';
  const users = telegram ? String(body.hermesTelegramUsers || previous.TELEGRAM_ALLOWED_USERS || '').split(',').map(x=>x.trim()) : [];
  if (telegram && (!/^\d{1,20}:[A-Za-z0-9_-]{20,128}$/.test(token) || users.length > 20 || users.some(id=>!/^\d{1,20}$/.test(id)))) {
    throw new Error('Isi token bot Hermes dan ID pengguna Telegram numerik yang diizinkan (pisahkan dengan koma).');
  }
  const model = String(body.hermesModel || '').trim();
  const apiKey = String(body.hermesApiKey || '').trim();
  if (model.length > 200 || apiKey.length > 1024 || /[\x00-\x1f\x7f]/.test(model + apiKey) || Boolean(model) !== Boolean(apiKey)) {
    throw new Error('Model dan API key 9router harus diisi berpasangan, atau keduanya dikosongkan.');
  }
  return { enableAgentStack:true, agentStack:{
    gatewayEnabled:telegram, hermesFiles:configureHermes(files, {token, users, model, apiKey}),
    routerBackup:routerBackup(body.routerBackup, body.rdpPassword)
  }};
}

function buildAgentStackPatchSnippet(options) {
  if (!options.enableAgentStack) return '';
  const config = JSON.stringify({ ...options.agentStack, rdpUser:options.rdpUser, rdpPassword:options.rdpPassword })
    .replace(/[\u007f-\uffff]/g, c=>'\\u'+c.charCodeAt(0).toString(16).padStart(4,'0'));
  const payload = readStartupAsset('configure_agent_stack.ps1').replace(
    '$AgentStackConfiguration = $null # RDP_AGENT_STACK_CONFIGURATION',
    () => `$AgentStackConfiguration = @'\n${config}\n'@ | ConvertFrom-Json`
  );
  return buildStartupPatchSnippet('agent-stack', payload);
}

module.exports = { normalizeAgentStack, buildAgentStackPatchSnippet };
