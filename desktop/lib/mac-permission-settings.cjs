const PRIVACY_FALLBACK = 'x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension';
const SHARING_FALLBACK = 'x-apple.systempreferences:com.apple.preferences.sharing';

const PANES = {
  screen_recording: {
    url: 'x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture',
    fallback: PRIVACY_FALLBACK
  },
  system_audio: {
    url: 'x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture',
    fallback: PRIVACY_FALLBACK
  },
  input: {
    url: 'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility',
    fallback: PRIVACY_FALLBACK
  },
  local_network: {
    url: 'x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork',
    fallback: PRIVACY_FALLBACK
  },
  microphone: {
    url: 'x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone',
    fallback: PRIVACY_FALLBACK
  },
  screen_sharing: {
    url: 'x-apple.systempreferences:com.apple.Sharing-Settings.extension',
    fallback: SHARING_FALLBACK
  }
};

async function openPermissionSettings(id, openExternal) {
  if (typeof id !== 'string' || !Object.hasOwn(PANES, id)) throw new TypeError('Invalid permission ID');
  const {url, fallback} = PANES[id];
  try {
    await openExternal(url);
  } catch {
    await openExternal(fallback);
  }
}

module.exports = {openPermissionSettings};
