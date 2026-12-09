const { app, BrowserWindow, clipboard, dialog, Menu, nativeImage, nativeTheme, safeStorage, shell, systemPreferences, Tray, ipcMain } = require('electron');
const { execFile } = require('node:child_process');
const { once } = require('node:events');
const { existsSync, mkdirSync } = require('node:fs');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { promisify } = require('node:util');
const { createHostController } = require('./lib/host-controller.cjs');
const { prepareProfile } = require('./lib/profile.cjs');
const { ensurePortsAvailable, launchEngine, waitForEngine } = require('./lib/engine.cjs');
const { createSunshineClient } = require('./lib/sunshine-api.cjs');
const { createVirtualDisplay } = require('./lib/virtual-display.cjs');
const { createTailscaleController, formatTailscaleHostname } = require('./lib/tailscale.cjs');
const { createMacPngConverter, createWindowsPngConverter, ensurePngCover } = require('./lib/cover-image.cjs');
const { exportSunshineProfile, restoreSunshineProfile } = require('./lib/migration.cjs');
const { macosBackupStorage } = require('./lib/macos-backup-storage.cjs');
const { windowsBackupStorage } = require('./lib/windows-backup-storage.cjs');
const { languageFromWindows, validatePreferences } = require('./lib/preferences.cjs');
const { openPermissionSettings } = require('./lib/mac-permission-settings.cjs');
const { probeScreenSharing } = require('./lib/remote-unlock.cjs');
const { translate } = require('./renderer/i18n.js');

const isMac = process.platform === 'darwin';
const installed = app.isPackaged;
const port = installed ? 47989 : Number(process.env.SIDELANTERN_TEST_PORT ?? 48989);
const rendererFile = path.join(__dirname, 'renderer', 'index.html');
const defaultPreferences = {theme: 'system', launchAtLogin: false};
const smoke = process.argv.includes('--smoke-test');
const execFileAsync = promisify(execFile);
const convertCoverImage = isMac
  ? createMacPngConverter({execFile: execFileAsync})
  : createWindowsPngConverter({execFile: execFileAsync});
let preferences = defaultPreferences;
let preferencesWrite = Promise.resolve();
let window;
let windowLoading;
let tray;
let quitJob;
let quitAllowed = false;
let timer;
let display = {available: false, detected: false, enabled: false};
let nextDisplayRefresh = 0;
let remoteUnlock = {available: isMac, enabled: false};
let remoteUnlockProbe = null;

app.setName('SideLantern');
app.setAppUserModelId('com.sidelantern.desktop');
if (installed && process.platform === 'win32') {
  const localProfile = path.join(process.env.LOCALAPPDATA ?? app.getPath('appData'), 'SideLantern');
  mkdirSync(localProfile, {recursive: true});
  app.setPath('userData', localProfile);
} else if (process.env.SIDELANTERN_DATA_DIR) {
  app.setPath('userData', path.resolve(process.env.SIDELANTERN_DATA_DIR));
}

const dataDir = app.getPath('userData');
const privateHost = path.join(dataDir, 'host');
const preferencesFile = path.join(dataDir, 'preferences.json');

const host = createHostController({open: openPrivateHost, onChange: publish, resolvePermissions: enrichMacPermissions});
const tsnetBinary = isMac
  ? (installed
      ? path.join(process.resourcesPath, 'engine', 'MacOS', 'side-lantern-tsnet')
      : (process.env.SIDELANTERN_TSNET_BIN || path.join(__dirname, 'native', 'tsnet', 'bin', 'side-lantern-tsnet')))
  : '';
