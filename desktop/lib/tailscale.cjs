const { spawn: defaultSpawn } = require('node:child_process');
const { once } = require('node:events');
const fs = require('node:fs/promises');
const path = require('node:path');

const AUTH_TIMEOUT_MS = 10000;
const STOP_GRACE_MS = 3000;
const KILL_GRACE_MS = 2000;

const TAILSCALE_HOSTNAME_SUFFIX = '-sl-server';
const MAX_DNS_LABEL_LENGTH = 63;

function formatTailscaleHostname(rawHostname) {
  const trimmed = typeof rawHostname === 'string'
    ? rawHostname.trim().replace(/\.local\.?$/i, '').replace(/\.+$/, '')
    : '';
  const base = trimmed || 'SideLantern';
  if (base.toLowerCase().endsWith(TAILSCALE_HOSTNAME_SUFFIX)) {
    return base.slice(0, MAX_DNS_LABEL_LENGTH);
  }
  const maxPrefixLength = MAX_DNS_LABEL_LENGTH - TAILSCALE_HOSTNAME_SUFFIX.length;
  const prefix = base.slice(0, maxPrefixLength).replace(/-+$/, '') || 'SideLantern';
  return `${prefix}${TAILSCALE_HOSTNAME_SUFFIX}`;
}

function isAllowedAuthUrl(rawUrl) {
  if (typeof rawUrl !== 'string' || !rawUrl) return false;
  try {
    const parsed = new URL(rawUrl);
    if (parsed.protocol !== 'https:') return false;
    const host = parsed.hostname.toLowerCase();
    return host === 'tailscale.com' || host.endsWith('.tailscale.com');
  } catch {
    return false;
  }
}

