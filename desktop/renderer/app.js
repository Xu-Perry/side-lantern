'use strict';

const ui = document;
const api = window.sideLantern;
const { normalizeLanguage, translate } = window.sideLanternI18n;
const byId = (id) => ui.getElementById(id);
const panels = [...ui.querySelectorAll('[data-panel]')];
const navButtons = [...ui.querySelectorAll('[data-page]')];
const titles = { host: 'streamingHost', apps: 'streamingApps', stream: 'streamingSettings', display: 'virtualDisplay' };
const phaseLabels = {
  stopped: 'serviceStopped',
  starting: 'serviceStarting',
  running: 'serviceRunning',
  stopping: 'serviceStopping',
  error: 'serviceError'
};
const displayReasons = new Map([
  'displayProbeError',
  'displayDriverMissing',
  'sharedDisplayExtended',
  'sharedDisplayDriverDetected',
  'macVirtualDisplayPending',
  'macVirtualDisplayStartService',
  'macVirtualDisplayUnsupported',
  'macVirtualDisplayEnabled',
  'macVirtualDisplayReady'
].map((key) => [translate('zh-CN', key), key]));
const CORE_PERMISSION_IDS = ['screen_recording', 'input'];
const OPTIONAL_PERMISSION_IDS = ['local_network'];
const PERMISSION_GUIDE_DETAILS = {
  screen_recording: 'permissionGuideScreen',
  input: 'permissionGuideInput',
  local_network: 'permissionGuideNetwork',
  screen_sharing: 'permissionGuideScreenSharing'
};
const PERMISSION_LABELS = {
  screen_recording: 'permissionScreenRecording',
  input: 'permissionInput',
  system_audio: 'permissionSystemAudio',
  local_network: 'permissionLocalNetwork',
  screen_sharing: 'permissionScreenSharing',
  microphone: 'permissionMicrophone',
  notifications: 'permissionNotifications'
};
const PERMISSION_STATUS_LABELS = {
  granted: 'permissionGranted',
  restart_required: 'permissionRestartRequired',
  ready: 'remoteUnlockReady',
  not_enabled: 'remoteUnlockNotEnabled',
  denied: 'permissionDenied',
  not_determined: 'permissionNotDetermined',
  on_use: 'permissionNotVerified',
  unsupported: 'permissionNotRequired'
};
const listData = new WeakMap();
const pairDialog = byId('pair-dialog');
const preferencesDialog = byId('preferences-dialog');
const permissionGuideDialog = byId('permission-guide-dialog');
const confirmDialog = byId('confirm-dialog');
const applicationDialog = byId('stream-app-dialog');
const applicationFields = {
  name: byId('stream-app-name'),
  command: byId('stream-app-command'),
  workingDirectory: byId('stream-app-directory'),
  imagePath: byId('stream-app-image')
};
const fields = byId('stream-form').elements;

let state;
let busy = false;
let streamDirty = false;
let streamApplied = false;
let currentPairing;
let pairValidationFailed = false;
let confirmation;
let currentPage = 'host';
let language;
let permissionGuideInitialized = false;
let previousPermissionsReady = false;
let permissionFeedback;
const requestedPermissions = new Set();
let pendingLanguage;
let applications = null;
let applicationsLoading = false;
let applicationsError = '';
let editingApplication;

function t(key, values) {
  return translate(language, key, values);
}

function updateLanguage() {
  const selected = normalizeLanguage(pendingLanguage ?? state?.preferences?.language);
  if (language === selected) return;
  language = selected;
  ui.documentElement.lang = language;
  for (const item of ui.querySelectorAll('[data-i18n]')) item.textContent = t(item.dataset.i18n);
  for (const item of ui.querySelectorAll('[data-i18n-label]')) item.setAttribute('aria-label', t(item.dataset.i18nLabel));
}

function setText(id, text) {
  const target = byId(id);
  if (target.textContent !== text) target.textContent = text;
}

function setStatusMessage(id, message) {
  setText(id, message);
  byId(id).hidden = !message;
}

function showError(message) {
  setText('action-message', message);
  byId('action-notice').hidden = !message;
}

function errorText(error) {
  const message = error instanceof Error ? error.message : String(error);
  return message.replace(/^Error invoking remote method '[^']+': (?:Error: )?/, '');
}

function row(label, detail) {
  const item = ui.createElement('li');
  const text = ui.createElement('span');
  const name = ui.createElement('strong');
  item.className = 'item-row';
  text.className = 'item-name';
  name.textContent = label;
  text.append(name);
  if (detail) {
    const subtitle = ui.createElement('small');
    subtitle.textContent = detail;
    text.append(subtitle);
  }
  item.append(text);
  return item;
}