const tailscale = isMac && existsSync(tsnetBinary)
  ? createTailscaleController({
      binaryPath: tsnetBinary,
      stateDirectory: path.join(dataDir, 'tailscale'),
      port,
      hostname: formatTailscaleHostname(os.hostname()),
      openExternal: url => shell.openExternal(url),
      onChange: () => {
        void syncRemoteAccessToEngine();
        publish();
      }
    })
  : {
      getState: () => ({
        available: false, enabled: false, phase: 'stopped', ip: '', dnsName: '',
        hostname: 'SideLantern', connectionMode: '', authUrl: '', error: null
      }),
      load: async () => {},
      setEnabled: async () => { throw new Error('当前环境不支持内置 Tailscale 远程访问。'); },
      login: async () => { throw new Error('当前环境不支持内置 Tailscale 远程访问。'); },
      logout: async () => { throw new Error('当前环境不支持内置 Tailscale 远程访问。'); },
      teardown: async () => {}
    };

async function syncRemoteAccessToEngine() {
  if (host.getState().phase !== 'running') return;
  const ts = tailscale.getState();
  await host.setRemoteAccess({
    tailscaleIp: ts.phase === 'running' ? ts.ip : '',
    magicDns: ts.phase === 'running' ? ts.dnsName : ''
  }).catch(() => {});
}
const virtualDisplay = createVirtualDisplay({
  dataDirectory: dataDir,
  probeExecutable: installed ? path.join(process.resourcesPath, 'ProbeVirtualDisplay.exe') : undefined,
  getEngineOutputs: () => host.getDisplays(),
  getManagedDisplay: () => host.getVirtualDisplay(),
  setManagedDisplay: payload => host.setVirtualDisplay(payload)
});
const MAC_LOCAL_SECRET_PREFIX = 'sl-local-v1:';
const storage = isMac
  ? {
      encryptString: async value => Buffer.from(`${MAC_LOCAL_SECRET_PREFIX}${value}`, 'utf8'),
      async decryptString(encrypted) {
        const text = Buffer.from(encrypted).toString('utf8');
        if (!text.startsWith(MAC_LOCAL_SECRET_PREFIX)) {
          const error = new Error('需要更新本地管理凭据格式。');
          error.code = 'ROTATE_SECRET';
          throw error;
        }
        return text.slice(MAC_LOCAL_SECRET_PREFIX.length);
      }
    }
  : {
      encryptString: value => safeStorage.encryptStringAsync(value),
      async decryptString(encrypted) { return (await safeStorage.decryptStringAsync(encrypted)).result; }
    };

async function ensureEncryption() {
  if (isMac) return;
  if (!(await safeStorage.isAsyncEncryptionAvailable())) throw new Error('当前系统会话无法保护管理凭据。');
}

function getMacAppBundlePath() {
  if (!isMac) return '';
  const match = /^(.+?\.app)(?:\/|$)/.exec(process.execPath);
  if (match && existsSync(match[1])) return match[1];
  return installed ? path.resolve(process.resourcesPath, '../..') : __dirname;
}

let dragIconCache = null;
function getMacDragIcon() {
  if (!dragIconCache) {
    const iconFile = path.join(__dirname, 'assets', 'app-icon.png');
    const loaded = existsSync(iconFile)
      ? nativeImage.createFromPath(iconFile)
      : nativeImage.createFromPath(path.join(__dirname, 'assets', 'tray.png'));
    dragIconCache = loaded.resize({width: 64, height: 64});
  }
  return dragIconCache;
}

function enrichMacPermissions(enginePermissions) {
  if (!isMac) return enginePermissions;
  let appScreenGranted = false;
  let appInputGranted = false;
  try {
    appScreenGranted = systemPreferences.getMediaAccessStatus('screen') === 'granted';
  } catch {}
  try {
    appInputGranted = systemPreferences.isTrustedAccessibilityClient(false);
  } catch {}

  const list = Array.isArray(enginePermissions)
    ? enginePermissions.map(item => ({...item}))
    : [
        {id: 'screen_recording', status: appScreenGranted ? 'granted' : 'denied', required: true, verifiable: true, requestable: true},
        {id: 'input', status: appInputGranted ? 'granted' : 'denied', required: true, verifiable: true, requestable: true},
        {id: 'system_audio', status: 'on_use', required: true, verifiable: false, requestable: true},
        ...(Number(os.release().split('.')[0]) >= 24
          ? [{id: 'local_network', status: 'on_use', required: true, verifiable: false, requestable: true}]
          : [])
      ];

  const liveById = {screen_recording: appScreenGranted, input: appInputGranted};
  for (const item of list) {
    if (Object.hasOwn(liveById, item.id) && item.status !== 'granted' && liveById[item.id]) {
      item.status = Array.isArray(enginePermissions) ? 'restart_required' : 'granted';
    }
  }
  return list;
}

