const assert = require('node:assert/strict');
const test = require('node:test');
const {createVirtualDisplay} = require('../lib/virtual-display.cjs');

const displayId = '{5eb52002-659f-5729-bdd8-9cdc4efd1bf5}';
const anotherId = '{4d845f49-cfdb-59e3-9da4-529ceb2a8293}';
const firstMode = {width: 1920, height: 1080, refreshRate: 60};
const secondMode = {width: 2560, height: 1440, refreshRate: 120};

test('a Windows-attached MttVDD monitor resolves to the current Sunshine device ID and supported modes', async () => {
  const adapter = createVirtualDisplay({
    probe: async () => ({
      detected: true,
      outputs: [{
        windowsName: String.raw`\\.\DISPLAY2`,
        mode: firstMode,
        modes: [secondMode, firstMode, secondMode, {width: 1, height: 1, refreshRate: 0}]
      }]
    }),
    getEngineOutputs: async () => [
      {device_id: anotherId, display_name: String.raw`\\.\DISPLAY1`},
      {device_id: displayId, display_name: String.raw`\\.\display2`}
    ]
  });

  const status = await adapter.getStatus();
  assert.equal(status.detected, true);
  assert.equal(status.enabled, true);
  assert.equal(status.available, false);
  assert.equal(status.controllable, false);
  assert.equal(status.outputId, displayId);
  assert.deepEqual(status.modes, [firstMode, secondMode]);
  assert.deepEqual(status.outputs[0].mode, firstMode);
});

test('a shared installed driver is detected even when Windows has no attached extended output', async () => {
  const adapter = createVirtualDisplay({
    probe: async () => ({detected: true, outputs: []}),
    getEngineOutputs: async () => [{device_id: displayId, display_name: ''}]
  });

  const status = await adapter.getStatus();
  assert.equal(status.detected, true);
  assert.equal(status.enabled, false);
  assert.equal(status.outputId, undefined);
  assert.deepEqual(status.modes, []);
});

test('legacy engine failures leave a shared output visible without guessing the device ID', async () => {
  const adapter = createVirtualDisplay({
    probe: async () => ({detected: true, outputs: [{windowsName: String.raw`\\.\DISPLAY2`, modes: [firstMode]}]}),
    getEngineOutputs: async () => {throw new Error('HTTP 404');}
  });

  const status = await adapter.getStatus();
  assert.equal(status.enabled, true);
  assert.equal(status.outputId, undefined);
  assert.deepEqual(status.modes, [firstMode]);
});

test('multiple shared displays have separate IDs and leave the automatic choice unset', async () => {
  const first = {windowsName: String.raw`\\.\DISPLAY2`, modes: [firstMode]};
  const second = {windowsName: String.raw`\\.\DISPLAY3`, modes: [secondMode]};
  const adapter = createVirtualDisplay({
    probe: async () => ({detected: true, outputs: [first, second]}),
    getEngineOutputs: async () => [
      {device_id: displayId, display_name: first.windowsName},
      {device_id: anotherId, display_name: second.windowsName}
    ]
  });

  const status = await adapter.getStatus();
  assert.equal(status.outputId, undefined);
  assert.deepEqual(status.outputs.map(output => output.outputId), [displayId, anotherId]);
});

test('apply and teardown never change the shared driver even when the monitor is present', async () => {
  let probes = 0;
  const adapter = createVirtualDisplay({
    probe: async () => {probes++; return {detected: true, outputs: []};}
  });

  await assert.rejects(adapter.apply({enabled: true, ...firstMode}), {code: 'DISPLAY_NOT_OWNED'});
  await assert.rejects(adapter.apply({enabled: false}), {code: 'DISPLAY_NOT_OWNED'});
  await adapter.teardown();
  assert.equal(probes, 0);
});

test('failed Windows enumeration reports unavailable rather than an invented output', async () => {
  const adapter = createVirtualDisplay({probe: async () => {throw new Error('probe failed');}});
  const status = await adapter.getStatus();
  assert.equal(status.enabled, false);
  assert.equal(status.detected, false);
  assert.equal(status.available, false);
  assert.deepEqual(status.outputs, []);
  assert.match(status.reason, /无法读取/);
});

test('without a Windows probe on macOS returns a clear pending status', {skip: process.platform !== 'darwin'}, async () => {
  const adapter = createVirtualDisplay();
  const status = await adapter.getStatus();
  assert.equal(status.enabled, false);
  assert.equal(status.detected, false);
  assert.equal(status.available, false);
  assert.match(status.reason, /启动服务后可管理 macOS 虚拟显示器/);
});

test('managed macOS virtual display reports modes, output ID when enabled, and delegates apply', async () => {
  const applied = [];
  let enabled = false;
  const adapter = createVirtualDisplay({
    platform: 'darwin',
    getManagedDisplay: async () => ({
      available: true,
      controllable: true,
      detected: true,
      enabled,
      outputId: 'macos-virtual-sidelantern',
      displayName: enabled ? '2' : '',
      mode: enabled ? firstMode : null,
      modes: [secondMode, firstMode],
    }),
    setManagedDisplay: async payload => {
      applied.push(payload);
      enabled = payload.enabled;
      return {available: true, controllable: true, detected: true, enabled};
    }
  });

  const ready = await adapter.getStatus();
  assert.equal(ready.available, true);
  assert.equal(ready.controllable, true);
  assert.equal(ready.enabled, false);
  assert.equal(ready.outputId, undefined);
  assert.deepEqual(ready.modes, [firstMode, secondMode]);
  assert.match(ready.reason, /macOS 虚拟显示器已就绪/);

  await adapter.apply({enabled: true, ...firstMode});
  assert.deepEqual(applied, [{enabled: true, ...firstMode}]);
  const active = await adapter.getStatus();
  assert.equal(active.enabled, true);
  assert.equal(active.outputId, 'macos-virtual-sidelantern');
  assert.deepEqual(active.outputs[0].mode, firstMode);
  assert.match(active.reason, /SideLantern 虚拟副屏已启用/);
});
