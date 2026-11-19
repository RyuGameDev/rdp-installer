const YAML = require('yaml');

function mapping(object, key) {
  if (object[key] === undefined || object[key] === null) object[key] = {};
  if (typeof object[key] !== 'object' || Array.isArray(object[key])) throw Error();
  return object[key];
}

// Read uploaded YAML as data. No hooks, shell commands or environment imports run here.
function configureHermes(files, {token, users, model, apiKey}) {
  const contents = new Map(files.map(file => [file.name, Buffer.from(file.base64, 'base64')]));
  if (!contents.has('config.yaml') && !token && !model) return files;
  let config;
  try {
    const document = YAML.parseDocument(contents.get('config.yaml')?.toString('utf8') || '', {logLevel:'silent', merge:true});
    if (document.errors.length || document.warnings.length) throw Error();
    config = document.toJS({maxAliasCount:64}) ?? {};
    if (typeof config !== 'object' || Array.isArray(config)) throw Error();
    if (model) {
      if (typeof config.model === 'string') config.model = {default:config.model};
      Object.assign(mapping(config, 'model'), {provider:'custom', default:model, base_url:'http://127.0.0.1:20128/v1', api_key:apiKey});
    }
    if (token) {
      // Replace the old bot's token and access grants in all supported YAML locations.
      const gateway = mapping(config, 'gateway');
      config.allow_all_users = gateway.allow_all_users = false;
      delete config.telegram;
      delete gateway.telegram;
      if (config.platforms) delete mapping(config, 'platforms').telegram;
      mapping(gateway, 'platforms').telegram = {enabled:true, extra:{
        allow_from:users, group_allow_from:[], group_allowed_chats:[], guest_mode:false
      }};
      // Hermes reads the last assignment. Replace old access settings without rewriting unrelated secrets.
      const overrides = {
        TELEGRAM_BOT_TOKEN:token, TELEGRAM_ALLOWED_USERS:users.join(','), TELEGRAM_ALLOW_ALL_USERS:'false',
        TELEGRAM_GROUP_ALLOWED_USERS:'', TELEGRAM_GROUP_ALLOWED_CHATS:'', TELEGRAM_GUEST_MODE:'false',
        TELEGRAM_WEBHOOK_URL:'', TELEGRAM_HOME_CHANNEL:users[0],
        GATEWAY_ALLOWED_USERS:'', GATEWAY_ALLOW_ALL_USERS:'false', TELEGRAM_ALLOW_BOTS:'none'
      };
      const lines = Object.entries(overrides).map(([key,value]) => key + '=' + value);
      const previous = (contents.get('.env')?.toString('utf8') || '').split(/\r?\n/).filter(line => {
        const name = line.match(/^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=/)?.[1];
        return !Object.hasOwn(overrides, name);
      });
      contents.set('.env', Buffer.from([...previous,...lines,''].join('\n')));
    }
    if (model || token) contents.set('config.yaml', Buffer.from(YAML.stringify(config, {lineWidth:0})));
  } catch {
    throw new Error('config.yaml Hermes tidak valid atau strukturnya tidak mendukung pengaturan pilihan.');
  }
  return Array.from(contents, ([name, bytes]) => ({name, base64:bytes.toString('base64')}));
}

module.exports = { configureHermes };