function itemButton(label, callback, { danger = false, disabled = false } = {}) {
  const button = ui.createElement('button');
  button.type = 'button';
  button.className = danger ? 'button destructive' : 'button';
  button.textContent = label;
  button.disabled = disabled;
  button.addEventListener('click', callback);
  return button;
}

function renderList(id, data, renderItem, variant) {
  const list = byId(id);
  const key = JSON.stringify([language, data, variant]);
  if (listData.get(list) !== key) {
    list.replaceChildren(...data.map(renderItem));
    listData.set(list, key);
  }
  list.hidden = data.length === 0;
}

function renderHost(snapshot) {
  const running = snapshot.phase === 'running';
  const activeSessions = Array.isArray(snapshot.sessions) ? snapshot.sessions : [];
  const devices = snapshot.devices ?? [];
  const liveDevices = new Set(activeSessions.map(({ deviceId }) => deviceId).filter(Boolean));
  const pairings = running ? (snapshot.pairings ?? []) : [];

  byId('host-phase').dataset.phase = snapshot.phase;
  setText('host-phase', t(activeSessions.length ? 'streaming' : phaseLabels[snapshot.phase] ?? 'statusUnknown'));
  setText('hostname', snapshot.hostname || 'SideLantern');
  setText('address-value', snapshot.address || '');
  byId('host-address').hidden = !snapshot.address;
  const remoteAddress = snapshot.remoteAccess?.displayAddress || '';
  setText('remote-address-value', remoteAddress);
  byId('host-remote-address').hidden = !remoteAddress;
  setStatusMessage('host-error', snapshot.error || '');

  const serviceButton = byId('service-toggle');
  serviceButton.disabled = busy || snapshot.phase === 'starting' || snapshot.phase === 'stopping';
  serviceButton.textContent = t(running ? 'stopService' : 'startService');

  const showLegacy = running && snapshot.legacyPairing === true;
  byId('legacy-pair').hidden = !showLegacy;
  byId('legacy-pair').disabled = busy;
  byId('pair-empty').hidden = pairings.length > 0;
  setText('pair-empty', t(!running ? 'startServiceToPair' : showLegacy ? 'legacyPairHelp' : 'startPairing'));

  renderList('pairings', pairings, (pairing) => {
    const displayName = pairing.name || t('moonlightDevice');
    const item = row(displayName, pairing.address);
    const actions = ui.createElement('div');
    actions.className = 'inline-controls';
    actions.append(
      itemButton(t('enterPin'), () => openPairing(pairing)),
      itemButton(t('cancelRequest'), () => run(() => api.cancelPairing(pairing.id)))
    );
    item.append(actions);
    return item;
  });

  byId('session-empty').hidden = activeSessions.length > 0;
  byId('session-count').hidden = activeSessions.length === 0;
  setText('session-count', String(liveDevices.size || activeSessions.length));
  setText('session-empty', t(!running ? 'serviceStopped'
    : snapshot.sessions === null ? 'noLiveSessionSupport' : 'waitingForMoonlight'));
  renderList('sessions', activeSessions, (session) => row(session.name || t('moonlightDevice'), session.source));

  byId('device-count').hidden = devices.length === 0;
  setText('device-count', String(devices.length));
  byId('device-empty').hidden = devices.length > 0;
  setText('device-empty', t(running ? 'noDevices' : 'startServiceToReadDevices'));
  byId('device-cache').hidden = running || devices.length === 0;
  renderList('devices', devices.map((device) => ({ ...device, live: liveDevices.has(device.id), running })), (device) => {
    const displayName = device.name || t('moonlightDevice');
    const status = t(device.live ? 'deviceStreaming' : device.enabled === false ? 'deviceDisabled' : 'devicePaired');
    const item = row(displayName, status);
    item.append(itemButton(t('unpair'), () => ask({
      title: 'unpairTitle',
      detail: 'unpairDetail',
      values: { device: device.name },
      label: 'unpair',
      command: () => api.unpair(device.id)
    }), { danger: true, disabled: !device.running }));
    return item;
  });
  byId('approve-pin').disabled = busy || !running;
  renderPermissions(snapshot);
  renderRemoteAccess(snapshot);
}

const REMOTE_ACCESS_PHASES = {
  stopped: 'remoteAccessStopped',
  starting: 'remoteAccessStarting',
  needs_login: 'remoteAccessNeedsLogin',
  needs_machine_auth: 'remoteAccessNeedsApproval',
  running: 'remoteAccessRunning',
  error: 'remoteAccessError'
};