function state() {
  const address = Object.values(os.networkInterfaces()).flat()
    .find(network => network?.family === 'IPv4' && !network.internal)?.address;
  const ts = tailscale.getState();
  const displayAddress = ts.phase === 'running' && ts.ip ? (installed ? ts.ip : `${ts.ip}:${port}`) : '';
  return {...host.getState(),
    macAppPath: getMacAppBundlePath(),
    preferences, display,
    remoteAccess: {...ts, displayAddress},
    remoteUnlock,
    platform: process.platform, hostname: 'SideLantern',
    address: address ? (installed ? address : `${address}:${port}`) : '',
    managementPort: port + 1, version: app.getVersion()};
}

function publish() {
  const contents = window?.webContents;
  if (contents && !contents.isDestroyed()) contents.send('side-lantern:state', state());
}

async function openPrivateHost() {
  const source = installed ? path.join(process.resourcesPath, 'engine') : process.env.SIDELANTERN_ENGINE_DIR;
  if (!isMac && process.platform !== 'win32') throw new Error('当前版本仅支持 Windows 和 macOS。');
  if (!source) throw new Error('请将 SIDELANTERN_ENGINE_DIR 指向用于测试的 Sunshine 程序目录。');
  await ensureEncryption();
  const profile = await prepareProfile({source, target: privateHost, port, storage, installed});
  await ensurePortsAvailable(port);
  if (!isMac && !installed) {
    const helperSource = path.join(__dirname, 'native', 'ShutdownHost.cs');
    const compiler = path.join(process.env.SystemRoot || 'C:\\Windows', 'Microsoft.NET', 'Framework64', 'v4.0.30319', 'csc.exe');
    try {
      await execFileAsync(compiler, ['/nologo', '/target:winexe', `/out:${profile.terminationHelper}`, helperSource],
        {windowsHide: true, timeout: 15000});
    } catch (error) {
      throw new Error('无法构建测试引擎的 Windows 退出辅助程序。', {cause: error});
    }
  }
  const engine = !isMac && installed
    ? await require('./lib/windows-service.cjs').launchServiceEngine({port})
    : launchEngine(profile, port);
  try {
    const {client, settings} = await waitForEngine({
      engine, profile, port, createClient: createSunshineClient, timeout: smoke ? 45000 : undefined
    });
    return {engine, client, settings, outputId: await client.getOutput()};
  } catch (error) {
    await engine.stop();
    throw error;
  }
}

async function loadPreferences() {
  const defaultLanguage = languageFromWindows(app.getPreferredSystemLanguages());
  preferences = {...defaultPreferences, language: defaultLanguage};
  try {
    preferences = validatePreferences(JSON.parse(await fs.readFile(preferencesFile, 'utf8')), defaultLanguage);
  } catch (error) {
    if (error.code !== 'ENOENT') console.error('Could not read application preferences:', error.message);
  }
  nativeTheme.themeSource = preferences.theme;
}

async function setPreferences(patch) {
  const updated = validatePreferences({...preferences, ...patch}, preferences.language);
  if (updated.launchAtLogin !== preferences.launchAtLogin && !installed) {
    throw new Error('测试版本的登录启动需要通过正式安装包配置。');
  }
  const temporaryFile = `${preferencesFile}.tmp`;
  await fs.writeFile(temporaryFile, JSON.stringify(updated, null, 2));
  if (updated.launchAtLogin !== preferences.launchAtLogin) {
    if (isMac) {
      app.setLoginItemSettings({openAtLogin: updated.launchAtLogin, openAsHidden: true});
    } else {
      const args = process.defaultApp ? [__dirname, '--tray'] : ['--tray'];
      app.setLoginItemSettings({openAtLogin: updated.launchAtLogin, path: process.execPath, args});
    }
  }
  await fs.rename(temporaryFile, preferencesFile);
  preferences = updated;
  nativeTheme.themeSource = preferences.theme;
  updateTrayMenu();
  publish();
  return state();
}