function createTailscaleController({
  binaryPath,
  stateDirectory,
  port,
  hostname = 'SideLantern',
  spawn = defaultSpawn,
  openExternal = () => {},
  onChange = () => {}
}) {
  const configFile = path.join(stateDirectory, 'config.json');
  const available = typeof binaryPath === 'string' && binaryPath.length > 0;

  let state = {
    available,
    enabled: false,
    phase: 'stopped',
    ip: '',
    dnsName: '',
    hostname,
    connectionMode: '',
    authUrl: '',
    error: null
  };

  let child = null;
  let stoppingChild = false;
  let stdoutBuffer = '';
  let lastOpenedAuthUrl = '';
  let authWaiters = [];
  let queue = Promise.resolve();

  function update(changes) {
    const next = { ...state, ...changes };
    if (JSON.stringify(next) === JSON.stringify(state)) return;
    state = next;
    onChange(state);
  }

  function resolveAuthWaiters(value) {
    const waiters = authWaiters.splice(0, authWaiters.length);
    for (const waiter of waiters) waiter(value);
  }

  function sendCommand(payload) {
    if (!child || !child.stdin || child.stdin.destroyed) return false;
    try {
      child.stdin.write(`${JSON.stringify(payload)}\n`);
      return true;
    } catch {
      return false;
    }
  }

  function handleEvent(event) {
    if (!event || typeof event !== 'object') return;
    if (event.type === 'auth_url') {
      const url = typeof event.url === 'string' ? event.url : '';
      if (!isAllowedAuthUrl(url)) {
        update({ error: '收到了不受信任的 Tailscale 登录链接。' });
        resolveAuthWaiters('');
        return;
      }
      update({ authUrl: url, error: null });
      resolveAuthWaiters(url);
      if (url !== lastOpenedAuthUrl) {
        lastOpenedAuthUrl = url;
        void Promise.resolve(openExternal(url)).catch((error) => {
          update({ error: error?.message || '无法打开 Tailscale 登录页面。' });
        });
      }
      return;
    }
    if (event.type === 'error') {
      update({ error: typeof event.message === 'string' ? event.message : 'Tailscale 发生未知错误。' });
      resolveAuthWaiters('');
      return;
    }
    if (event.type === 'status') {
      const phase = typeof event.phase === 'string' && event.phase ? event.phase : 'stopped';
      const clearAuth = phase === 'running' || phase === 'stopped';
      if (clearAuth) lastOpenedAuthUrl = '';
      update({
        phase,
        ip: typeof event.ip === 'string' ? event.ip : '',
        dnsName: typeof event.dnsName === 'string' ? event.dnsName : '',
        hostname: typeof event.hostname === 'string' && event.hostname ? event.hostname : state.hostname,
        connectionMode: typeof event.connectionMode === 'string' ? event.connectionMode : '',
        authUrl: clearAuth ? '' : state.authUrl,
        error: typeof event.message === 'string' && event.message ? event.message : (phase === 'running' ? null : state.error)
      });
    }
  }

  function onStdoutChunk(chunk) {
    stdoutBuffer += chunk.toString('utf8');
    while (true) {
      const newline = stdoutBuffer.indexOf('\n');
      if (newline === -1) break;
      const line = stdoutBuffer.slice(0, newline).trim();
      stdoutBuffer = stdoutBuffer.slice(newline + 1);
      if (!line) continue;
      try {
        handleEvent(JSON.parse(line));
      } catch {
        // Ignore malformed log fragments on stdout.
      }
    }
  }

  async function saveConfig(enabled) {
    await fs.mkdir(stateDirectory, { recursive: true });
    const temporaryFile = `${configFile}.tmp`;
    await fs.writeFile(temporaryFile, JSON.stringify({ enabled }, null, 2));
    await fs.rename(temporaryFile, configFile);
  }

  async function loadConfig() {
    try {
      const parsed = JSON.parse(await fs.readFile(configFile, 'utf8'));
      return parsed?.enabled === true;
    } catch (error) {
      if (error.code !== 'ENOENT') console.error('Could not read Tailscale config:', error.message);
      return false;
    }
  }

  async function startHelper() {
    if (!available) throw new Error('当前环境缺少内置 Tailscale 组件。');
    if (child) return;

    await fs.mkdir(stateDirectory, { recursive: true });
    stoppingChild = false;
    stdoutBuffer = '';
    lastOpenedAuthUrl = '';

    const proc = spawn(binaryPath, [], {
      stdio: ['pipe', 'pipe', 'pipe'],
      windowsHide: true
    });
    child = proc;

    proc.stdout?.on('data', onStdoutChunk);
    proc.stderr?.on('data', () => {});
    proc.once('error', (error) => {
      if (child === proc) {
        child = null;
        update({ phase: 'error', ip: '', dnsName: '', connectionMode: '', authUrl: '', error: error.message });
      }
      resolveAuthWaiters('');
    });
    proc.once('exit', (code, signal) => {
      if (child === proc) {
        child = null;
        if (stoppingChild) {
          update({ phase: 'stopped', ip: '', dnsName: '', connectionMode: '', authUrl: '' });
        } else {
          update({
            phase: 'error',
            ip: '',
            dnsName: '',
            connectionMode: '',
            authUrl: '',
            error: `Tailscale 服务意外退出（${signal ?? code ?? 'unknown'}）。`
          });
        }
      }
      resolveAuthWaiters('');
    });

    update({ phase: 'starting', error: null });
    sendCommand({ type: 'start', stateDir: stateDirectory, hostname, basePort: port });
  }

  async function stopHelper() {
    const proc = child;
    if (!proc) {
      update({ phase: 'stopped', ip: '', dnsName: '', connectionMode: '', authUrl: '', error: null });
      return;
    }

    stoppingChild = true;
    sendCommand({ type: 'stop' });

    const exitPromise = once(proc, 'exit').catch(() => {});
    const waitWithTimeout = (ms) => Promise.race([
      exitPromise.then(() => true),
      new Promise((resolve) => setTimeout(() => resolve(false), ms))
    ]);

    if (!(await waitWithTimeout(STOP_GRACE_MS))) {
      try { proc.kill('SIGTERM'); } catch {}
      if (!(await waitWithTimeout(KILL_GRACE_MS))) {
        try { proc.kill('SIGKILL'); } catch {}
        await exitPromise;
      }
    }

    if (child === proc) child = null;
    stoppingChild = false;
    update({ phase: 'stopped', ip: '', dnsName: '', connectionMode: '', authUrl: '', error: null });
  }

  function schedule(operation) {
    const result = queue.then(operation);
    queue = result.catch(() => {});
    return result;
  }

  return {
    getState: () => state,
    load: () => schedule(async () => {
      const enabled = await loadConfig();
      update({ enabled });
      if (enabled && available) {
        await startHelper();
      }
      return state;
    }),
    setEnabled: (enabled) => schedule(async () => {
      const next = Boolean(enabled);
      await saveConfig(next);
      update({ enabled: next, error: null });
      if (next) {
        await startHelper();
      } else {
        await stopHelper();
      }
      return state;
    }),
    login: () => schedule(async () => {
      if (!state.enabled) {
        await saveConfig(true);
        update({ enabled: true, error: null });
      }
      if (!child) {
        await startHelper();
      }
      lastOpenedAuthUrl = '';
      if (state.authUrl && isAllowedAuthUrl(state.authUrl)) {
        lastOpenedAuthUrl = state.authUrl;
        await openExternal(state.authUrl);
        return state;
      }
      const authPromise = new Promise((resolve) => {
        const timer = setTimeout(() => resolve(''), AUTH_TIMEOUT_MS);
        authWaiters.push((url) => {
          clearTimeout(timer);
          resolve(url);
        });
      });
      sendCommand({ type: 'login' });
      await authPromise;
      return state;
    }),
    logout: () => schedule(async () => {
      lastOpenedAuthUrl = '';
      if (child) {
        sendCommand({ type: 'logout' });
      }
      return state;
    }),
    teardown: () => schedule(() => stopHelper())
  };
}

module.exports = {
  createTailscaleController,
  formatTailscaleHostname,
  isAllowedAuthUrl
};