function renderRemoteAccess(snapshot) {
  const card = byId('remote-access-card');
  if (!card) return;
  const ts = snapshot.remoteAccess;
  const visible = snapshot.platform === 'darwin' && ts?.available === true;
  card.hidden = !visible;
  if (!visible) return;

  const phase = ts.phase || 'stopped';
  const badge = byId('remote-access-status');
  badge.dataset.phase = phase === 'needs_login' || phase === 'needs_machine_auth' ? 'starting' : phase;
  setText('remote-access-status', t(REMOTE_ACCESS_PHASES[phase] ?? 'remoteAccessStopped'));

  let detailText = t('remoteAccessHelp');
  if (phase === 'needs_login') {
    detailText = t('remoteAccessNeedsLoginHelp');
  } else if (phase === 'needs_machine_auth') {
    detailText = t('remoteAccessNeedsApprovalHelp');
  } else if (phase === 'running' && (ts.displayAddress || ts.ip)) {
    const target = ts.dnsName ? `${ts.displayAddress || ts.ip} (${ts.dnsName})` : (ts.displayAddress || ts.ip);
    const modeKey = ts.connectionMode === 'direct'
      ? 'remoteAccessModeDirect'
      : ts.connectionMode === 'relay' ? 'remoteAccessModeRelay' : 'remoteAccessModeIdle';
    detailText = t(modeKey, { target });
  }
  setText('remote-access-detail', detailText);
  setStatusMessage('remote-access-error', ts.error || '');

  const enabled = ts.enabled === true;
  const toggleButton = byId('remote-access-toggle');
  toggleButton.disabled = busy;
  toggleButton.textContent = t(enabled ? 'remoteAccessDisable' : 'remoteAccessEnable');
  toggleButton.className = enabled ? 'button' : 'button primary';

  const loginButton = byId('remote-access-login');
  loginButton.hidden = !enabled || (phase !== 'needs_login' && phase !== 'needs_machine_auth');
  loginButton.disabled = busy;

  const copyButton = byId('remote-access-copy');
  copyButton.hidden = !(phase === 'running' && (ts.displayAddress || ts.ip));
  copyButton.disabled = busy;

  const logoutButton = byId('remote-access-logout');
  logoutButton.hidden = !(enabled && (phase === 'running' || phase === 'needs_machine_auth'));
  logoutButton.disabled = busy;
}

function permissionBadgeTone(status) {
  if (status === 'granted' || status === 'restart_required' || status === 'ready') return 'ok';
  if (status === 'denied' || status === 'not_determined') return 'warn';
  return 'muted';
}

function buildPermissionStepItem(permission, snapshot, { optional = false } = {}) {
  const item = ui.createElement('li');
  item.className = 'permission-step-card';
  item.dataset.status = permission.status || 'unknown';

  const body = ui.createElement('div');
  body.className = 'permission-step-body';

  const header = ui.createElement('div');
  header.className = 'permission-step-header';

  const name = ui.createElement('strong');
  name.textContent = t(PERMISSION_LABELS[permission.id] ?? permission.id);
  header.append(name);

  const badge = ui.createElement('span');
  badge.className = 'permission-badge';
  badge.dataset.tone = permissionBadgeTone(permission.status);
  badge.textContent = t(PERMISSION_STATUS_LABELS[permission.status] ?? 'permissionNotVerified');
  header.append(badge);

  body.append(header);

  const detailKey = PERMISSION_GUIDE_DETAILS[permission.id];
  if (detailKey) {
    const detail = ui.createElement('small');
    detail.textContent = t(detailKey);
    body.append(detail);
  }

  item.append(body);

  const resolved = permission.status === 'granted' || permission.status === 'restart_required' || permission.status === 'ready' || permission.status === 'unsupported';
  if (!resolved && permission.requestable !== false) {
    const useSettingsDirectly = optional || requestedPermissions.has(permission.id) || snapshot.phase !== 'running';
    const button = itemButton(
      t(useSettingsDirectly ? 'openSettings' : 'permissionGrantNow'),
      () => triggerPermissionAction(permission.id, { openSettingsOnly: useSettingsDirectly }),
      { disabled: busy }
    );
    if (!optional) button.className = 'button primary';
    item.append(button);
  }
  return item;
}