async function showWindow() {
  if (quitAllowed) return;
  if (isMac && !smoke) await app.dock?.show();
  if (!window) windowLoading = createWindow();
  const view = window;
  await windowLoading;
  if (!smoke && window === view && !view.isDestroyed() && !quitAllowed) {
    view.show();
    view.focus();
  }
}

function openDesktop() {
  void showWindow().catch(console.error);
}

async function openLogs() {
  const logDirectory = path.join(privateHost, 'logs');
  await fs.mkdir(logDirectory, {recursive: true});
  const failure = await shell.openPath(logDirectory);
  if (failure) throw new Error(failure);
}

async function pickCoverImage(current) {
  if (!isMac && process.platform !== 'win32') throw new Error('当前平台暂不支持选择封面图片。');
  const previous = typeof current === 'string' && path.isAbsolute(current) ? current : '';
  const options = {
    title: '选择封面图片',
    defaultPath: previous && existsSync(previous) ? previous : app.getPath('pictures'),
    properties: ['openFile'],
    filters: [
      {name: 'PNG 图片', extensions: ['png']},
      {name: '其他图片（自动转换为 PNG）', extensions: ['jpg', 'jpeg', 'bmp', 'gif']}
    ]
  };
  const parent = window && !window.isDestroyed() ? window : undefined;
  const {canceled, filePaths} = parent ? await dialog.showOpenDialog(parent, options) : await dialog.showOpenDialog(options);
  if (canceled || !filePaths.length) return null;
  return ensurePngCover({file: filePaths[0], coversDirectory: path.join(dataDir, 'covers'), convert: convertCoverImage});
}

async function refreshDisplay(force = false) {
  if (!force && (Date.now() < nextDisplayRefresh || !window?.isVisible())) return;
  nextDisplayRefresh = Date.now() + 8000;
  const result = await virtualDisplay.getStatus();
  if (JSON.stringify(result) === JSON.stringify(display)) return;
  display = result;
  publish();
}

async function refreshRemoteUnlock() {
  if (!isMac) return remoteUnlock;
  if (remoteUnlockProbe) return remoteUnlockProbe;
  remoteUnlockProbe = probeScreenSharing()
    .then(enabled => {
      const changed = remoteUnlock.enabled !== enabled;
      remoteUnlock = {available: true, enabled};
      if (changed) publish();
      return remoteUnlock;
    })
    .catch(() => remoteUnlock)
    .finally(() => {
      remoteUnlockProbe = null;
    });
  return remoteUnlockProbe;
}

function requestQuit() {
  if (!quitJob) quitJob = (async () => {
    try {
      await host.stop();
      await tailscale.teardown();
      await virtualDisplay.teardown();
      quitAllowed = true;
      clearInterval(timer);
      tray?.destroy();
      app.quit();
    } catch (error) {
      openDesktop();
      throw error;
    } finally {
      quitJob = null;
    }
  })();
  return quitJob;
}

