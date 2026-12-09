function languageFromWindows(preferredLanguages) {
  for (const language of preferredLanguages) {
    const prefix = language.toLowerCase().split(/[-_]/)[0];
    if (prefix === 'zh') return 'zh-CN';
    if (prefix === 'en') return 'en';
  }
  return 'en';
}

function validatePreferences(value, defaultLanguage) {
  const language = value?.language ?? defaultLanguage;
  if (!value || !['system', 'light', 'dark'].includes(value.theme) ||
      typeof value.launchAtLogin !== 'boolean' || !['zh-CN', 'en'].includes(language)) {
    throw new Error('无效的应用设置。');
  }
  const result = {theme: value.theme, launchAtLogin: value.launchAtLogin, language};
  if (value.permissionGuide !== undefined) {
    const guide = value.permissionGuide;
    if (!guide || !Number.isInteger(guide.step) || guide.step < 0 || guide.step > 4 ||
        typeof guide.complete !== 'boolean' || (guide.complete && guide.step !== 4)) {
      throw new Error('无效的应用设置。');
    }
    result.permissionGuide = {step: guide.step, complete: guide.complete};
  }
  return result;
}

module.exports = {languageFromSystem: languageFromWindows, languageFromWindows, validatePreferences};
