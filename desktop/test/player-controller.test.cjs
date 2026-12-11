const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const { PassThrough } = require('node:stream');
const { test } = require('node:test');
const { createPlayerController } = require('../lib/player-controller.cjs');

class FakePlayerProcess extends EventEmitter {
  constructor(args) {
    super();
    this.args = args;
    this.stdin = new PassThrough();
    this.stdout = new PassThrough();
    this.stderr = new PassThrough();
    this.commands = [];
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
  emitEvent(ev) {
    this.stdout.write(`${JSON.stringify(ev)}\n`);
  }
  kill(signal) {
    queueMicrotask(() => this.emit('exit', 0, signal));
  }
}

test('player controller sends secrets via stdin NDJSON only, never argv, and handles events', async () => {
  let spawnedProc = null;
  const controller = createPlayerController({
    binaryPath: '/opt/sidelantern/sidelantern-player',
    existsSync: () => true,
    spawn(_bin, args) {
      spawnedProc = new FakePlayerProcess(args);
      return spawnedProc;
    }
  });

  assert.equal(controller.getState().available, true);
  assert.equal(controller.getState().phase, 'idle');

  const secretKey = '0123456789ABCDEF0123456789ABCDEF';
  await controller.start({
    hostId: 'host-1',
    hostName: 'STUDIO-PC',
    appTitle: 'Desktop',
    hostAddress: '192.168.1.28',
    httpPort: 47989,
    httpsPort: 47984,
    rtspSessionUrl: 'rtspenc://192.168.1.28:48010',
    appVersion: '7.1.431.-1',
    gfeVersion: '3.23.0.74',
    serverCodecModeSupport: 65793,
    width: 2560,
    height: 1440,
    fps: 60,
    bitrateKbps: 25000,
    codec: 'hevc',
    hdr: true,
    riKeyHex: secretKey,
    riKeyId: 12345,
    captureSystemKeys: false,
    showStatsOverlay: true,
    mouseMode: 'absolute',
    fullscreen: false,
    title: 'STUDIO-PC · Desktop'
  });

  await new Promise(r => setImmediate(r));
  // Verify argv never contains the AES key!
  assert.deepEqual(spawnedProc.args, ['--ipc-stdio']);
  assert.equal(spawnedProc.args.join(' ').includes(secretKey), false);

  assert.equal(spawnedProc.commands[0].type, 'start');
  assert.equal(spawnedProc.commands[0].riKeyHex, secretKey);
  assert.equal(spawnedProc.commands[0].width, 2560);
  assert.equal(spawnedProc.commands[0].hdr, true);
  assert.equal(spawnedProc.commands[0].mouseMode, 'absolute');
  assert.equal(spawnedProc.commands[0].showStatsOverlay, true);
  assert.equal(controller.getState().hdr, true);
  assert.equal(controller.getState().phase, 'connecting');

  spawnedProc.emitEvent({ type: 'state', phase: 'streaming' });
  spawnedProc.emitEvent({ type: 'stats', fps: 60, decodedFps: 60, rttMs: 3, width: 2560, height: 1440 });
  await new Promise(r => setImmediate(r));
  assert.equal(controller.getState().phase, 'streaming');
  assert.equal(controller.getState().stats.rttMs, 3);

  await controller.setCaptureKeys(true);
  await new Promise(r => setImmediate(r));
  assert.deepEqual(spawnedProc.commands.at(-1), { type: 'set_capture_keys', enabled: true });

  await controller.setStatsOverlay(false);
  await new Promise(r => setImmediate(r));
  assert.deepEqual(spawnedProc.commands.at(-1), { type: 'set_stats_overlay', enabled: false });

  const stopPromise = controller.stop();
  await new Promise(r => setImmediate(r));
  assert.deepEqual(spawnedProc.commands.at(-1), { type: 'stop' });
  spawnedProc.emit('exit', 0, null);
  await stopPromise;
  assert.equal(controller.getState().phase, 'idle');
});

test('player controller reports PLAYER_BINARY_MISSING cleanly when binary is not yet installed', async () => {
  const controller = createPlayerController({
    binaryPath: '/nonexistent/sidelantern-player',
    existsSync: () => false
  });
  assert.equal(controller.getState().available, false);
  await assert.rejects(
    () => controller.start({
      hostAddress: '127.0.0.1',
      rtspSessionUrl: 'rtsp://127.0.0.1:48010',
      riKeyHex: '00112233445566778899AABBCCDDEEFF'
    }),
    (err) => err.code === 'PLAYER_BINARY_MISSING'
  );
  assert.equal(controller.getState().phase, 'error');
});

test('player controller forwards stderr chunks and lifecycle events to onLog without leaking riKeyHex', async () => {
  let spawnedProc = null;
  const logged = [];
  const controller = createPlayerController({
    binaryPath: '/opt/sidelantern/sidelantern-player',
    existsSync: () => true,
    spawn(_bin, args) {
      spawnedProc = new FakePlayerProcess(args);
      return spawnedProc;
    },
    onLog(data, isChunk) {
      logged.push({ text: Buffer.isBuffer(data) ? data.toString('utf8') : String(data), isChunk });
    }
  });

  const secretKey = 'FEDCBA9876543210FEDCBA9876543210';
  await controller.start({
    hostId: 'host-1',
    hostName: 'STUDIO-PC',
    hostAddress: '192.168.1.28',
    rtspSessionUrl: 'rtspenc://192.168.1.28:48010',
    riKeyHex: secretKey,
    width: 3024,
    height: 1964,
    fps: 60,
    bitrateKbps: 25000,
    codec: 'hevc'
  });

  spawnedProc.stderr.write('[decoder] setup ok codec=hevc 3024x1964@60fps mode=videotoolbox\n');
  spawnedProc.emitEvent({ type: 'state', phase: 'streaming', message: 'Streaming' });
  spawnedProc.emitEvent({ type: 'error', code: 'STAGE_FAILED', message: 'RTSP failed' });
  await new Promise(r => setImmediate(r));

  const stopPromise = controller.stop();
  await new Promise(r => setImmediate(r));
  spawnedProc.emit('exit', 0, null);
  await stopPromise;

  const combined = logged.map(entry => entry.text).join('\n');
  assert.match(combined, /3024x1964@60fps/);
  assert.match(combined, /setup ok codec=hevc/);
  assert.match(combined, /state phase=streaming/);
  assert.match(combined, /error code=STAGE_FAILED/);
  assert.match(combined, /exit code=0/);
  assert.equal(combined.includes(secretKey), false);
});
