const { contextBridge, ipcRenderer } = require('electron');

const invoke = (action, input) => ipcRenderer.invoke(`side-lantern:${action}`, input);

contextBridge.exposeInMainWorld('sideLantern', {
  getState: () => invoke('getState'),
  start: () => invoke('start'),
  stop: () => invoke('stop'),
  restartHost: () => invoke('restartHost'),
  revealAppInFinder: () => invoke('revealAppInFinder'),
  startAppDrag: () => ipcRenderer.send('side-lantern:startAppDrag'),
  saveSettings: value => invoke('saveSettings', value),
  applyVirtualDisplay: value => invoke('applyVirtualDisplay', value),
  setRemoteAccessEnabled: value => invoke('setRemoteAccessEnabled', value),
  loginRemoteAccess: () => invoke('loginRemoteAccess'),
  logoutRemoteAccess: () => invoke('logoutRemoteAccess'),
  copyText: value => invoke('copyText', value),
  setPreferences: value => invoke('setPreferences', value),
  approvePairing: value => invoke('approvePairing', value),
  cancelPairing: id => invoke('cancelPairing', id),
  unpair: id => invoke('unpair', id),
  requestPermission: id => invoke('requestPermission', id),
  openPermissionSettings: id => invoke('openPermissionSettings', id),
  getApplications: () => invoke('getApplications'),
  saveApplication: input => invoke('saveApplication', input),
  deleteApplication: input => invoke('deleteApplication', input),
  openLogs: () => invoke('openLogs'),
  pickCoverImage: current => invoke('pickCoverImage', current),
  onState(callback) {
    const listener = (_event, state) => callback(state);
    ipcRenderer.on('side-lantern:state', listener);
    return () => ipcRenderer.removeListener('side-lantern:state', listener);
  }
});