function renderPermissionGuideDialog(snapshot, corePermissions, optionalPermissions) {
  if (!permissionGuideDialog) return;
  const needsRestart = corePermissions.some((item) => item.status === 'restart_required');
  const allGranted = corePermissions.every((item) => item.status === 'granted');
  const allCoreAuthorized = corePermissions.every((item) => item.status === 'granted' || item.status === 'restart_required');

  renderList('permission-guide-list', corePermissions, (permission) =>
    buildPermissionStepItem(permission, snapshot),
    [busy, snapshot.phase, [...requestedPermissions]]
  );

  const optionalBox = byId('permission-guide-optional');
  if (optionalBox) optionalBox.hidden = optionalPermissions.length === 0;
  renderList('permission-guide-optional-list', optionalPermissions, (permission) =>
    buildPermissionStepItem(permission, snapshot, { optional: true }),
    [busy, snapshot.phase]
  );

  setStatusMessage('permission-feedback', permissionFeedback
    ? (typeof permissionFeedback === 'string' ? permissionFeedback : t(permissionFeedback.key, permissionFeedback.values?.()))
    : '');
  setStatusMessage('permission-app-path', snapshot.macAppPath ?? '');

  const restartNote = byId('permission-guide-restart-note');
  if (restartNote) {
    restartNote.hidden = !(needsRestart && snapshot.phase === 'running');
    setText('permission-guide-restart-note', t(allCoreAuthorized ? 'permissionGuideRestartNote' : 'permissionRestartRequired'));
  }

  const restartBtn = byId('restart-engine-permissions');
  if (restartBtn) {
    restartBtn.hidden = !(needsRestart && snapshot.phase === 'running');
    restartBtn.disabled = busy;
  }

  const revealBtn = byId('reveal-app-finder');
  if (revealBtn) revealBtn.disabled = busy;

  const closeBtn = byId('permission-guide-close');
  if (closeBtn) {
    closeBtn.disabled = busy;
    closeBtn.textContent = t(allGranted ? 'permissionGuideFinish' : 'permissionGuideLater');
    closeBtn.className = allGranted ? 'button primary' : 'button';
  }
}

function renderPermissions(snapshot) {
  const card = byId('permissions-card');
  if (!card) return;
  const raw = snapshot.platform === 'darwin' && Array.isArray(snapshot.permissions) ? snapshot.permissions : [];
  const byIdMap = new Map(raw.map((item) => [item.id, item]));
  const corePermissions = CORE_PERMISSION_IDS
    .map((id) => byIdMap.get(id))
    .filter(Boolean);
  const optionalPermissions = OPTIONAL_PERMISSION_IDS
    .map((id) => byIdMap.get(id))
    .filter((item) => item && item.status !== 'unsupported');
  const guideOptionalPermissions = snapshot.remoteUnlock?.available === true
    ? [
        ...optionalPermissions,
        {
          id: 'screen_sharing',
          status: snapshot.remoteUnlock.enabled ? 'ready' : 'not_enabled',
          required: false,
          verifiable: true,
          requestable: true
        }
      ]
    : optionalPermissions;

  card.hidden = corePermissions.length === 0;
  if (corePermissions.length === 0) return;

  const missingCount = corePermissions.filter((item) => item.status !== 'granted').length;
  const needsRestart = corePermissions.some((item) => item.status === 'restart_required');
  const allReady = missingCount === 0 && !needsRestart;

  if (!permissionGuideInitialized && snapshot.preferences) {
    permissionGuideInitialized = true;
    const saved = snapshot.preferences.permissionGuide;
    if (!saved?.complete) {
      if (!allReady) {
        permissionFeedback = undefined;
        permissionGuideDialog?.showModal();
      } else {
        void markPermissionGuideComplete();
      }
    }
  } else if (permissionGuideDialog?.open && !previousPermissionsReady && allReady) {
    permissionGuideDialog.close();
  }
  previousPermissionsReady = allReady;

  renderPermissionGuideDialog(snapshot, corePermissions, guideOptionalPermissions);

  if (allReady) card.dataset.ready = 'true';
  else delete card.dataset.ready;

  byId('permission-missing-count').hidden = missingCount === 0;
  setText('permission-missing-count', String(missingCount));

  const readySummary = byId('permission-ready-summary');
  if (readySummary) readySummary.hidden = !allReady;

  const note = byId('permissions-note');
  if (note) note.hidden = allReady;

  const cardRestart = byId('permission-card-restart');
  if (cardRestart) {
    cardRestart.hidden = !(needsRestart && snapshot.phase === 'running');
    cardRestart.disabled = busy;
  }

  const openGuideBtn = byId('permission-guide-open');
  if (openGuideBtn) {
    openGuideBtn.disabled = busy;
    openGuideBtn.textContent = t(allReady ? 'permissionManage' : 'permissionGuideOpen');
    openGuideBtn.className = !allReady && !(needsRestart && snapshot.phase === 'running') ? 'button primary' : 'button';
  }

  const visibleListItems = allReady ? [] : [...corePermissions, ...optionalPermissions];
  renderList('permissions-list', visibleListItems, (permission) => {
    const label = t(PERMISSION_LABELS[permission.id] ?? permission.id);
    const statusLabel = t(PERMISSION_STATUS_LABELS[permission.status] ?? 'statusUnknown');
    const item = row(label, statusLabel);
    if (permission.status === 'restart_required') {
      if (snapshot.phase === 'running') item.append(itemButton(t('restartEngineToApply'), restartPermissionEngine, { disabled: busy }));
    } else if (permission.status !== 'granted' && permission.requestable !== false) {
      const isOptional = OPTIONAL_PERMISSION_IDS.includes(permission.id);
      const useSettingsDirectly = isOptional || requestedPermissions.has(permission.id) || snapshot.phase !== 'running';
      item.append(itemButton(
        t(useSettingsDirectly ? 'openSettings' : 'permissionGrantNow'),
        () => triggerPermissionAction(permission.id, { openSettingsOnly: useSettingsDirectly }),
        { disabled: busy }
      ));
    }
    return item;
  }, [busy, snapshot.phase, [...requestedPermissions]]);
}

