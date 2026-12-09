const { execFile } = require('node:child_process');
const { createCipheriv, createDecipheriv, randomBytes } = require('node:crypto');
const os = require('node:os');
const { promisify } = require('node:util');

const execFileAsync = promisify(execFile);

const MAGIC = Buffer.from('SLMB1', 'ascii');
const AAD = Buffer.from('SideLantern.Migration.1', 'utf8');
const IV_BYTES = 12;
const TAG_BYTES = 16;
const KEY_BYTES = 32;
const KEYCHAIN_SERVICE = 'com.sidelantern.desktop.migration';

async function defaultKeychainKeyProvider() {
  const account = os.userInfo().username || 'sidelantern';
  try {
    const { stdout } = await execFileAsync(
      '/usr/bin/security',
      ['find-generic-password', '-s', KEYCHAIN_SERVICE, '-a', account, '-w'],
      { timeout: 15000 }
    );
    const existing = Buffer.from(stdout.trim(), 'hex');
    if (existing.length === KEY_BYTES) {
      return existing;
    }
  } catch {
    // Key does not exist yet or cannot be read; fall through to create a fresh key.
  }

  const key = randomBytes(KEY_BYTES);
  try {
    await execFileAsync(
      '/usr/bin/security',
      ['add-generic-password', '-s', KEYCHAIN_SERVICE, '-a', account, '-w', key.toString('hex'), '-U'],
      { timeout: 15000 }
    );
  } catch (error) {
    throw new Error('macOS 钥匙串无法保存迁移备份密钥。', { cause: error });
  }
  return key;
}

function createMacosBackupStorage({ getOrCreateKey = defaultKeychainKeyProvider } = {}) {
  return {
    async encryptString(value) {
      const key = await getOrCreateKey();
      if (!Buffer.isBuffer(key) || key.length !== KEY_BYTES) {
        throw new Error('macOS 迁移备份密钥无效。');
      }
      const iv = randomBytes(IV_BYTES);
      const cipher = createCipheriv('aes-256-gcm', key, iv);
      cipher.setAAD(AAD);
      const encrypted = Buffer.concat([cipher.update(Buffer.from(value, 'utf8')), cipher.final()]);
      const tag = cipher.getAuthTag();
      return Buffer.concat([MAGIC, iv, tag, encrypted]);
    },

    async decryptString(bytes) {
      const buffer = Buffer.isBuffer(bytes) ? bytes : Buffer.from(bytes);
      const minimumLength = MAGIC.length + IV_BYTES + TAG_BYTES;
      if (buffer.length < minimumLength || !buffer.subarray(0, MAGIC.length).equals(MAGIC)) {
        throw new Error('迁移备份格式无效或已损坏。');
      }
      const key = await getOrCreateKey();
      if (!Buffer.isBuffer(key) || key.length !== KEY_BYTES) {
        throw new Error('无法解密迁移备份，macOS 迁移密钥不可用。');
      }
      const ivStart = MAGIC.length;
      const tagStart = ivStart + IV_BYTES;
      const dataStart = tagStart + TAG_BYTES;
      const iv = buffer.subarray(ivStart, tagStart);
      const tag = buffer.subarray(tagStart, dataStart);
      const ciphertext = buffer.subarray(dataStart);
      try {
        const decipher = createDecipheriv('aes-256-gcm', key, iv);
        decipher.setAAD(AAD);
        decipher.setAuthTag(tag);
        return Buffer.concat([decipher.update(ciphertext), decipher.final()]).toString('utf8');
      } catch (error) {
        throw new Error('无法解密迁移备份，请使用导出备份时的 macOS 帐号与钥匙串。', { cause: error });
      }
    }
  };
}

const macosBackupStorage = createMacosBackupStorage();

module.exports = { createMacosBackupStorage, macosBackupStorage };
