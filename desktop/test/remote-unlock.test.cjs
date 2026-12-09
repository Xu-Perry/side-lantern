const assert = require('node:assert/strict');
const net = require('node:net');
const test = require('node:test');
const {probeScreenSharing} = require('../lib/remote-unlock.cjs');

test('probeScreenSharing resolves true when a local TCP listener accepts connections', async () => {
  const server = net.createServer(socket => socket.end());
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const {port} = server.address();
  try {
    assert.equal(await probeScreenSharing({host: '127.0.0.1', port, timeoutMs: 250}), true);
  } finally {
    await new Promise(resolve => server.close(resolve));
  }
});

test('probeScreenSharing resolves false when nothing listens on the target port', async () => {
  const server = net.createServer();
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const {port} = server.address();
  await new Promise(resolve => server.close(resolve));
  assert.equal(await probeScreenSharing({host: '127.0.0.1', port, timeoutMs: 250}), false);
});