function renderStream(snapshot) {
  const active = snapshot.phase === 'running';
  const isMac = snapshot.platform === 'darwin';
  for (const option of Array.from(fields.encoder?.options ?? [])) {
    if (option.value === 'videotoolbox') option.hidden = !isMac;
    if (['nvenc', 'quicksync', 'amdvce'].includes(option.value)) option.hidden = isMac;
  }
  const source = byId('source');
  const virtual = snapshot.display?.outputId;
  const configured = snapshot.outputId && snapshot.outputId.toLowerCase() !== virtual?.toLowerCase();
  const idle = Array.isArray(snapshot.sessions) && snapshot.sessions.length === 0;
  byId('source-virtual').hidden = !virtual;
  byId('source-configured').hidden = !configured;
  source.disabled = !idle || busy || !active || (!virtual && !configured);
  setText('source-note', t(idle ? 'sourceNextConnection' : 'sourceAfterStream'));
  byId('stream-fields').disabled = !active || busy || !snapshot.settings;
  byId('save-settings').disabled = !active || busy || !streamDirty;
  if (!streamDirty && snapshot.settings) {
    for (const name of ['encoder', 'maxBitrateMbps', 'hevc', 'av1']) {
      fields[name].value = snapshot.settings[name];
    }
    fields.audio.checked = snapshot.settings.audio;
    source.value = configured ? 'configured' : snapshot.outputId ? 'virtual' : 'primary';
  }
  setText('stream-feedback', t(!active ? 'startServiceForSettings' : streamDirty ? 'settingsDirty'
    : streamApplied ? 'settingsApplied' : 'settingsApplyOnSave'));
}

function renderApplications() {
  const running = state?.phase === 'running';
  const items = running ? applications ?? [] : [];
  const canEdit = running && !busy && !applicationsLoading && !applicationsError && applications !== null;
  byId('refresh-apps').disabled = !running || busy || applicationsLoading;
  byId('add-stream-app').disabled = !canEdit;
  byId('save-stream-app').disabled = !running || busy;
  if (editingApplication) setText('stream-app-heading', t(editingApplication.index === -1 ? 'addStreamApp' : 'editStreamApp'));
  const status = !running ? t('startServiceToReadApps') : applicationsLoading ? t('loadingApps')
    : applicationsError || (applications === null ? t('loadingApps') : items.length ? '' : t('noStreamApps'));
  setStatusMessage('app-list-status', status);
  renderList('stream-app-list', items.map(app => ({...app, canEdit})), (app) => {
    const item = row(app.name, app.command || t('noLaunchCommand'));
    const actions = ui.createElement('div');
    actions.className = 'inline-controls';
    actions.append(
      itemButton(t('editApp'), () => openApplication(app), {disabled: !app.canEdit}),
      itemButton(t('deleteApp'), () => ask({
        title: 'deleteStreamAppTitle',
        detail: 'deleteStreamAppDetail',
        values: {app: app.name},
        label: 'deleteApp',
        command: async () => {
          if (await run(() => api.deleteApplication({index: app.index, revision: app.revision}))) {
            await refreshApplications();
          }
        }
      }), {danger: true, disabled: !app.canEdit})
    );
    item.append(actions);
    return item;
  });
}

async function refreshApplications() {
  if (state?.phase !== 'running' || applicationsLoading) return;
  applicationsLoading = true;
  applicationsError = '';
  renderApplications();
  try {
    applications = await api.getApplications();
  } catch (error) {
    applicationsError = errorText(error);
  } finally {
    applicationsLoading = false;
    renderApplications();
  }
}

function openApplication(app = {index: -1}) {
  if (state?.phase !== 'running' || busy) return;
  editingApplication = {index: app.index, revision: app.revision};
  for (const [name, field] of Object.entries(applicationFields)) field.value = app[name] ?? '';
  setStatusMessage('stream-app-feedback', '');
  renderApplications();
  applicationDialog.showModal();
  applicationFields.name.focus();
}

function modeKey(mode) {
  return `${mode.width}x${mode.height}@${mode.refreshRate}`;
}

function parseModeKey(value) {
  const match = /^(\d+)x(\d+)@(\d+)$/.exec(String(value ?? ''));
  if (!match) return null;
  return { width: Number(match[1]), height: Number(match[2]), refreshRate: Number(match[3]) };
}

