const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');
const { createClientStore, DEFAULT_STREAM_SETTINGS, parseResolution } = require('../lib/client-store.cjs');

test('fresh install defaults allowRemoteControl to false and persists stream settings & hosts', async (t) => {
  const dir = await fs.realpath(await fs.mkdtemp(path.join(os.tmpdir(), 'sl-cstore-fresh-')));
  t.after(() => fs.rm(dir, { recursive: true, force: true }));

  const store = createClientStore({ dataDirectory: dir });
  const loaded = await store.load();
  assert.equal(loaded.allowRemoteControl, false);
  assert.equal(loaded.migratedFromLegacyHost, false);
  assert.deepEqual(loaded.streamSettings, DEFAULT_STREAM_SETTINGS);

  await store.setAllowRemoteControl(true);
  assert.equal(store.getState().allowRemoteControl, true);

  await store.updateStreamSettings({
    resolution: '3840x2160',
    fps: 120,
    bitrateKbps: 50000,
    codec: 'hevc',
    displayMode: 'extend',
    captureSystemKeys: true,
    mouseMode: 'absolute',
    windowMode: 'fullscreen'
  });

  const host = await store.upsertHost({
    name: 'Office PC',
    address: '192.168.1.42',
    port: 48989,
    route: 'manual',
    manual: true
  });
  assert.equal(host.port, 48989);
  assert.equal(host.httpsPort, 48984);

  await store.markHostPaired(host.id, {
    serverCertPem: '-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----',
    uniqueId: 'host-uuid-1',
    platform: 'windows'
  });
  await store.markRecentHost(host.id);

  // Reload in a brand-new store instance
  const reloaded = createClientStore({ dataDirectory: dir });
  const state = await reloaded.load();
  assert.equal(state.allowRemoteControl, true);
  assert.equal(state.recentHostId, host.id);
  assert.equal(state.streamSettings.resolution, '3840x2160');
  assert.equal(state.streamSettings.fps, 120);
  assert.equal(state.streamSettings.captureSystemKeys, true);
  assert.equal(state.hosts.length, 1);
  assert.equal(state.hosts[0].paired, true);
  assert.equal(state.hosts[0].platform, 'windows');

  // Unpair clears cert and paired flag
  await reloaded.markHostUnpaired(host.id);
  assert.equal(reloaded.getState().hosts[0].paired, false);
  assert.equal(reloaded.getState().hosts[0].serverCertPem, '');

  // Remove clears recentHostId too
  await reloaded.removeHost(host.id);
  assert.equal(reloaded.getState().hosts.length, 0);
  assert.equal(reloaded.getState().recentHostId, null);
});

test('upgrade auto-migrates allowRemoteControl to true when host/config/sunshine_state.json exists', async (t) => {
  const dir = await fs.realpath(await fs.mkdtemp(path.join(os.tmpdir(), 'sl-cstore-upgrade-')));
  t.after(() => fs.rm(dir, { recursive: true, force: true }));

  const configDir = path.join(dir, 'host', 'config');
  await fs.mkdir(configDir, { recursive: true });
  await fs.writeFile(path.join(configDir, 'sunshine_state.json'), '{"root":{}}');

  const store = createClientStore({ dataDirectory: dir });
  const state = await store.load();
  assert.equal(state.allowRemoteControl, true);
  assert.equal(state.migratedFromLegacyHost, true);

  // User can subsequently disable it and the preference persists across restarts
  await store.setAllowRemoteControl(false);
  const store2 = createClientStore({ dataDirectory: dir });
  const state2 = await store2.load();
  assert.equal(state2.allowRemoteControl, false);
});

test('validates invalid ports and stream settings cleanly', async (t) => {
  const dir = await fs.realpath(await fs.mkdtemp(path.join(os.tmpdir(), 'sl-cstore-val-')));
  t.after(() => fs.rm(dir, { recursive: true, force: true }));

  const store = createClientStore({ dataDirectory: dir });
  await store.load();

  await assert.rejects(() => store.upsertHost({ name: 'Bad', address: '192.168.1.5', port: 80 }), /1024/);
  await assert.rejects(() => store.upsertHost({ name: 'Bad', address: 'bad host/name', port: 47989 }), /有效的 IP/);
  await assert.rejects(() => store.updateStreamSettings({ fps: 999 }), /帧率/);
  await assert.rejects(() => store.updateStreamSettings({ bitrateKbps: 100 }), /码率/);
  assert.deepEqual(parseResolution('2560x1440'), { width: 2560, height: 1440 });
});
