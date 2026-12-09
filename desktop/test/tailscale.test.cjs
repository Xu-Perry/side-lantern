const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { PassThrough } = require('node:stream');
const { test } = require('node:test');
const { createTailscaleController, formatTailscaleHostname, isAllowedAuthUrl } = require('../lib/tailscale.cjs');

class FakeHelperProcess extends EventEmitter {
  constructor() {
    super();
    this.stdin = new PassThrough();
    this.stdout = new PassThrough();
    this.stderr = new PassThrough();
    this.commands = [];
    this.signals = [];
    this.stdin.setEncoding('utf8');
    let buf = '';
    this.stdin.on('data', (chunk) => {
      buf += chunk;
      while (true) {
        const idx = buf.indexOf('\n');
        if (idx === -1) break;
        const line = buf.slice(0, idx).trim();
        buf = buf.slice(idx + 1);
        if (line) this.commands.push(JSON.parse(line));
      }
    });
  }

  emitEvent(event) {
    this.stdout.write(`${JSON.stringify(event)}\n`);
  }

  kill(signal) {
    this.signals.push(signal);
    queueMicrotask(() => this.emit('exit', 0, signal));
  }
}

test('formatTailscaleHostname appends -sl-server and strips .local suffix', () => {
  assert.equal(formatTailscaleHostname('MacBook-Pro.local'), 'MacBook-Pro-sl-server');
  assert.equal(formatTailscaleHostname('StudioMac'), 'StudioMac-sl-server');
  assert.equal(formatTailscaleHostname('StudioMac-sl-server'), 'StudioMac-sl-server');
  assert.equal(formatTailscaleHostname(''), 'SideLantern-sl-server');
  assert.equal(formatTailscaleHostname(undefined), 'SideLantern-sl-server');
  const longHost = formatTailscaleHostname('a'.repeat(70));
  assert.equal(longHost.length, 63);
  assert.ok(longHost.endsWith('-sl-server'));
});

test('isAllowedAuthUrl accepts only HTTPS tailscale.com domains', () => {
  assert.equal(isAllowedAuthUrl('https://login.tailscale.com/a/123456'), true);
  assert.equal(isAllowedAuthUrl('https://tailscale.com/login'), true);
  assert.equal(isAllowedAuthUrl('http://login.tailscale.com/a/123456'), false);
  assert.equal(isAllowedAuthUrl('https://tailscale.com.evil.example/a/123'), false);
  assert.equal(isAllowedAuthUrl('not-a-url'), false);
});

test('createTailscaleController drives login, state updates, persistence, logout, and teardown', async (t) => {
  const dir = await fs.realpath(await fs.mkdtemp(path.join(os.tmpdir(), 'sl-tsnet-')));
  t.after(() => fs.rm(dir, { recursive: true, force: true }));

  const openedUrls = [];
  const children = [];
  const controller = createTailscaleController({
    binaryPath: '/usr/local/bin/side-lantern-tsnet',
    stateDirectory: dir,
    port: 48989,
    hostname: 'Studio Mac',
    spawn() {
      const proc = new FakeHelperProcess();
      children.push(proc);
      return proc;
    },
    openExternal: (url) => {
      openedUrls.push(url);
    }
  });

  await controller.load();
  assert.equal(controller.getState().available, true);
  assert.equal(controller.getState().enabled, false);
  assert.equal(children.length, 0);

  await controller.setEnabled(true);
  assert.equal(children.length, 1);
  const proc = children[0];
  await new Promise((r) => setImmediate(r));
  assert.deepEqual(proc.commands[0], {
    type: 'start',
    stateDir: dir,
    hostname: 'Studio Mac',
    basePort: 48989
  });

  proc.emitEvent({ type: 'status', phase: 'needs_login' });
  proc.emitEvent({ type: 'auth_url', url: 'https://login.tailscale.com/a/abc123' });
  await new Promise((r) => setImmediate(r));
  assert.equal(controller.getState().phase, 'needs_login');
  assert.deepEqual(openedUrls, ['https://login.tailscale.com/a/abc123']);

  // Reject untrusted auth URLs without opening external browser.
  proc.emitEvent({ type: 'auth_url', url: 'https://evil.example/login' });
  await new Promise((r) => setImmediate(r));
  assert.deepEqual(openedUrls, ['https://login.tailscale.com/a/abc123']);
  assert.match(controller.getState().error, /不受信任/);

  proc.emitEvent({
    type: 'status',
    phase: 'running',
    ip: '100.64.0.22',
    dnsName: 'studio-mac.tailnet.ts.net',
    hostname: 'studio-mac',
    connectionMode: 'direct'
  });
  await new Promise((r) => setImmediate(r));
  assert.equal(controller.getState().phase, 'running');
  assert.equal(controller.getState().ip, '100.64.0.22');
  assert.equal(controller.getState().connectionMode, 'direct');
  assert.equal(controller.getState().error, null);

  // Persisted enabled state reloads cleanly.
  const persisted = JSON.parse(await fs.readFile(path.join(dir, 'config.json'), 'utf8'));
  assert.equal(persisted.enabled, true);

  await controller.logout();
  await new Promise((r) => setImmediate(r));
  assert.equal(proc.commands.at(-1).type, 'logout');

  const teardownPromise = controller.teardown();
  await new Promise((r) => setImmediate(r));
  assert.equal(proc.commands.at(-1).type, 'stop');
  proc.emit('exit', 0, null);
  await teardownPromise;
  assert.equal(controller.getState().phase, 'stopped');
});

test('createTailscaleController surfaces unexpected helper crashes', async (t) => {
  const dir = await fs.realpath(await fs.mkdtemp(path.join(os.tmpdir(), 'sl-tsnet-crash-')));
  t.after(() => fs.rm(dir, { recursive: true, force: true }));

  let proc;
  const controller = createTailscaleController({
    binaryPath: '/usr/local/bin/side-lantern-tsnet',
    stateDirectory: dir,
    port: 47989,
    spawn() {
      proc = new FakeHelperProcess();
      return proc;
    }
  });

  await controller.setEnabled(true);
  proc.emit('exit', 1, null);
  await new Promise((r) => setImmediate(r));
  assert.equal(controller.getState().phase, 'error');
  assert.match(controller.getState().error, /意外退出/);
});