function renderDisplay(snapshot) {
  const display = snapshot.display;
  setText('display-title', t(display?.enabled ? 'displayExtended'
    : display?.detected ? 'displayDriverDetected' : 'displayUnavailable'));
  const reason = display?.reason;
  const translatedReason = displayReasons.get(reason);
  setText('display-reason', translatedReason ? t(translatedReason) : reason || t('displayWaiting'));
  const mode = display?.outputs?.[0]?.mode;
  setStatusMessage('display-mode', mode ? `${mode.width} × ${mode.height} · ${mode.refreshRate} Hz` : '');

  const controls = byId('display-controls');
  if (!controls) return;
  const controllable = display?.controllable === true && snapshot.phase === 'running';
  controls.hidden = !controllable;
  const toggleButton = byId('display-toggle');
  if (toggleButton) {
    toggleButton.textContent = t(display?.enabled ? 'disableVirtualDisplay' : 'enableVirtualDisplay');
    toggleButton.disabled = busy || !controllable;
  }

  const modes = Array.isArray(display?.modes) ? display.modes : [];
  const modeRow = byId('display-mode-row');
  const select = byId('display-mode-select');
  const applyButton = byId('display-mode-apply');
  const showModes = controllable && display?.enabled === true && modes.length > 0;
  if (modeRow) modeRow.hidden = !showModes;
  if (applyButton) applyButton.disabled = busy || !showModes;
  if (select) {
    select.disabled = busy || !showModes;
    if (showModes) {
      const optionsKey = JSON.stringify(modes);
      if (listData.get(select) !== optionsKey) {
        select.replaceChildren(...modes.map((item) => {
          const option = ui.createElement('option');
          option.value = modeKey(item);
          option.textContent = `${item.width} × ${item.height} · ${item.refreshRate} Hz`;
          return option;
        }));
        listData.set(select, optionsKey);
      }
      if (mode) {
        const currentKey = modeKey(mode);
        if (modes.some((item) => modeKey(item) === currentKey)) {
          select.value = currentKey;
        }
      }
    }
  }
}

function renderPreferences(snapshot) {
  const preferences = snapshot.preferences;
  if (preferences) {
    const theme = preferences.theme || 'system';
    ui.documentElement.dataset.theme = theme;
    byId('theme').value = theme;
    byId('language').value = language;
    byId('launch-login').checked = preferences.launchAtLogin === true;
  }
  byId('theme').disabled = busy || !preferences;
  byId('language').disabled = busy || !preferences;
  byId('launch-login').disabled = busy || !preferences;
  const launchLabel = byId('launch-login-label');
  const launchKey = snapshot.platform === 'darwin' ? 'launchAtLoginMac' : 'launchAtLogin';
  if (launchLabel) {
    launchLabel.dataset.i18n = launchKey;
    launchLabel.textContent = t(launchKey);
  }
  setText('version', snapshot.version || t('versionUnknown'));
}

function render() {
  updateLanguage();
  setText('breadcrumb', t(titles[currentPage]));
  byId('refresh').disabled = busy;
  if (!state) return;
  renderHost(state);
  renderApplications();
  renderStream(state);
  renderDisplay(state);
  renderPreferences(state);
  renderPairing();
  renderConfirmation();
}

function receiveState(next) {
  if (!next) return;
  const phaseChanged = state?.phase !== next.phase;
  state = next;
  if (phaseChanged) {
    applications = null;
    applicationsError = '';
  }
  render();
  if (phaseChanged && currentPage === 'apps') void refreshApplications();
}

async function run(command, report = showError) {
  if (busy || !api) return false;
  busy = true;
  showError('');
  report('');
  render();
  try {
    receiveState(await command());
    return true;
  } catch (error) {
    report(errorText(error));
    return false;
  } finally {
    busy = false;
    render();
  }
}

function renderConfirmation() {
  if (!confirmation) return;
  const { title, detail, values, label } = confirmation;
  setText('confirm-heading', t(title));
  setText('confirm-detail', t(detail, values?.device === '' ? { device: t('moonlightDevice') } : values));
  setText('confirm-action', t(label));
}

function ask(action) {
  if (busy) return;
  confirmation = action;
  renderConfirmation();
  confirmDialog.showModal();
}

function renderPairing() {
  if (!currentPairing) return;
  const { address } = currentPairing;
  setText('pair-detail', t(address ? 'remotePairDetail' : 'localPairDetail', { address }));
  if (pairValidationFailed) setStatusMessage('pair-feedback', t('invalidPairing'));
}

function openPairing(pairing) {
  if (busy || state?.phase !== 'running') return;
  currentPairing = pairing;
  byId('pair-name').value = pairing.name || 'Moonlight';
  byId('pair-pin').value = '';
  pairValidationFailed = false;
  setStatusMessage('pair-feedback', '');
  renderPairing();
  pairDialog.showModal();
  byId('pair-pin').focus();
}

