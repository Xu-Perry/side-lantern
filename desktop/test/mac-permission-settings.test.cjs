const assert = require('node:assert/strict');
const test = require('node:test');

test('opens only known permission panes with a fallback to Privacy & Security', async () => {
  const {openPermissionSettings} = require('../lib/mac-permission-settings.cjs');
  const urls = [];
  await openPermissionSettings('local_network', async url => {
    urls.push(url);
    if (urls.length === 1) throw new Error('Unavailable pane');
  });
  assert.match(urls[0], /\?Privacy_LocalNetwork$/);
  assert.match(urls[1], /PrivacySecurity\.extension$/);
  await assert.rejects(openPermissionSettings('__proto__', () => assert.fail('Unexpected URL')));
});

test('opens the macOS Sharing settings pane for screen_sharing with a legacy fallback', async () => {
  const {openPermissionSettings} = require('../lib/mac-permission-settings.cjs');
  const urls = [];
  await openPermissionSettings('screen_sharing', async url => {
    urls.push(url);
    if (urls.length === 1) throw new Error('Unavailable extension');
  });
  assert.equal(urls[0], 'x-apple.systempreferences:com.apple.Sharing-Settings.extension');
  assert.equal(urls[1], 'x-apple.systempreferences:com.apple.preferences.sharing');
});
