const assert = require('node:assert/strict');
const { test } = require('node:test');
const { mergeRemoteDevices } = require('../lib/remote-devices.cjs');

test('mergeRemoteDevices merges saved, LAN, and Tailscale hosts while skipping self', () => {
  const devices = mergeRemoteDevices({
    localAddresses: ['192.168.1.36', '100.64.0.10'],
    localPort: 47989,
    tailscaleEnabled: true,
    savedHosts: [
      { id: 'host:1', name: 'STUDIO-PC', address: '192.168.1.28', port: 47989, route: 'lan', paired: true, platform: 'windows', lastConnectedAt: 200 },
      { id: 'host:2', name: 'Office Custom', address: '10.0.0.5', port: 48989, route: 'manual', paired: false, manual: true }
    ],
    lanHosts: [
      { id: 'lan:192.168.1.36:47989', name: 'Self', address: '192.168.1.36', port: 47989 },
      { id: 'lan:192.168.1.28:47989', name: 'STUDIO-PC', address: '192.168.1.28', port: 47989 }
    ],
    tailscalePeers: [
      { id: 'self', hostname: 'my-mac-sl-server', ip: '100.64.0.10', os: 'macos', online: true, sideLanternHost: true },
      { id: 'p1', hostname: 'mac-mini-sl-server', ip: '100.64.0.27', os: 'macOS', online: true, sideLanternHost: true, connectionMode: 'direct' },
      { id: 'p2', hostname: 'iphone-16', ip: '100.64.0.99', os: 'iOS', online: true, sideLanternHost: false }
    ]
  });

  // Self LAN & self Tailscale & non-desktop iPhone should be excluded
  assert.equal(devices.length, 3);
  const studio = devices.find(d => d.address === '192.168.1.28');
  assert.equal(studio.id, 'host:1');
  assert.equal(studio.paired, true);
  assert.equal(studio.online, true);
  assert.equal(studio.route, 'lan');

  const mini = devices.find(d => d.address === '100.64.0.27');
  assert.equal(mini.name, 'mac-mini');
  assert.equal(mini.route, 'tailscale');
  assert.equal(mini.connectionMode, 'direct');
  assert.equal(mini.platform, 'macos');

  const custom = devices.find(d => d.address === '10.0.0.5');
  assert.equal(custom.port, 48989);
  assert.equal(custom.manual, true);
});
