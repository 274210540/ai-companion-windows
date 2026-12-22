import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

final _strictSemver = RegExp(r'^\d+\.\d+\.\d+$');
final _strictSha256 = RegExp(r'^[0-9a-fA-F]{64}$');
const _maxPackageSizeBytes = 2 * 1024 * 1024 * 1024; // 2 GB

String _stripBom(String raw) =>
    raw.startsWith('\uFEFF') ? raw.substring(1) : raw;

String _canonical(Map<String, Object?> m) => jsonEncode({
  'channel': m['channel'],
  'version': m['version'],
  'build': m['build'],
  'published_at': m['published_at'],
  'min_app_version': m['min_app_version'],
  'schema_version': m['schema_version'],
  'package_url': m['package_url'],
  'sha256': m['sha256'],
  'size_bytes': m['size_bytes'],
  'notes_md': m['notes_md'],
});

int _compareSemver(String a, String b) {
  final pa = a.split('.').map(int.parse).toList();
  final pb = b.split('.').map(int.parse).toList();
  for (var i = 0; i < 3; i++) {
    if (pa[i] != pb[i]) return pa[i].compareTo(pb[i]);
  }
  return 0;
}

void _validateManifest(Map<String, Object?> m, {bool allowLoopback = false}) {
  final channel = m['channel'];
  if (channel != 'stable' && channel != 'beta') {
    throw FormatException('Invalid channel (expected stable|beta): $channel');
  }
  final version = m['version'];
  if (version is! String || !_strictSemver.hasMatch(version)) {
    throw FormatException('Invalid strict semver version: $version');
  }
  final minApp = m['min_app_version'];
  if (minApp is! String || !_strictSemver.hasMatch(minApp)) {
    throw FormatException('Invalid min_app_version: $minApp');
  }
  if (_compareSemver(minApp, version) > 0) {
    throw FormatException(
      'min_app_version ($minApp) must be <= target version ($version).',
    );
  }
  for (final intKey in ['build', 'schema_version', 'size_bytes']) {
    final val = m[intKey];
    if (val is! int || val <= 0) {
      throw FormatException('Field $intKey must be a positive integer: $val');
    }
  }
  if ((m['size_bytes'] as int) > _maxPackageSizeBytes) {
    throw FormatException('size_bytes exceeds 2 GB limit: ${m['size_bytes']}');
  }
  final sha = m['sha256'];
  if (sha is! String || !_strictSha256.hasMatch(sha)) {
    throw FormatException('Invalid sha256 (expected 64 hex chars): $sha');
  }
  final pubAt = m['published_at'];
  if (pubAt is! String || DateTime.tryParse(pubAt) == null) {
    throw FormatException('Invalid ISO-8601 published_at: $pubAt');
  }
  final pkgUrl = m['package_url'];
  if (pkgUrl is! String || pkgUrl.trim().isEmpty) {
    throw FormatException('Missing package_url');
  }
  if (pkgUrl.contains('/releases/latest/')) {
    throw FormatException('package_url must pin an explicit version, not /releases/latest/: $pkgUrl');
  }
  final uri = Uri.tryParse(pkgUrl);
  if (uri == null || !uri.hasAuthority) {
    throw FormatException('Invalid package_url URI: $pkgUrl');
  }
  final isLoopback = uri.host == '127.0.0.1' || uri.host == 'localhost';
  if (uri.scheme != 'https' && !(allowLoopback && uri.scheme == 'http' && isLoopback)) {
    throw FormatException('package_url must use https: $pkgUrl');
  }
  if (m['notes_md'] is! String) {
    throw const FormatException('notes_md must be a string');
  }
}

/// CLI helper for Ed25519 update-manifest signing, verification, and key fingerprinting.
/// Private keys MUST live only in CI/CD secret storage or ephemeral test temp
/// dirs — NEVER commit private keys into the repository.
Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln(
      'Usage: keygen <priv> <pub> | fingerprint <pub> | sign <priv> <manifest> | verify <pub> <manifest>',
    );
    exit(64);
  }
  final algo = Ed25519();
  final cmd = args[0];

  if (cmd == 'keygen' && args.length == 3) {
    final pair = await algo.newKeyPair();
    final privBytes = await pair.extractPrivateKeyBytes();
    final pubKey = await pair.extractPublicKey();
    File(args[1]).writeAsStringSync(base64Encode(privBytes), encoding: utf8);
    File(args[2]).writeAsStringSync(base64Encode(pubKey.bytes), encoding: utf8);
    final fp = crypto.sha256.convert(pubKey.bytes).toString();
    stdout.writeln('Generated Ed25519 keypair. pubkey_sha256=$fp');
    return;
  }

  if (cmd == 'fingerprint' && args.length == 2) {
    final pubBytes = base64Decode(_stripBom(File(args[1]).readAsStringSync()).trim());
    if (pubBytes.length != 32) {
      stderr.writeln('Invalid Ed25519 public key length: ${pubBytes.length} (expected 32)');
      exit(1);
    }
    stdout.writeln(crypto.sha256.convert(pubBytes).toString());
    return;
  }

  if (cmd == 'sign' && args.length == 3) {
    final privBytes = base64Decode(_stripBom(File(args[1]).readAsStringSync()).trim());
    if (privBytes.length != 32) {
      stderr.writeln('Invalid Ed25519 private seed length: ${privBytes.length} (expected 32)');
      exit(1);
    }
    final pair = await algo.newKeyPairFromSeed(privBytes);
    final file = File(args[2]);
    final map = Map<String, Object?>.from(
      jsonDecode(_stripBom(file.readAsStringSync())) as Map,
    );
    // Normalize sha256 to lowercase before validation and signing.
    if (map['sha256'] is String) {
      map['sha256'] = (map['sha256'] as String).trim().toLowerCase();
    }
    _validateManifest(map);
    final sig = await algo.sign(utf8.encode(_canonical(map)), keyPair: pair);
    map['signature_ed25519'] = base64Encode(sig.bytes);
    file.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(map),
      encoding: utf8,
    );
    stdout.writeln('Signed manifest: ${file.path}');
    return;
  }

  if (cmd == 'verify' && args.length == 3) {
    final pubBytes = base64Decode(_stripBom(File(args[1]).readAsStringSync()).trim());
    if (pubBytes.length != 32) {
      stderr.writeln('Invalid Ed25519 public key length: ${pubBytes.length} (expected 32)');
      exit(1);
    }
    final map = Map<String, Object?>.from(
      jsonDecode(_stripBom(File(args[2]).readAsStringSync())) as Map,
    );
    final sigB64 = map['signature_ed25519'] as String?;
    if (sigB64 == null || sigB64.trim().isEmpty) {
      stderr.writeln('Missing signature_ed25519');
      exit(1);
    }
    final sigBytes = base64Decode(sigB64.trim());
    if (sigBytes.length != 64) {
      stderr.writeln('Invalid Ed25519 signature length: ${sigBytes.length} (expected 64)');
      exit(1);
    }
    final ok = await algo.verify(
      utf8.encode(_canonical(map)),
      signature: Signature(
        sigBytes,
        publicKey: SimplePublicKey(pubBytes, type: KeyPairType.ed25519),
      ),
    );
    if (!ok) {
      stderr.writeln('INVALID SIGNATURE');
      exit(2);
    }
    _validateManifest(map);
    stdout.writeln('SIGNATURE_VALID');
    return;
  }

  stderr.writeln('Invalid arguments.');
  exit(64);
}
