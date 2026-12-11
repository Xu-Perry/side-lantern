const crypto = require('node:crypto');
const fs = require('node:fs/promises');
const path = require('node:path');

const UNIQUE_ID_HEX_LENGTH = 16;

function derLength(length) {
  if (length < 0x80) return Buffer.from([length]);
  const bytes = [];
  let remaining = length;
  while (remaining > 0) {
    bytes.unshift(remaining & 0xff);
    remaining >>= 8;
  }
  return Buffer.from([0x80 | bytes.length, ...bytes]);
}

function derNode(tag, content) {
  const buf = Buffer.isBuffer(content) ? content : Buffer.concat(content);
  return Buffer.concat([Buffer.from([tag]), derLength(buf.length), buf]);
}

function derSequence(...items) {
  return derNode(0x30, items);
}

function derSet(...items) {
  return derNode(0x31, items);
}

function derExplicit(tagNumber, inner) {
  return derNode(0xa0 | (tagNumber & 0x1f), inner);
}

function derInteger(value) {
  let bytes;
  if (typeof value === 'number') {
    if (value === 0) {
      bytes = Buffer.from([0]);
    } else {
      const arr = [];
      let v = value;
      while (v > 0) {
        arr.unshift(v & 0xff);
        v = Math.floor(v / 256);
      }
      bytes = Buffer.from(arr);
    }
  } else {
    bytes = Buffer.from(value);
  }
  let start = 0;
  while (start < bytes.length - 1 && bytes[start] === 0) start++;
  bytes = bytes.subarray(start);
  if (bytes[0] & 0x80) {
    bytes = Buffer.concat([Buffer.from([0x00]), bytes]);
  }
  return derNode(0x02, bytes);
}

function derBitString(buf) {
  return derNode(0x03, Buffer.concat([Buffer.from([0x00]), buf]));
}

function derNull() {
  return Buffer.from([0x05, 0x00]);
}

function derOid(oid) {
  const parts = oid.split('.').map(Number);
  if (parts.length < 2 || parts.some(n => !Number.isInteger(n) || n < 0)) {
    throw new Error(`Invalid OID: ${oid}`);
  }
  const encoded = [parts[0] * 40 + parts[1]];
  for (let i = 2; i < parts.length; i++) {
    let val = parts[i];
    if (val === 0) {
      encoded.push(0);
      continue;
    }
    const base128 = [];
    while (val > 0) {
      base128.unshift(val & 0x7f);
      val >>>= 7;
    }
    for (let j = 0; j < base128.length - 1; j++) {
      base128[j] |= 0x80;
    }
    encoded.push(...base128);
  }
  return derNode(0x06, Buffer.from(encoded));
}

function derUtf8String(text) {
  return derNode(0x0c, Buffer.from(text, 'utf8'));
}

function pad2(n) {
  return String(n).padStart(2, '0');
}

function derTime(date) {
  const year = date.getUTCFullYear();
  const rest = `${pad2(date.getUTCMonth() + 1)}${pad2(date.getUTCDate())}${pad2(date.getUTCHours())}${pad2(date.getUTCMinutes())}${pad2(date.getUTCSeconds())}Z`;
  if (year >= 1950 && year <= 2049) {
    return derNode(0x17, Buffer.from(`${pad2(year % 100)}${rest}`, 'ascii'));
  }
  return derNode(0x18, Buffer.from(`${String(year).padStart(4, '0')}${rest}`, 'ascii'));
}

function derNameCN(commonName) {
  // OID 2.5.4.3 = commonName
  return derSequence(derSet(derSequence(derOid('2.5.4.3'), derUtf8String(commonName))));
}

function derToPem(der, label) {
  const b64 = der.toString('base64');
  const lines = [];
  for (let i = 0; i < b64.length; i += 64) {
    lines.push(b64.slice(i, i + 64));
  }
  return `-----BEGIN ${label}-----\n${lines.join('\n')}\n-----END ${label}-----\n`;
}

function pemToDer(pemOrDer) {
  if (Buffer.isBuffer(pemOrDer)) return pemOrDer;
  const text = String(pemOrDer ?? '');
  const body = text
    .replace(/-----BEGIN [^-]+-----/g, '')
    .replace(/-----END [^-]+-----/g, '')
    .replace(/\s+/g, '');
  if (!body) throw new Error('Empty PEM certificate.');
  return Buffer.from(body, 'base64');
}

function readDerElement(buf, offset) {
  if (offset >= buf.length) throw new Error('Unexpected end of DER data.');
  const tag = buf[offset];
  let cursor = offset + 1;
  if (cursor >= buf.length) throw new Error('Truncated DER length.');
  const firstLen = buf[cursor++];
  let length;
  if ((firstLen & 0x80) === 0) {
    length = firstLen;
  } else {
    const count = firstLen & 0x7f;
    if (count === 0 || count > 4 || cursor + count > buf.length) {
      throw new Error('Invalid DER length encoding.');
    }
    length = 0;
    for (let i = 0; i < count; i++) {
      length = (length << 8) | buf[cursor++];
    }
  }
  if (cursor + length > buf.length) {
    throw new Error('DER element exceeds buffer length.');
  }
  return {
    tag,
    headerEnd: cursor,
    contentStart: cursor,
    contentEnd: cursor + length,
    nextOffset: cursor + length,
    content: buf.subarray(cursor, cursor + length)
  };
}

