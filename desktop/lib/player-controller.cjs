const { spawn: defaultSpawn } = require('node:child_process');
const { once } = require('node:events');
const { existsSync: defaultExistsSync } = require('node:fs');

const STOP_GRACE_MS = 3000;
const KILL_GRACE_MS = 2000;

function createPlayerController({
  binaryPath = '',
  existsSync = defaultExistsSync,
  spawn = defaultSpawn,
  onChange = () => {},
  onLog = () => {}
} = {}) {
  const isAvailable = () => typeof binaryPath === 'string' && binaryPath.length > 0 && existsSync(binaryPath);

  function emitLog(data, isChunk = false) {
    try {
      onLog(data, isChunk);
    } catch {
      // Never let log callbacks interrupt player control flow.
    }
  }

  let state = {
    available: isAvailable(),
    phase: 'idle',
    hostId: null,
    hostName: '',
    appTitle: '',
    message: '',
    error: null,
    stats: null,
    hdr: false,
    captureSystemKeys: false,
    showStatsOverlay: false
  };

  let child = null;
  let stopping = false;
  let stdoutBuffer = '';
  let queue = Promise.resolve();

  function update(patch) {
    const next = { ...state, available: isAvailable(), ...patch };
    if (JSON.stringify(next) === JSON.stringify(state)) return;
    state = next;
    onChange({ ...state });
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
    if (event.type === 'state') {
      const phase = ['connecting', 'streaming', 'stopped'].includes(event.phase)
        ? event.phase
        : state.phase;
      const msg = typeof event.message === 'string' ? event.message : '';
      emitLog(`[lifecycle] state phase=${phase}${msg ? ` message=${msg}` : ''}`);
      update({
        phase: phase === 'stopped' ? 'idle' : phase,
        message: msg,
        ...(phase === 'streaming' ? { error: null } : {}),
        ...(phase === 'stopped' ? { hostId: null, hostName: '', appTitle: '', stats: null } : {})
      });
      return;
    }
    if (event.type === 'error') {
      const errMsg = typeof event.message === 'string' && event.message
        ? event.message
        : (typeof event.code === 'string' ? event.code : '播放器发生未知错误。');
      emitLog(`[lifecycle] error code=${event.code || 'UNKNOWN'} message=${errMsg}`);
      update({
        phase: 'error',
        error: errMsg
      });
      return;
    }
    if (event.type === 'stats') {
      update({
        stats: {
          fps: Number(event.fps || 0),
          decodedFps: Number(event.decodedFps || 0),
          rttMs: Number(event.rttMs || 0),
          width: Number(event.width || 0),
          height: Number(event.height || 0)
        }
      });
    }
  }

  function onStdoutChunk(chunk) {
    stdoutBuffer += chunk.toString('utf8');
    while (true) {
      const idx = stdoutBuffer.indexOf('\n');
      if (idx === -1) break;
      const line = stdoutBuffer.slice(0, idx).trim();
      stdoutBuffer = stdoutBuffer.slice(idx + 1);
      if (!line) continue;
      try {
        handleEvent(JSON.parse(line));
      } catch {
        // Ignore non-JSON diagnostic fragments on stdout.
      }
    }
  }

  async function stopChild() {
    const proc = child;
    if (!proc) {
      update({ phase: 'idle', hostId: null, hostName: '', appTitle: '', message: '', stats: null });
      return;
    }

    stopping = true;
    emitLog('[lifecycle] stopping player process');
    sendCommand({ type: 'stop' });

    const exitPromise = once(proc, 'exit').catch(() => {});
    const wait = (ms) => Promise.race([
      exitPromise.then(() => true),
      new Promise(resolve => setTimeout(() => resolve(false), ms))
    ]);

    if (!(await wait(STOP_GRACE_MS))) {
      try { proc.kill('SIGTERM'); } catch {}
      if (!(await wait(KILL_GRACE_MS))) {
        try { proc.kill('SIGKILL'); } catch {}
        await exitPromise;
      }
    }

    if (child === proc) child = null;
    stopping = false;
    update({ phase: 'idle', hostId: null, hostName: '', appTitle: '', message: '', stats: null });
  }

  function schedule(fn) {
    const job = queue.then(fn);
    queue = job.catch(() => {});
    return job;
  }

  return {
    getState: () => ({ ...state, available: isAvailable() }),

    start: (options) => schedule(async () => {
      if (!isAvailable()) {
        const error = new Error('原生播放器（sidelantern-player）尚未安装或构建。');
        error.code = 'PLAYER_BINARY_MISSING';
        update({ phase: 'error', error: error.message });
        throw error;
      }
      if (!options || !options.hostAddress || !options.rtspSessionUrl || !options.riKeyHex) {
        throw new Error('缺少播放器启动参数（hostAddress / rtspSessionUrl / riKeyHex）。');
      }

      if (child) {
        await stopChild();
      }

      stopping = false;
      stdoutBuffer = '';

      // Security contract: NEVER pass riKeyHex or session secrets via argv!
      emitLog(
        `[lifecycle] start host=${options.hostAddress}:${Number(options.httpPort || 47989)} ` +
        `${Number(options.width || 1920)}x${Number(options.height || 1080)}@${Number(options.fps || 60)}fps ` +
        `bitrate=${Number(options.bitrateKbps || 20000)}kbps codec=${options.codec || 'auto'} ` +
        `hdr=${Boolean(options.hdr)} ` +
        `mouse=${options.mouseMode === 'absolute' ? 'absolute' : 'relative'} ` +
        `fullscreen=${Boolean(options.fullscreen)} captureKeys=${Boolean(options.captureSystemKeys)} ` +
        `statsOverlay=${Boolean(options.showStatsOverlay)}`
      );
      const proc = spawn(binaryPath, ['--ipc-stdio'], {
        stdio: ['pipe', 'pipe', 'pipe'],
        windowsHide: true
      });
      child = proc;

      proc.stdout?.on('data', onStdoutChunk);
      proc.stderr?.on('data', (chunk) => emitLog(chunk, true));
      proc.once('error', (error) => {
        emitLog(`[lifecycle] process error: ${error.message}`);
        if (child === proc) {
          child = null;
          update({
            phase: 'error',
            hostId: null,
            hostName: '',
            appTitle: '',
            stats: null,
            error: error.message
          });
        }
      });
      proc.once('exit', (code, signal) => {
        emitLog(`[lifecycle] exit code=${code ?? 'null'} signal=${signal ?? 'null'} stopping=${stopping}`);
        if (child === proc) {
          child = null;
          if (stopping || code === 0) {
            update({
              phase: 'idle',
              hostId: null,
              hostName: '',
              appTitle: '',
              message: '',
              stats: null
            });
          } else {
            update({
              phase: 'error',
              hostId: null,
              hostName: '',
              appTitle: '',
              stats: null,
              error: `播放器异常退出（${signal ?? code ?? 'unknown'}）。`
            });
          }
        }
      });

      const hdr = Boolean(options.hdr);
      const captureSystemKeys = Boolean(options.captureSystemKeys);
      const showStatsOverlay = Boolean(options.showStatsOverlay);
      update({
        phase: 'connecting',
        hostId: options.hostId ?? null,
        hostName: options.hostName || options.title || '',
        appTitle: options.appTitle || '',
        message: '',
        error: null,
        stats: null,
        hdr,
        captureSystemKeys,
        showStatsOverlay
      });

      const startCommand = {
        type: 'start',
        hostAddress: options.hostAddress,
        httpPort: Number(options.httpPort || 47989),
        httpsPort: Number(options.httpsPort || 47984),
        rtspSessionUrl: options.rtspSessionUrl,
        appVersion: options.appVersion || '7.1.431.-1',
        gfeVersion: options.gfeVersion || '3.23.0.74',
        serverCodecModeSupport: Number(options.serverCodecModeSupport || 0),
        width: Number(options.width || 1920),
        height: Number(options.height || 1080),
        fps: Number(options.fps || 60),
        bitrateKbps: Number(options.bitrateKbps || 20000),
        codec: options.codec || 'auto',
        hdr,
        riKeyHex: options.riKeyHex,
        riKeyId: Number(options.riKeyId || 0),
        packetSize: Number(options.packetSize || 1024),
        captureSystemKeys,
        showStatsOverlay,
        mouseMode: options.mouseMode === 'absolute' ? 'absolute' : 'relative',
        fullscreen: Boolean(options.fullscreen),
        title: options.title || options.hostName || 'SideLantern'
      };
      sendCommand(startCommand);
      return { ...state };
    }),

    setCaptureKeys: (enabled) => schedule(async () => {
      const next = Boolean(enabled);
      update({ captureSystemKeys: next });
      if (child) {
        sendCommand({ type: 'set_capture_keys', enabled: next });
      }
      return { ...state };
    }),

    setStatsOverlay: (enabled) => schedule(async () => {
      const next = Boolean(enabled);
      update({ showStatsOverlay: next });
      if (child) {
        sendCommand({ type: 'set_stats_overlay', enabled: next });
      }
      return { ...state };
    }),

    stop: () => schedule(() => stopChild()),
    teardown: () => schedule(() => stopChild())
  };
}

module.exports = { createPlayerController };