function registerIpc() {
  const actions = {
    getState: async () => {await Promise.all([host.refresh(), refreshRemoteUnlock()]); return state();},
    start: async () => {await host.start(); await syncRemoteAccessToEngine(); await refreshDisplay(true); return state();},
    stop: async () => {await host.stop(); await refreshDisplay(true); return state();},
    restartHost: async () => {
      const {sessions} = await host.refresh();
      if (!Array.isArray(sessions) || sessions.length) {
        const key = Array.isArray(sessions) ? 'permissionRestartBusy' : 'permissionRestartCheck';
        throw new Error(translate(preferences.language, key));
      }
      await host.stop();
      await host.start();
      await syncRemoteAccessToEngine();
      await refreshDisplay(true);
      return state();
    },
    revealAppInFinder: async () => {
      const target = getMacAppBundlePath();
      if (target) shell.showItemInFolder(target);
      return true;
    },
    applyVirtualDisplay: async value => {await virtualDisplay.apply(value); await refreshDisplay(true); return state();},
    setRemoteAccessEnabled: async value => {await tailscale.setEnabled(Boolean(value)); await syncRemoteAccessToEngine(); return state();},
    loginRemoteAccess: async () => {await tailscale.login(); await syncRemoteAccessToEngine(); return state();},
    logoutRemoteAccess: async () => {await tailscale.logout(); await syncRemoteAccessToEngine(); return state();},
    copyText: async value => {
      if (typeof value !== 'string' || !value || value.length > 256) throw new Error('复制内容无效。');
      clipboard.writeText(value);
      return true;
    },
    saveSettings: async value => {
      if (!value || !['primary', 'virtual', undefined].includes(value.source)) throw new Error('串流来源无效。');
      const outputId = value.source === 'virtual'
        ? (await virtualDisplay.getStatus()).outputId
        : value.source === 'primary' ? '' : undefined;
      if (value.source === 'virtual' && !outputId) throw new Error('虚拟显示器当前不可用于串流。');
      await host.saveSettings(value, outputId);
      await syncRemoteAccessToEngine();
      await refreshDisplay(true);
      return state();
    },
    setPreferences: patch => {
      const job = preferencesWrite.then(() => setPreferences(patch));
      preferencesWrite = job.catch(() => {});
      return job;
    },
    approvePairing: async value => {await host.approvePairing(value); return state();},
    cancelPairing: async id => {await host.cancelPairing(id); return state();},
    unpair: async id => {await host.unpair(id); return state();},
    openPermissionSettings: async id => {
      if (isMac) await openPermissionSettings(id, url => shell.openExternal(url));
      return state();
    },
    requestPermission: async id => {
      if (!isMac) return state();
      if (host.getState().phase === 'running') {
        await host.requestPermission(id);
      } else {
        if (id === 'input') {
          try {
            systemPreferences.isTrustedAccessibilityClient(true);
          } catch {}
        }
        await openPermissionSettings(id, url => shell.openExternal(url));
        await host.refresh();
      }
      return state();
    },
    getApplications: host.getApplications,
    saveApplication: host.saveApplication,
    deleteApplication: host.deleteApplication,
    openLogs,
    pickCoverImage: async value => pickCoverImage(value)
  };
  for (const [name, action] of Object.entries(actions)) {
    ipcMain.handle(`side-lantern:${name}`, (event, input) => {
      if (event.sender !== window?.webContents || event.senderFrame?.parent ||
          event.senderFrame?.url !== pathToFileURL(rendererFile).href) {
        throw new Error('未授权的桌面请求。');
      }
      return action(input);
    });
  }
  ipcMain.on('side-lantern:startAppDrag', (event) => {
    if (event.sender !== window?.webContents || event.senderFrame?.parent ||
        event.senderFrame?.url !== pathToFileURL(rendererFile).href) {
      return;
    }
    const target = getMacAppBundlePath();
    if (target) {
      event.sender.startDrag({file: target, icon: getMacDragIcon()});
    }
  });
}

async function createWindow() {
  const view = new BrowserWindow({
    width: 1030, height: 775, minWidth: 650, minHeight: 540, show: false,
    ...(isMac ? {} : {icon: path.join(__dirname, 'assets', 'app.ico')}),
    title: 'SideLantern', autoHideMenuBar: true, backgroundColor: nativeTheme.shouldUseDarkColors ? '#1b211e' : '#f5f7f4',
    webPreferences: {preload: path.join(__dirname, 'preload.cjs'), sandbox: true, contextIsolation: true, nodeIntegration: false}
  });
  window = view;
  view.webContents.setWindowOpenHandler(() => ({action: 'deny'}));
  view.webContents.on('will-navigate', event => event.preventDefault());
  view.webContents.session.setPermissionRequestHandler((_contents, _permission, callback) => callback(false));
  view.webContents.session.setPermissionCheckHandler(() => false);
  view.on('focus', () => {
    if (isMac) {
      void Promise.all([host.refresh(), refreshRemoteUnlock()]).finally(publish);
    }
  });
  view.on('minimize', () => view.close());
  view.once('closed', () => {
    window = undefined;
    windowLoading = undefined;
    if (isMac && !quitAllowed && !smoke) app.dock?.hide();
  });
  try {
    await view.loadFile(rendererFile);
  } catch (error) {
    if (!view.isDestroyed()) view.destroy();
    throw error;
  }
}