for (const button of navButtons) {
  button.addEventListener('click', () => {
    currentPage = button.dataset.page;
    for (const other of navButtons) other.removeAttribute('aria-current');
    button.setAttribute('aria-current', 'page');
    for (const panel of panels) panel.hidden = panel.dataset.panel !== currentPage;
    setText('breadcrumb', t(titles[currentPage]));
    if (currentPage === 'apps') void refreshApplications();
  });
}

for (const button of ui.querySelectorAll('[data-close]')) {
  button.addEventListener('click', () => button.closest('dialog').close());
}

byId('confirm-action').addEventListener('click', () => {
  const command = confirmation?.command;
  confirmDialog.close();
  if (command) void command();
});
confirmDialog.addEventListener('close', () => { confirmation = undefined; });

byId('refresh').addEventListener('click', () => run(() => api.getState()));
byId('dismiss-notice').addEventListener('click', () => showError(''));
byId('refresh-apps').addEventListener('click', refreshApplications);
byId('add-stream-app').addEventListener('click', () => openApplication());
byId('stream-app-image-browse').addEventListener('click', async () => {
  if (!api || busy) return;
  const button = byId('stream-app-image-browse');
  button.disabled = true;
  try {
    const chosen = await api.pickCoverImage(applicationFields.imagePath.value);
    if (chosen) {
      applicationFields.imagePath.value = chosen;
      setStatusMessage('stream-app-feedback', '');
    }
  } catch (error) {
    setStatusMessage('stream-app-feedback', errorText(error));
  } finally {
    button.disabled = false;
  }
});
applicationDialog.addEventListener('close', () => { editingApplication = undefined; });
byId('stream-app-form').addEventListener('submit', async (event) => {
  event.preventDefault();
  if (!editingApplication || state?.phase !== 'running') return;
  const changes = {...editingApplication};
  for (const [name, field] of Object.entries(applicationFields)) changes[name] = field.value;
  if (await run(() => api.saveApplication(changes), message => setStatusMessage('stream-app-feedback', message))) {
    if (applicationDialog.open) applicationDialog.close();
    await refreshApplications();
  }
});

byId('service-toggle').addEventListener('click', () => {
  if (!state || busy) return;
  if (state.phase !== 'running') {
    void run(() => api.start());
    return;
  }
  ask({
    title: 'stopServiceTitle',
    detail: 'stopServiceDetail',
    label: 'stopService',
    command: () => run(() => api.stop())
  });
});

byId('legacy-pair').addEventListener('click', () => openPairing({ id: null }));
pairDialog.addEventListener('close', () => {
  currentPairing = undefined;
  pairValidationFailed = false;
  byId('pair-pin').value = '';
});
byId('pin-form').addEventListener('submit', async (event) => {
  event.preventDefault();
  if (!currentPairing) return;
  const name = byId('pair-name').value.trim();
  const pin = byId('pair-pin').value;
  if (!name || !/^[0-9]{4}$/.test(pin)) {
    pairValidationFailed = true;
    renderPairing();
    return;
  }
  pairValidationFailed = false;
  const success = await run(() => api.approvePairing({
    id: currentPairing.id,
    pin,
    name
  }), (message) => setStatusMessage('pair-feedback', message));
  if (success && pairDialog.open) pairDialog.close();
});

byId('stream-form').addEventListener('input', () => {
  streamDirty = true;
  streamApplied = false;
  renderStream(state);
});
byId('stream-form').addEventListener('submit', (event) => {
  event.preventDefault();
  const changes = {
    encoder: fields.encoder.value,
    maxBitrateMbps: Number(fields.maxBitrateMbps.value),
    hevc: fields.hevc.value,
    av1: fields.av1.value,
    audio: fields.audio.checked
  };
  const selected = byId('source');
  if (!selected.disabled && selected.value === 'primary' && state.outputId) changes.source = 'primary';
  if (!selected.disabled && selected.value === 'virtual' &&
      state.display?.outputId?.toLowerCase() !== state.outputId?.toLowerCase()) changes.source = 'virtual';
  const apply = async () => {
    if (await run(() => api.saveSettings(changes))) {
      streamDirty = false;
      streamApplied = true;
      render();
    }
  };
  if (state?.sessions === null || state?.sessions?.length) {
    ask({
      title: 'applySettingsTitle',
      detail: 'applySettingsDetail',
      label: 'saveAndApply',
      command: apply
    });
  } else {
    void apply();
  }
});

byId('open-preferences').addEventListener('click', () => {
  setStatusMessage('preferences-feedback', '');
  preferencesDialog.showModal();
});
async function updatePreferences() {
  if (busy || !state?.preferences) return;
  const changes = {
    theme: byId('theme').value,
    launchAtLogin: byId('launch-login').checked,
    language: byId('language').value
  };
  pendingLanguage = changes.language;
  try {
    return await run(() => api.setPreferences(changes), (message) => setStatusMessage('preferences-feedback', message));
  } finally {
    pendingLanguage = undefined;
    render();
  }
}
byId('theme').addEventListener('change', updatePreferences);
byId('language').addEventListener('change', updatePreferences);
byId('launch-login').addEventListener('change', updatePreferences);
byId('open-logs').addEventListener('click', () => {
  run(() => api.openLogs(), (message) => setStatusMessage('preferences-feedback', message));
});

