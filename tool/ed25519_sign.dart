import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';

/// CLI helper for Ed25519 update-manifest signing and verification.
/// Private keys MUST live only in CI/CD secret storage or ephemeral test temp
/// dirs — NEVER commit private keys into the repository.
Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('Usage: keygen <priv> <pub> | sign <priv> <manifest> | verify <pub> <manifest>');
    exit(64);
  }
  final algo = Ed25519();
  final cmd = args[0];

  if (cmd == 'keygen' && args.length == 3) {
    final pair = await algo.newKeyPair();
    final privBytes = await pair.extractPrivateKeyBytes();
    final pubKey = await pair.extractPublicKey();
    File(args[1]).writeAsStringSync(base64Encode(privBytes));
    File(args[2]).writeAsStringSync(base64Encode(pubKey.bytes));
    stdout.writeln('Generated Ed25519 keypair.');
    return;
  }

  String canonical(Map<String, Object?> m) => jsonEncode({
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

  if (cmd == 'sign' && args.length == 3) {
    final privBytes = base64Decode(File(args[1]).readAsStringSync().trim());
    final pair = await algo.newKeyPairFromSeed(privBytes);
    final file = File(args[2]);
    final map = Map<String, Object?>.from(
      jsonDecode(file.readAsStringSync()) as Map,
    );
    final sig = await algo.sign(utf8.encode(canonical(map)), keyPair: pair);
    map['signature_ed25519'] = base64Encode(sig.bytes);
    file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(map));
    stdout.writeln('Signed manifest: ${file.path}');
    return;
  }

  if (cmd == 'verify' && args.length == 3) {
    final pubBytes = base64Decode(File(args[1]).readAsStringSync().trim());
    final map = Map<String, Object?>.from(
      jsonDecode(File(args[2]).readAsStringSync()) as Map,
    );
    final sigB64 = map['signature_ed25519'] as String?;
    if (sigB64 == null || sigB64.isEmpty) {
      stderr.writeln('Missing signature_ed25519');
      exit(1);
    }
    final ok = await algo.verify(
      utf8.encode(canonical(map)),
      signature: Signature(
        base64Decode(sigB64),
        publicKey: SimplePublicKey(pubBytes, type: KeyPairType.ed25519),
      ),
    );
    if (!ok) {
      stderr.writeln('INVALID SIGNATURE');
      exit(2);
    }
    stdout.writeln('SIGNATURE_VALID');
    return;
  }

  stderr.writeln('Invalid arguments.');
  exit(64);
}