function updateApplicationMenu() {
  if (!isMac) {
    Menu.setApplicationMenu(null);
    return;
  }
  Menu.setApplicationMenu(Menu.buildFromTemplate([
    {
      label: 'SideLantern',
      submenu: [
        {label: translate(preferences.language, 'trayOpen'), click: openDesktop},
        {type: 'separator'},
        {role: 'hide'},
        {role: 'hideOthers'},
        {role: 'unhide'},
        {type: 'separator'},
        {label: translate(preferences.language, 'trayExit'), accelerator: 'Command+Q', click: () => {void requestQuit().catch(console.error);}}
      ]
    },
    {role: 'editMenu'},
    {role: 'windowMenu'}
  ]));
}

function createTray() {
  const icon = nativeImage.createFromPath(path.join(__dirname, 'assets', isMac ? 'trayTemplate.png' : 'tray.png'));
  if (isMac) icon.setTemplateImage(true);
  tray = new Tray(icon);
  tray.setToolTip('SideLantern');
  tray.on('click', openDesktop);
  updateTrayMenu();
}

function updateTrayMenu() {
  updateApplicationMenu();
  if (!tray) return;
  tray.setContextMenu(Menu.buildFromTemplate([
    {label: translate(preferences.language, 'trayOpen'), click: openDesktop},
    {type: 'separator'},
    {label: translate(preferences.language, 'trayExit'), click: () => {void requestQuit().catch(console.error);}}
  ]));
}

async function migrateProfile() {
  const exportAt = process.argv.indexOf('--export-profile');
  const importAt = process.argv.indexOf('--import-profile');
  if (exportAt < 0 && importAt < 0) return false;
  if ((!isMac && process.platform !== 'win32') || (exportAt >= 0 && importAt >= 0)) {
    throw new Error('请选择一种有效的迁移操作。');
  }
  const backupStorage = isMac ? macosBackupStorage : windowsBackupStorage;
  if (exportAt >= 0) {
    const [source, backup] = process.argv.slice(exportAt + 1);
    if (!source || !backup) throw new Error('导出需要原 Sunshine 配置目录和备份文件路径。');
    console.log(JSON.stringify(await exportSunshineProfile({source, backup, storage: backupStorage})));
  } else {
    const backup = process.argv[importAt + 1];
    if (!backup) throw new Error('导入需要备份文件路径。');
    await fs.mkdir(privateHost, {recursive: true});
    await restoreSunshineProfile({backup, target: path.join(privateHost, 'config'), storage: backupStorage});
    console.log('迁移已完成。下次启动时将使用导入的主机身份和应用列表。');
  }
  return true;
}

function requestsMigration(args) {
  return args.includes('--export-profile') || args.includes('--import-profile');
}

