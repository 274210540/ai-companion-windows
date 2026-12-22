// Zero-dependency Node.js Ed25519 manifest signer/verifier compatible with
// tool/ed25519_sign.dart and lib/updater.dart (raw 32-byte seed/public key,
// raw 64-byte signature, base64 encoded, identical canonical JSON payload).
import crypto from 'node:crypto';
import fs from 'node:fs';

const PKCS8_ED25519_PREFIX = Buffer.from('302e020100300506032b657004220420', 'hex');
const SPKI_ED25519_PREFIX = Buffer.from('302a300506032b6570032100', 'hex');
const STRICT_SEMVER = /^\d+\.\d+\.\d+$/;
const STRICT_SHA256 = /^[0-9a-fA-F]{64}$/;
const MAX_PKG_BYTES = 2 * 1024 * 1024 * 1024;

const stripBom = s => (s.charCodeAt(0) === 0xFEFF ? s.slice(1) : s);
const readUtf8 = p => stripBom(fs.readFileSync(p, 'utf8'));

function canonical(m) {
  return JSON.stringify({
    channel: m.channel,
    version: m.version,
    build: m.build,
    published_at: m.published_at,
    min_app_version: m.min_app_version,
    schema_version: m.schema_version,
    package_url: m.package_url,
    sha256: m.sha256,
    size_bytes: m.size_bytes,
    notes_md: m.notes_md,
  });
}

function compareSemver(a, b) {
  const pa = a.split('.').map(Number);
  const pb = b.split('.').map(Number);
  for (let i = 0; i < 3; i++) {
    if (pa[i] !== pb[i]) return pa[i] - pb[i];
  }
  return 0;
}

function validateManifest(m, allowLoopback = false) {
  if (m.channel !== 'stable' && m.channel !== 'beta') {
    throw new Error(`Invalid channel (expected stable|beta): ${m.channel}`);
  }
  if (typeof m.version !== 'string' || !STRICT_SEMVER.test(m.version)) {
    throw new Error(`Invalid strict semver version: ${m.version}`);
  }
  if (typeof m.min_app_version !== 'string' || !STRICT_SEMVER.test(m.min_app_version)) {
    throw new Error(`Invalid min_app_version: ${m.min_app_version}`);
  }
  if (compareSemver(m.min_app_version, m.version) > 0) {
    throw new Error(`min_app_version (${m.min_app_version}) must be <= target version (${m.version})`);
  }
  for (const k of ['build', 'schema_version', 'size_bytes']) {
    if (!Number.isInteger(m[k]) || m[k] <= 0) {
      throw new Error(`Field ${k} must be a positive integer: ${m[k]}`);
    }
  }
  if (m.size_bytes > MAX_PKG_BYTES) {
    throw new Error(`size_bytes exceeds 2 GB limit: ${m.size_bytes}`);
  }
  if (typeof m.sha256 !== 'string' || !STRICT_SHA256.test(m.sha256)) {
    throw new Error(`Invalid sha256 (expected 64 hex chars): ${m.sha256}`);
  }
  if (typeof m.published_at !== 'string' || Number.isNaN(Date.parse(m.published_at))) {
    throw new Error(`Invalid ISO-8601 published_at: ${m.published_at}`);
  }
  if (typeof m.package_url !== 'string' || !m.package_url.trim()) {
    throw new Error('Missing package_url');
  }
  if (m.package_url.includes('/releases/latest/')) {
    throw new Error(`package_url must pin an explicit version, not /releases/latest/: ${m.package_url}`);
  }
  const u = new URL(m.package_url);
  const isLoopback = u.hostname === '127.0.0.1' || u.hostname === 'localhost';
  if (u.protocol !== 'https:' && !(allowLoopback && u.protocol === 'http:' && isLoopback)) {
    throw new Error(`package_url must use https: ${m.package_url}`);
  }
  if (typeof m.notes_md !== 'string') {
    throw new Error('notes_md must be a string');
  }
}

function loadPrivateKey(rawSeed) {
  if (rawSeed.length !== 32) {
    throw new Error(`Invalid Ed25519 private seed length: ${rawSeed.length} (expected 32)`);
  }
  return crypto.createPrivateKey({
    key: Buffer.concat([PKCS8_ED25519_PREFIX, rawSeed]),
    format: 'der',
    type: 'pkcs8',
  });
}

function loadPublicKey(rawPub) {
  if (rawPub.length !== 32) {
    throw new Error(`Invalid Ed25519 public key length: ${rawPub.length} (expected 32)`);
  }
  return crypto.createPublicKey({
    key: Buffer.concat([SPKI_ED25519_PREFIX, rawPub]),
    format: 'der',
    type: 'spki',
  });
}

const args = process.argv.slice(2);
const cmd = args[0];

if (cmd === 'keygen' && args.length === 3) {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('ed25519');
  const privDer = privateKey.export({ format: 'der', type: 'pkcs8' });
  const pubDer = publicKey.export({ format: 'der', type: 'spki' });
  const seed = privDer.subarray(privDer.length - 32);
  const rawPub = pubDer.subarray(pubDer.length - 32);
  fs.writeFileSync(args[1], seed.toString('base64'), 'utf8');
  fs.writeFileSync(args[2], rawPub.toString('base64'), 'utf8');
  const fp = crypto.createHash('sha256').update(rawPub).digest('hex');
  console.log(`Generated Ed25519 keypair. pubkey_sha256=${fp}`);
} else if (cmd === 'fingerprint' && args.length === 2) {
  const rawPub = Buffer.from(readUtf8(args[1]).trim(), 'base64');
  loadPublicKey(rawPub);
  console.log(crypto.createHash('sha256').update(rawPub).digest('hex'));
} else if (cmd === 'sign' && args.length === 3) {
  const rawSeed = Buffer.from(readUtf8(args[1]).trim(), 'base64');
  const privKey = loadPrivateKey(rawSeed);
  const manifest = JSON.parse(readUtf8(args[2]));
  if (typeof manifest.sha256 === 'string') manifest.sha256 = manifest.sha256.trim().toLowerCase();
  validateManifest(manifest);
  const sig = crypto.sign(null, Buffer.from(canonical(manifest), 'utf8'), privKey);
  manifest.signature_ed25519 = sig.toString('base64');
  fs.writeFileSync(args[2], JSON.stringify(manifest, null, 2), 'utf8');
  console.log(`Signed manifest: ${args[2]}`);
} else if (cmd === 'verify' && args.length === 3) {
  const rawPub = Buffer.from(readUtf8(args[1]).trim(), 'base64');
  const pubKey = loadPublicKey(rawPub);
  const manifest = JSON.parse(readUtf8(args[2]));
  const sigB64 = manifest.signature_ed25519;
  if (typeof sigB64 !== 'string' || !sigB64.trim()) {
    console.error('Missing signature_ed25519');
    process.exit(1);
  }
  const sigBytes = Buffer.from(sigB64.trim(), 'base64');
  if (sigBytes.length !== 64) {
    console.error(`Invalid Ed25519 signature length: ${sigBytes.length} (expected 64)`);
    process.exit(1);
  }
  const ok = crypto.verify(null, Buffer.from(canonical(manifest), 'utf8'), pubKey, sigBytes);
  if (!ok) {
    console.error('INVALID SIGNATURE');
    process.exit(2);
  }
  validateManifest(manifest);
  console.log('SIGNATURE_VALID');
} else {
  console.error('Usage: keygen <priv> <pub> | fingerprint <pub> | sign <priv> <manifest> | verify <pub> <manifest>');
  process.exit(64);
}