byId('display-toggle')?.addEventListener('click', () => {
  if (!state || busy || state.display?.controllable !== true) return;
  const nextEnabled = state.display?.enabled !== true;
  const apply = () => run(() => api.applyVirtualDisplay({ enabled: nextEnabled }));
  if (!nextEnabled && state.sessions?.length) {
    ask({
      title: 'disableDisplayTitle',
      detail: 'disableDisplayDetail',
      label: 'disableVirtualDisplay',
      command: apply
    });
  } else {
    void apply();
  }
});

byId('display-mode-apply')?.addEventListener('click', () => {
  if (!state || busy || state.display?.controllable !== true) return;
  const parsed = parseModeKey(byId('display-mode-select')?.value);
  if (!parsed) return;
  void run(() => api.applyVirtualDisplay({ enabled: true, ...parsed }));
});

byId('remote-access-toggle')?.addEventListener('click', () => {
  if (!state || busy || state.remoteAccess?.available !== true) return;
  const nextEnabled = state.remoteAccess.enabled !== true;
  void run(() => api.setRemoteAccessEnabled(nextEnabled));
});

byId('remote-access-login')?.addEventListener('click', () => {
  if (!state || busy) return;
  void run(() => api.loginRemoteAccess());
});

byId('remote-access-copy')?.addEventListener('click', () => {
  const target = state?.remoteAccess?.displayAddress || state?.remoteAccess?.ip;
  if (!target || busy || !api?.copyText) return;
  void run(async () => {
    await api.copyText(target);
    showError(t('remoteAccessCopied'));
    return state;
  });
});

byId('remote-access-logout')?.addEventListener('click', () => {
  if (!state || busy) return;
  ask({
    title: 'remoteAccessLogoutTitle',
    detail: 'remoteAccessLogoutDetail',
    label: 'remoteAccessSignOut',
    command: () => run(() => api.logoutRemoteAccess())
  });
});

function reportPermissionFeedback(key, values) {
  return message => { permissionFeedback = message ? {key, values} : undefined; };
}

function openMacSettings(id) {
  if (id === 'screen_sharing') {
    return run(() => api.openPermissionSettings(id), reportPermissionFeedback('permissionSharingManualPath'));
  }
  const pane = id === 'system_audio' ? 'screen_recording' : id;
  return run(() => api.openPermissionSettings(id), reportPermissionFeedback('permissionManualPath',
    () => ({permission: t(PERMISSION_LABELS[pane])})));
}

function triggerPermissionAction(id, { openSettingsOnly = false } = {}) {
  if (openSettingsOnly || state?.phase !== 'running') {
    return openMacSettings(id);
  }
  requestedPermissions.add(id);
  return run(() => api.requestPermission(id), reportPermissionFeedback('permissionRequestFailed'));
}

function restartPermissionEngine() {
  if (!busy && api?.restartHost) {
    const report = permissionGuideDialog?.open
      ? (message) => { permissionFeedback = message || undefined; }
      : showError;
    void run(() => api.restartHost(), report);
  }
}

async function markPermissionGuideComplete() {
  if (!api?.setPreferences || state?.preferences?.permissionGuide?.complete) return;
  try {
    receiveState(await api.setPreferences({ permissionGuide: { step: 4, complete: true } }));
  } catch {
    // Non-blocking persistence; closing the guide should never freeze the UI.
  }
}

byId('permission-guide-open')?.addEventListener('click', () => {
  if (busy || !permissionGuideDialog) return;
  permissionFeedback = undefined;
  render();
  permissionGuideDialog.showModal();
});

byId('permission-guide-close')?.addEventListener('click', () => {
  permissionGuideDialog?.close();
});

permissionGuideDialog?.addEventListener('close', () => {
  void markPermissionGuideComplete();
});

byId('permission-card-restart')?.addEventListener('click', restartPermissionEngine);

byId('permission-drag-tile')?.addEventListener('dragstart', (event) => {
  event.preventDefault();
  api?.startAppDrag?.();
});

byId('reveal-app-finder')?.addEventListener('click', () => {
  if (busy || !api?.revealAppInFinder) return;
  void api.revealAppInFinder();
});

byId('restart-engine-permissions')?.addEventListener('click', restartPermissionEngine);

if (api) {
  const unsubscribe = api.onState(receiveState);
  window.addEventListener('pagehide', () => unsubscribe(), { once: true });
  void run(() => api.getState());
} else {
  render();
  setText('host-phase', t('connectionFailed'));
  showError(t('desktopProcessError'));
}