/**
 * Extracts the raw X.509 certificate signature bytes (matching OpenSSL's X509_get0_signature).
 */
function extractX509SignatureBytes(pemOrDer) {
  const der = pemToDer(pemOrDer);
  const certSeq = readDerElement(der, 0);
  if (certSeq.tag !== 0x30) throw new Error('X.509 certificate must start with SEQUENCE.');
  const tbs = readDerElement(der, certSeq.contentStart);
  const sigAlg = readDerElement(der, tbs.nextOffset);
  const sigBitString = readDerElement(der, sigAlg.nextOffset);
  if (sigBitString.tag !== 0x03 || sigBitString.content.length < 2 || sigBitString.content[0] !== 0x00) {
    throw new Error('Invalid X.509 signatureValue BIT STRING.');
  }
  return Buffer.from(sigBitString.content.subarray(1));
}

/**
 * Generates an RSA-2048 self-signed X.509v3 certificate and private key in pure Node.js.
 */
function generateSelfSignedIdentity({ commonName = 'SideLantern Desktop', validityYears = 20 } = {}) {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('rsa', {
    modulusLength: 2048,
    publicExponent: 0x10001
  });

  // OID 1.2.840.113549.1.1.11 = sha256WithRSAEncryption
  const sigAlg = derSequence(derOid('1.2.840.113549.1.1.11'), derNull());
  const serialBytes = crypto.randomBytes(8);
  serialBytes[0] &= 0x7f;
  if (serialBytes.every(b => b === 0)) serialBytes[7] = 1;

  const now = new Date();
  const notBefore = new Date(now.getTime() - 24 * 60 * 60 * 1000);
  const notAfter = new Date(now.getTime() + validityYears * 365 * 24 * 60 * 60 * 1000);
  const spkiDer = publicKey.export({ type: 'spki', format: 'der' });

  const tbsCertificate = derSequence(
    derExplicit(0, derInteger(2)), // v3
    derInteger(serialBytes),
    sigAlg,
    derNameCN(commonName),
    derSequence(derTime(notBefore), derTime(notAfter)),
    derNameCN(commonName),
    spkiDer
  );

  const signature = crypto.sign('sha256', tbsCertificate, privateKey);
  const certDer = derSequence(tbsCertificate, sigAlg, derBitString(signature));
  const certPem = derToPem(certDer, 'CERTIFICATE');
  const keyPem = privateKey.export({ type: 'pkcs8', format: 'pem' });
  const uniqueId = crypto.randomBytes(UNIQUE_ID_HEX_LENGTH / 2).toString('hex');

  return {
    certPem,
    keyPem,
    uniqueId,
    certSignature: extractX509SignatureBytes(certDer)
  };
}

function isValidUniqueId(value) {
  return typeof value === 'string' && /^[0-9a-f]{16}$/i.test(value);
}

/**
 * Loads an existing client identity from `<dataDirectory>/client/` or generates and persists a new one.
 */
async function loadOrCreateClientIdentity(dataDirectory, options = {}) {
  const clientDir = path.join(dataDirectory, 'client');
  const certFile = path.join(clientDir, 'client.pem');
  const keyFile = path.join(clientDir, 'client.key');
  const metaFile = path.join(clientDir, 'identity.json');

  try {
    const [certPem, keyPem, metaRaw] = await Promise.all([
      fs.readFile(certFile, 'utf8'),
      fs.readFile(keyFile, 'utf8'),
      fs.readFile(metaFile, 'utf8')
    ]);
    const meta = JSON.parse(metaRaw);
    const x509 = new crypto.X509Certificate(certPem);
    const privKey = crypto.createPrivateKey(keyPem);
    if (!x509.checkPrivateKey(privKey) || !isValidUniqueId(meta?.uniqueId)) {
      throw new Error('Stored client identity failed validation.');
    }
    return {
      certPem,
      keyPem,
      uniqueId: meta.uniqueId.toLowerCase(),
      certSignature: extractX509SignatureBytes(certPem),
      certFile,
      keyFile
    };
  } catch (error) {
    if (error.code !== 'ENOENT') {
      // Regenerate cleanly if persisted files are corrupt or incomplete.
    }
  }

  await fs.mkdir(clientDir, { recursive: true, mode: 0o700 });
  const fresh = generateSelfSignedIdentity(options);

  const writeAtomic = async (target, content, mode) => {
    const tmp = `${target}.${crypto.randomBytes(6).toString('hex')}.tmp`;
    await fs.writeFile(tmp, content, { mode });
    await fs.rename(tmp, target);
  };

  await Promise.all([
    writeAtomic(certFile, fresh.certPem, 0o644),
    writeAtomic(keyFile, fresh.keyPem, 0o600),
    writeAtomic(metaFile, JSON.stringify({ uniqueId: fresh.uniqueId }, null, 2), 0o600)
  ]);

  return {
    ...fresh,
    certFile,
    keyFile
  };
}

module.exports = {
  extractX509SignatureBytes,
  generateSelfSignedIdentity,
  isValidUniqueId,
  loadOrCreateClientIdentity
};