async function boot() {
  await fs.mkdir(dataDir, {recursive: true});
  if (await migrateProfile()) {
    app.exit(0);
    return;
  }
  await loadPreferences();
  if (!smoke) await tailscale.load();
  updateApplicationMenu();
  registerIpc();
  if (!smoke) createTray();
  if (isMac && !smoke && process.argv.includes('--tray')) app.dock?.hide();
  if (smoke || !process.argv.includes('--tray')) await showWindow();
  if (smoke) {
    const ready = await window.webContents.executeJavaScript('Boolean(window.sideLantern && document.querySelector("[data-panel=host]"))');
    if (!ready) throw new Error('Electron renderer did not initialize.');
    await host.start();
    await syncRemoteAccessToEngine();
    const snapshot = await window.webContents.executeJavaScript('window.sideLantern.getState()');
    if (snapshot.phase !== 'running' || snapshot.error) throw new Error(snapshot.error ?? 'Private host did not enter running state.');
    const themed = await window.webContents.executeJavaScript('window.sideLantern.setPreferences({theme:"dark", language:"en"})');
    const saved = JSON.parse(await fs.readFile(preferencesFile, 'utf8'));
    if (themed.preferences.theme !== 'dark' || saved.theme !== 'dark' || nativeTheme.themeSource !== 'dark' ||
        themed.preferences.language !== 'en' || saved.language !== 'en') {
      throw new Error('Renderer theme or language preference did not persist.');
    }
    const localized = await window.webContents.executeJavaScript('document.documentElement.lang');
    if (localized !== 'en' || themed.phase !== 'running') {
      throw new Error('The running renderer did not apply the language change.');
    }
    const first = window;
    const contents = first.webContents;
    const closed = once(first, 'closed', {signal: AbortSignal.timeout(3000)});
    first.emit('minimize');
    await closed;
    if (!contents.isDestroyed() || BrowserWindow.getAllWindows().length || host.getState().phase !== 'running') {
      throw new Error('Minimizing did not release the renderer while keeping the host running.');
    }
    await showWindow();
    const restored = await window.webContents.executeJavaScript('window.sideLantern.getState()');
    if (restored.phase !== 'running' || restored.preferences.language !== 'en') {
      throw new Error('The reopened window did not recover the host state.');
    }
    if (!installed) {
      const success = await window.webContents.executeJavaScript(`(async () => {
        document.querySelector('[data-page="apps"]').click();
        if (document.querySelector('[data-panel="apps"]').hidden) return false;
        const api = window.sideLantern;
        const app = {index: -1, name: 'SideLantern smoke ${process.pid}', command: '', workingDirectory: '', imagePath: ''};
        await api.saveApplication(app);
        const created = (await api.getApplications()).find(item => item.name === app.name);
        await api.saveApplication({...created, name: app.name + ' edited'});
        const edited = (await api.getApplications()).find(item => item.name === app.name + ' edited');
        await api.deleteApplication(edited);
        return (await api.getApplications()).every(item => !item.name.startsWith(app.name));
      })()`);
      if (!success) throw new Error('Streaming app changes did not round-trip through the management API.');
    }
    console.log(`SideLantern smoke passed: renderer release and restore, theme, language, authenticated API, private host on port ${port}.`);
    if (!process.argv.includes('--smoke-hold')) await requestQuit();
    return;
  }
  void host.start().then(async () => {
    await syncRemoteAccessToEngine();
    await refreshDisplay(true);
  }).catch(error => console.error(error.message));
  timer = setInterval(() => {
    if (window?.isVisible()) {
      void host.refresh();
      void refreshDisplay();
      void refreshRemoteUnlock();
    }
  }, 2000);
  timer.unref();
}

if (!app.requestSingleInstanceLock()) {
  if (requestsMigration(process.argv)) {
    console.error('请先从托盘完全退出 SideLantern，再运行迁移。');
    app.exit(1);
  } else app.quit();
} else {
  app.on('second-instance', (_event, args) => {
    if (tray && !requestsMigration(args)) openDesktop();
  });
  app.on('activate', () => {
    if (!quitAllowed && !smoke) openDesktop();
  });
  app.on('window-all-closed', () => {}); // The tray owns the desktop lifetime.
  app.on('before-quit', event => {
    if (quitAllowed) return;
    event.preventDefault();
    void requestQuit().catch(console.error);
  });
  app.whenReady().then(boot).catch(async error => {
    console.error(error.stack);
    if (error.cause) console.error(error.cause.message);
    await tailscale.teardown().catch(console.error);
    await host.stop().catch(console.error);
    app.exit(1);
  });
}
