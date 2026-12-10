const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');
const {
  extractX509SignatureBytes,
  generateSelfSignedIdentity,
  isValidUniqueId,
  loadOrCreateClientIdentity
} = require('../lib/client-identity.cjs');

test('generateSelfSignedIdentity creates a valid OpenSSL-verifiable RSA-2048 X.509v3 certificate', () => {
  const identity = generateSelfSignedIdentity();
  assert.ok(identity.certPem.startsWith('-----BEGIN CERTIFICATE-----\n'));
  assert.ok(identity.keyPem.startsWith('-----BEGIN PRIVATE KEY-----\n'));
  assert.equal(isValidUniqueId(identity.uniqueId), true);

  const x509 = new crypto.X509Certificate(identity.certPem);
  const privKey = crypto.createPrivateKey(identity.keyPem);
  assert.equal(x509.verify(x509.publicKey), true);
  assert.equal(x509.checkPrivateKey(privKey), true);
  assert.equal(x509.publicKey.asymmetricKeyDetails.modulusLength, 2048);
  assert.match(x509.subject, /CN=SideLantern Desktop/);

  // Signature bytes match RSA-2048 (256 bytes) and re-extraction is deterministic.
  assert.equal(identity.certSignature.length, 256);
  assert.deepEqual(extractX509SignatureBytes(identity.certPem), identity.certSignature);
});

test('loadOrCreateClientIdentity persists under userData/client and reloads identically', async (t) => {
  const dir = await fs.realpath(await fs.mkdtemp(path.join(os.tmpdir(), 'sl-client-id-')));
  t.after(() => fs.rm(dir, { recursive: true, force: true }));

  const first = await loadOrCreateClientIdentity(dir);
  assert.equal(first.certFile, path.join(dir, 'client', 'client.pem'));
  assert.equal(first.keyFile, path.join(dir, 'client', 'client.key'));

  const second = await loadOrCreateClientIdentity(dir);
  assert.equal(second.certPem, first.certPem);
  assert.equal(second.keyPem, first.keyPem);
  assert.equal(second.uniqueId, first.uniqueId);
  assert.deepEqual(second.certSignature, first.certSignature);

  // Corrupted files are safely regenerated.
  await fs.writeFile(first.certFile, 'corrupt-pem');
  const recovered = await loadOrCreateClientIdentity(dir);
  assert.notEqual(recovered.certPem, 'corrupt-pem');
  assert.equal(new crypto.X509Certificate(recovered.certPem).verify(new crypto.X509Certificate(recovered.certPem).publicKey), true);
});
