import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'contracts/m4_updater_contract.dart';
import 'data_root.dart';
import 'store.dart';

/// Current compiled app version metadata (kept in sync with `pubspec.yaml`).
const kCurrentAppVersion = '0.11.2';
const kCurrentBuildNumber = 32;

/// Canonical GitHub Releases locations for `274210540/ai-companion-windows`.
const kDefaultReleaseBaseUrl =
    'https://github.com/274210540/ai-companion-windows/releases/download';
const kDefaultManualReleasesUrl =
    'https://github.com/274210540/ai-companion-windows/releases/latest';

final _strictSemver = RegExp(r'^\d+\.\d+\.\d+$');
final _strictSha256 = RegExp(r'^[0-9a-fA-F]{64}$');
final _contentRangeRe = RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+)$', caseSensitive: false);
final _encodedSepOrDotRe = RegExp(r'%2f|%5c|%2e', caseSensitive: false);
const _maxPackageSizeBytes = 2 * 1024 * 1024 * 1024; // 2 GB
const _maxManifestBytes = 256 * 1024; // 256 KB
const _allowedGitHubDownloadHosts = <String>{
  'github.com',
  'objects.githubusercontent.com',
  'release-assets.githubusercontent.com',
  'raw.githubusercontent.com',
  'codeload.github.com',
};

/// Build-time metadata embedded into `data/app.so` for provenance verification.
const kBuildCommitSha = String.fromEnvironment(
  'ASTRALIS_BUILD_COMMIT',
  defaultValue: 'unknown',
);
const kBuildGitDirty = bool.fromEnvironment(
  'ASTRALIS_BUILD_GIT_DIRTY',
  defaultValue: true,
);
const kEmbeddedBuildMetadata =
    'ASTRALIS_META_V1|ver=$kCurrentAppVersion|build=$kCurrentBuildNumber|schema=${Store.schemaVersion}|commit=$kBuildCommitSha|dirty=$kBuildGitDirty|pub=$kDefaultUpdatePublicKeyBase64|url=$kDefaultUpdateManifestUrl|END';

/// Returns structured compiled build metadata (referencing [kEmbeddedBuildMetadata]
/// so Dart AOT tree-shaking preserves the exact marker string inside `data/app.so`).
Map<String, Object?> currentBuildMetadata() {
  var pubFp = '';
  if (kDefaultUpdatePublicKeyBase64.trim().isNotEmpty) {
    try {
      final raw = base64Decode(kDefaultUpdatePublicKeyBase64.trim());
      if (raw.length == 32) {
        pubFp = crypto.sha256.convert(raw).toString().toLowerCase();
      }
    } catch (_) {}
  }
  return {
    'version': kCurrentAppVersion,
    'build': kCurrentBuildNumber,
    'schemaVersion': Store.schemaVersion,
    'commitSha': kBuildCommitSha,
    'gitDirty': kBuildGitDirty,
    'updatePubKeySha256': pubFp,
    'updateManifestUrl': kDefaultUpdateManifestUrl,
    'marker': kEmbeddedBuildMetadata,
  };
}

/// Thrown when an update installation transaction is already in progress.
class UpdateInstallBusyException implements Exception {
  const UpdateInstallBusyException([this.message = '更新安装器已在启动中，请勿重复操作。']);
  final String message;
  @override
  String toString() => message;
}

String _stripBom(String raw) =>
    raw.startsWith('\uFEFF') ? raw.substring(1) : raw;

bool _isLoopbackHost(String host) => host == '127.0.0.1' || host == 'localhost';

void _assertAllowedDownloadHost(Uri uri, {required bool allowLoopback}) {
  final host = uri.host.toLowerCase();
  if (allowLoopback && _isLoopbackHost(host)) return;
  if (!_allowedGitHubDownloadHosts.contains(host)) {
    throw FormatException('已阻止非白名单下载主机：$host');
  }
}

/// Validates a redirect hop against HTTPS downgrade and host-allowlist policy.
void validateSafeRedirectTarget(
  Uri from,
  Uri to, {
  required bool requireHttps,
  required bool allowLoopback,
}) {
  if (requireHttps && to.scheme != 'https') {
    throw FormatException('已阻止不安全的 HTTPS→${to.scheme.toUpperCase()} 下载重定向。');
  }
  if (to.scheme != 'https' && !(allowLoopback && to.scheme == 'http' && _isLoopbackHost(to.host))) {
    throw FormatException('已阻止非 HTTPS 重定向协议：${to.scheme}');
  }
  _assertAllowedDownloadHost(to, allowLoopback: allowLoopback);
}

/// Returns available free bytes on the drive hosting [dir] on Windows, or
/// `null` on non-Windows platforms / if the Win32 call fails.
int? getAvailableDiskBytes(Directory dir) {
  if (!Platform.isWindows) return null;
  try {
    final probe = dir.existsSync() ? dir : dir.parent;
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    final getFree = kernel32
        .lookupFunction<
          Int32 Function(
            Pointer<Utf16>,
            Pointer<Uint64>,
            Pointer<Uint64>,
            Pointer<Uint64>,
          ),
          int Function(
            Pointer<Utf16>,
            Pointer<Uint64>,
            Pointer<Uint64>,
            Pointer<Uint64>,
          )
        >('GetDiskFreeSpaceExW');
    final pathPtr = probe.path.toNativeUtf16();
    final freeBytes = calloc<Uint64>();
    final totalBytes = calloc<Uint64>();
    final totalFreeBytes = calloc<Uint64>();
    try {
      final ok = getFree(pathPtr, freeBytes, totalBytes, totalFreeBytes);
      if (ok == 0) return null;
      return freeBytes.value;
    } finally {
      calloc.free(pathPtr);
      calloc.free(freeBytes);
      calloc.free(totalBytes);
      calloc.free(totalFreeBytes);
    }
  } catch (_) {
    return null;
  }
}

/// Embedded read-only Ed25519 public key (base64, 32 raw bytes).
/// Production builds inject the release signing public key via
/// `--dart-define=ASTRALIS_UPDATE_PUBKEY=<base64>`.
const kDefaultUpdatePublicKeyBase64 = String.fromEnvironment(
  'ASTRALIS_UPDATE_PUBKEY',
  defaultValue: '',
);

/// Embedded update manifest URL (empty by default until configured at build).
const kDefaultUpdateManifestUrl = String.fromEnvironment(
  'ASTRALIS_UPDATE_MANIFEST_URL',
  defaultValue: '',
);

/// Canonical JSON payload covered by `signature_ed25519`.
String canonicalManifestPayload(Map<String, Object?> manifest) => jsonEncode({
  'channel': manifest['channel'],
  'version': manifest['version'],
  'build': manifest['build'],
  'published_at': manifest['published_at'],
  'min_app_version': manifest['min_app_version'],
  'schema_version': manifest['schema_version'],
  'package_url': manifest['package_url'],
  'sha256': manifest['sha256'],
  'size_bytes': manifest['size_bytes'],
  'notes_md': manifest['notes_md'],
});

/// Strictly compares `candidateVersion+candidateBuild` against current.
bool isStrictlyNewerVersion({
  required String candidateVersion,
  required int candidateBuild,
  required String currentVersion,
  required int currentBuild,
}) {
  final cmp = _compareSemver(candidateVersion, currentVersion);
  if (cmp != 0) return cmp > 0;
  return candidateBuild > currentBuild;
}

bool meetsMinVersion({
  required String minAppVersion,
  required String currentVersion,
}) => _compareSemver(currentVersion, minAppVersion) >= 0;

int _compareSemver(String a, String b) {
  List<int> parse(String v) => v
      .split('+')[0]
      .split('-')[0]
      .split('.')
      .map((s) => int.tryParse(s.trim()) ?? 0)
      .toList();
  final pa = parse(a);
  final pb = parse(b);
  for (var i = 0; i < 3; i++) {
    final va = i < pa.length ? pa[i] : 0;
    final vb = i < pb.length ? pb[i] : 0;
    if (va != vb) return va.compareTo(vb);
  }
  return 0;
}

/// Verifies an Ed25519 signature over [canonicalManifestPayload] FIRST, then
/// strictly validates every manifest field before returning a trusted object.
Future<VerifiedUpdateManifest> verifySignedManifest(
  Map<String, Object?> rawManifest, {
  required String publicKeyBase64,
  String? requiredPackagePrefix,
  bool allowLoopback = true,
}) async {
  final sigB64 = rawManifest['signature_ed25519'] as String?;
  if (sigB64 == null || sigB64.trim().isEmpty) {
    throw const FormatException('更新清单缺少 Ed25519 签名。');
  }
  if (publicKeyBase64.trim().isEmpty) {
    throw const FormatException('未配置更新验签公钥，已拒绝安装。');
  }
  final pubBytes = base64Decode(publicKeyBase64.trim());
  if (pubBytes.length != 32) {
    throw const FormatException('更新验签公钥长度无效（应为 32 字节 Ed25519 公钥）。');
  }
  final sigBytes = base64Decode(sigB64.trim());
  if (sigBytes.length != 64) {
    throw const FormatException('更新清单签名长度无效（应为 64 字节 Ed25519 签名）。');
  }
  final payload = utf8.encode(canonicalManifestPayload(rawManifest));
  final algo = Ed25519();
  final ok = await algo.verify(
    payload,
    signature: Signature(
      sigBytes,
      publicKey: SimplePublicKey(pubBytes, type: KeyPairType.ed25519),
    ),
  );
  if (!ok) {
    throw const FormatException('更新清单 Ed25519 签名校验失败，可能已被篡改。');
  }

  // Strictly validate all manifest fields after signature passes.
  final channelRaw = rawManifest['channel'];
  if (channelRaw != 'stable' && channelRaw != 'beta') {
    throw FormatException('更新清单通道无效：$channelRaw');
  }
  final version = rawManifest['version'];
  if (version is! String || !_strictSemver.hasMatch(version)) {
    throw FormatException('更新清单版本号格式无效：$version');
  }
  final minAppVersion = rawManifest['min_app_version'];
  if (minAppVersion is! String || !_strictSemver.hasMatch(minAppVersion)) {
    throw FormatException('更新清单最低支持版本无效：$minAppVersion');
  }
  if (_compareSemver(minAppVersion, version) > 0) {
    throw FormatException(
      '更新清单最低支持版本（$minAppVersion）高于目标版本（$version）。',
    );
  }
  final build = rawManifest['build'];
  if (build is! int || build <= 0) {
    throw FormatException('更新清单 build 号必须是正整数：$build');
  }
  final schemaVersion = rawManifest['schema_version'];
  if (schemaVersion is! int || schemaVersion <= 0) {
    throw FormatException('更新清单 schema_version 必须是正整数：$schemaVersion');
  }
  final sizeBytes = rawManifest['size_bytes'];
  if (sizeBytes is! int || sizeBytes <= 0 || sizeBytes > _maxPackageSizeBytes) {
    throw FormatException('更新清单安装包大小无效：$sizeBytes');
  }
  final sha256Raw = rawManifest['sha256'];
  if (sha256Raw is! String || !_strictSha256.hasMatch(sha256Raw)) {
    throw const FormatException('更新清单 SHA-256 格式无效（应为 64 位十六进制）。');
  }
  final publishedAtRaw = rawManifest['published_at'];
  final publishedAt = publishedAtRaw is String
      ? DateTime.tryParse(publishedAtRaw)
      : null;
  if (publishedAt == null) {
    throw FormatException('更新清单发布时间格式无效：$publishedAtRaw');
  }
  final pkgUrlRaw = rawManifest['package_url'];
  if (pkgUrlRaw is! String || pkgUrlRaw.trim().isEmpty) {
    throw const FormatException('更新清单缺少安装包下载地址。');
  }
  if (pkgUrlRaw.contains('/releases/latest/')) {
    throw const FormatException('更新清单安装包地址必须锁定具体版本，禁止使用 /releases/latest/。');
  }
  final pkgUri = Uri.tryParse(pkgUrlRaw);
  if (pkgUri == null || !pkgUri.hasAuthority) {
    throw FormatException('更新清单安装包地址无效：$pkgUrlRaw');
  }
  // P1 #11: Canonical URI validation — reject query, fragment, userInfo,
  // backslashes, encoded separators/dots, double slashes, or dot-segments.
  if (pkgUri.hasQuery || pkgUri.hasFragment || pkgUri.userInfo.isNotEmpty) {
    throw FormatException('更新清单安装包地址不得包含查询参数、锚点或认证信息：$pkgUrlRaw');
  }
  if (pkgUrlRaw.contains('\\') || _encodedSepOrDotRe.hasMatch(pkgUrlRaw)) {
    throw FormatException('更新清单安装包地址包含非法转义或反斜杠：$pkgUrlRaw');
  }
  final rawPathAfterAuthority = () {
    final schemeEnd = pkgUrlRaw.indexOf('://');
    if (schemeEnd < 0) return '';
    final slash = pkgUrlRaw.indexOf('/', schemeEnd + 3);
    return slash < 0 ? '' : pkgUrlRaw.substring(slash);
  }();
  if (rawPathAfterAuthority.contains('//')) {
    throw FormatException('更新清单安装包地址包含重复斜杠：$pkgUrlRaw');
  }
  final rawSegments = rawPathAfterAuthority
      .split('/')
      .where((s) => s.isNotEmpty)
      .toList();
  for (final seg in rawSegments) {
    if (seg == '.' || seg == '..') {
      throw FormatException('更新清单安装包地址禁止路径遍历段：$pkgUrlRaw');
    }
  }
  final isHttpLoopback =
      allowLoopback && pkgUri.scheme == 'http' && _isLoopbackHost(pkgUri.host);
  if (pkgUri.scheme != 'https' && !isHttpLoopback) {
    throw const FormatException('更新安装包下载地址必须使用 HTTPS 协议。');
  }
  if (requiredPackagePrefix != null && requiredPackagePrefix.isNotEmpty) {
    final prefixUri = Uri.tryParse(
      requiredPackagePrefix.replaceAll(RegExp(r'/+$'), ''),
    );
    if (prefixUri == null || !prefixUri.hasAuthority) {
      throw FormatException('无效的受信任前缀配置：$requiredPackagePrefix');
    }
    if (pkgUri.scheme != prefixUri.scheme ||
        pkgUri.host.toLowerCase() != prefixUri.host.toLowerCase() ||
        pkgUri.port != prefixUri.port) {
      throw FormatException(
        '更新安装包来源不受信任，协议/主机/端口必须匹配 ${prefixUri.origin}。',
      );
    }
    final expectedFile = 'Astralis-$version-Windows-x64.zip';
    final expectedSegments = <String>[
      ...prefixUri.pathSegments.where((s) => s.isNotEmpty),
      'v$version',
      expectedFile,
    ];
    final actualSegments = pkgUri.pathSegments;
    var pathExact = actualSegments.length == expectedSegments.length;
    if (pathExact) {
      for (var i = 0; i < expectedSegments.length; i++) {
        if (actualSegments[i] != expectedSegments[i]) {
          pathExact = false;
          break;
        }
      }
    }
    if (!pathExact) {
      throw FormatException(
        '更新安装包规范化路径必须精确等于 /${expectedSegments.join('/')}，实际为 $pkgUrlRaw。',
      );
    }
  }
  final notes = rawManifest['notes_md'];
  if (notes is! String) {
    throw const FormatException('更新清单 notes_md 必须为字符串。');
  }

  return VerifiedUpdateManifest(
    channel: channelRaw == 'beta' ? UpdateChannel.beta : UpdateChannel.stable,
    version: version,
    buildNumber: build,
    publishedAt: publishedAt,
    minAppVersion: minAppVersion,
    schemaVersion: schemaVersion,
    sizeBytes: sizeBytes,
    sha256: sha256Raw.toLowerCase(),
    notesMarkdown: notes,
    signatureVerified: true,
  );
}

/// Issues a GET request following up to [maxRedirects] redirects manually,
/// strictly blocking HTTPS → HTTP downgrades and restricting non-loopback
/// redirects to official GitHub release download hosts.
Future<HttpClientResponse> _getFollowingSafeRedirects(
  HttpClient client,
  Uri startUrl, {
  Map<String, String> headers = const {},
  int maxRedirects = 6,
  bool allowLoopback = false,
  Duration requestTimeout = const Duration(seconds: 20),
}) async {
  var current = startUrl;
  final requireHttps = startUrl.scheme == 'https';
  final allowLoopbackEffective =
      allowLoopback || (startUrl.scheme == 'http' && _isLoopbackHost(startUrl.host));
  _assertAllowedDownloadHost(current, allowLoopback: allowLoopbackEffective);
  for (var hop = 0; hop <= maxRedirects; hop++) {
    final req = await client.getUrl(current).timeout(requestTimeout);
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    final res = await req.close().timeout(requestTimeout);
    final isRedirect =
        res.statusCode == HttpStatus.movedPermanently ||
        res.statusCode == HttpStatus.found ||
        res.statusCode == HttpStatus.seeOther ||
        res.statusCode == HttpStatus.temporaryRedirect ||
        res.statusCode == HttpStatus.permanentRedirect;
    if (!isRedirect) return res;
    final loc = res.headers.value(HttpHeaders.locationHeader);
    await res.drain<void>().timeout(requestTimeout);
    if (loc == null || loc.trim().isEmpty) {
      throw HttpException('重定向缺少 Location 响应头', uri: current);
    }
    final next = current.resolve(loc.trim());
    validateSafeRedirectTarget(
      current,
      next,
      requireHttps: requireHttps,
      allowLoopback: allowLoopbackEffective,
    );
    if (hop == maxRedirects) {
      throw HttpException('下载重定向次数超过上限（$maxRedirects）', uri: startUrl);
    }
    current = next;
  }
  throw HttpException('下载重定向异常', uri: startUrl);
}

Future<String> _readBoundedUtf8Body(
  HttpClientResponse res, {
  required int maxBytes,
  Duration idleTimeout = const Duration(seconds: 10),
  Duration overallTimeout = const Duration(seconds: 20),
}) async {
  final sw = Stopwatch()..start();
  final builder = BytesBuilder(copy: false);
  final it = StreamIterator<List<int>>(res);
  try {
    while (await it.moveNext().timeout(idleTimeout)) {
      if (sw.elapsed > overallTimeout) {
        throw TimeoutException('读取更新索引超时');
      }
      final chunk = it.current;
      if (builder.length + chunk.length > maxBytes) {
        throw FormatException('更新索引响应体超过安全上限（$maxBytes 字节）。');
      }
      builder.add(chunk);
    }
  } finally {
    await it.cancel();
  }
  return _stripBom(utf8.decode(builder.takeBytes()));
}

/// Resumable HTTP downloader supporting `Range: bytes=<offset>-`, strict
/// `Content-Range` validation, HTTPS downgrade-proof + host-allowlisted
/// redirects, hard per-chunk byte cap, idle/overall timeouts, cancellation,
/// and exact `size_bytes` + SHA-256 verification. Deletes temp files on failure.
Future<File> downloadAndVerifyPackage({
  required Uri url,
  required File targetFile,
  required int expectedSize,
  required String expectedSha256,
  void Function(double progress)? onProgress,
  bool Function()? isCancelled,
  int maxAttempts = 4,
  Duration idleTimeout = const Duration(seconds: 15),
  Duration overallTimeout = const Duration(minutes: 15),
}) async {
  if (expectedSize <= 0 || expectedSize > _maxPackageSizeBytes) {
    throw FormatException('预期安装包大小超出允许范围：$expectedSize');
  }
  final partFile = File('${targetFile.path}.part');
  targetFile.parent.createSync(recursive: true);

  final freeBytes = getAvailableDiskBytes(targetFile.parent);
  final minNeeded = expectedSize * 2 + 32 * 1024 * 1024;
  if (freeBytes != null && freeBytes < minNeeded) {
    final needMb = (minNeeded / (1024 * 1024)).ceil();
    final haveMb = (freeBytes / (1024 * 1024)).floor();
    throw FileSystemException(
      '磁盘剩余空间不足，无法安全下载并校验更新包（至少需要 $needMb MB，当前可用 $haveMb MB）。',
      targetFile.parent.path,
    );
  }

  final sw = Stopwatch()..start();
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    var attempt = 0;
    while (true) {
      if (isCancelled?.call() == true) {
        if (partFile.existsSync()) partFile.deleteSync();
        throw StateError('下载已取消。');
      }
      if (sw.elapsed > overallTimeout) {
        if (partFile.existsSync()) partFile.deleteSync();
        throw TimeoutException('更新包下载总时间超过上限。');
      }
      attempt++;
      final existing = partFile.existsSync() ? partFile.lengthSync() : 0;
      if (existing > expectedSize) {
        partFile.deleteSync();
      }
      final offset = partFile.existsSync() ? partFile.lengthSync() : 0;
      try {
        final res = await _getFollowingSafeRedirects(
          client,
          url,
          headers: {
            if (offset > 0) HttpHeaders.rangeHeader: 'bytes=$offset-',
          },
          requestTimeout: idleTimeout,
        );
        final resuming =
            res.statusCode == HttpStatus.partialContent && offset > 0;
        if (!resuming && res.statusCode != HttpStatus.ok) {
          throw HttpException('下载失败（HTTP ${res.statusCode}）', uri: url);
        }
        int? expectedRangeLen;
        if (resuming) {
          final cr = res.headers.value(HttpHeaders.contentRangeHeader);
          final m = cr == null ? null : _contentRangeRe.firstMatch(cr.trim());
          if (m == null) {
            throw const FormatException('断点续传响应缺少合法的 Content-Range 头（禁止未知总长 *）。');
          }
          final start = int.parse(m.group(1)!);
          final end = int.parse(m.group(2)!);
          final total = int.parse(m.group(3)!);
          if (start != offset ||
              total != expectedSize ||
              end < start ||
              end >= expectedSize) {
            throw FormatException(
              '断点续传范围不匹配（Content-Range: $cr，期望起点 $offset / 总长 $expectedSize）。',
            );
          }
          expectedRangeLen = end - start + 1;
        }
        final cl = res.contentLength;
        if (cl > 0) {
          final maxAllowedBody = expectedRangeLen ?? expectedSize;
          if (cl > maxAllowedBody) {
            throw FormatException('服务器声明的响应体超出预期大小（$cl > $maxAllowedBody）。');
          }
          if (expectedRangeLen != null && cl != expectedRangeLen) {
            throw FormatException(
              '断点续传响应 Content-Length ($cl) 与 Content-Range 长度 ($expectedRangeLen) 不一致。',
            );
          }
        }
        final sink = partFile.openWrite(
          mode: resuming ? FileMode.append : FileMode.write,
        );
        var written = resuming ? offset : 0;
        var attemptWritten = 0;
        final it = StreamIterator<List<int>>(res);
        try {
          while (await it.moveNext().timeout(idleTimeout)) {
            if (isCancelled?.call() == true) {
              throw StateError('下载已取消。');
            }
            if (sw.elapsed > overallTimeout) {
              throw TimeoutException('更新包下载总时间超过上限。');
            }
            final chunk = it.current;
            if (written + chunk.length > expectedSize) {
              throw FormatException(
                '安装包响应流超出预期大小上限（>$expectedSize 字节），已立即中止下载。',
              );
            }
            if (expectedRangeLen != null &&
                attemptWritten + chunk.length > expectedRangeLen) {
              throw FormatException(
                '断点续传响应流超出 Content-Range 区间长度（>$expectedRangeLen 字节），已立即中止下载。',
              );
            }
            sink.add(chunk);
            written += chunk.length;
            attemptWritten += chunk.length;
            onProgress?.call((written / expectedSize).clamp(0.0, 1.0));
          }
          await sink.flush();
        } finally {
          await it.cancel();
          await sink.close();
        }
        if (expectedRangeLen != null && attemptWritten != expectedRangeLen) {
          if (attemptWritten == 0) {
            throw FormatException('断点续传返回空响应体，期望 $expectedRangeLen 字节。');
          }
        }
        if (partFile.lengthSync() < expectedSize && attempt < maxAttempts) {
          continue; // server dropped early; resume via Range
        }
        break;
      } catch (e) {
        final nonRetryable =
            e is FormatException || e is StateError || e is TimeoutException;
        if (nonRetryable || attempt >= maxAttempts) {
          if (partFile.existsSync()) partFile.deleteSync();
          rethrow;
        }
      }
    }

    final actualSize = partFile.lengthSync();
    if (actualSize != expectedSize) {
      partFile.deleteSync();
      throw FormatException('安装包大小不匹配：期望 $expectedSize，实际 $actualSize。');
    }
    final digest = (await crypto.sha256.bind(partFile.openRead()).first)
        .toString()
        .toLowerCase();
    if (digest != expectedSha256.toLowerCase()) {
      partFile.deleteSync();
      throw FormatException('安装包 SHA-256 校验失败，已自动清理临时文件。');
    }
    if (targetFile.existsSync()) targetFile.deleteSync();
    return partFile.renameSync(targetFile.path);
  } finally {
    client.close(force: true);
  }
}

/// Pure read-only schema version probe (`PRAGMA user_version` ONLY).
/// NEVER creates backup directories or executes `VACUUM INTO`, making it safe
/// for repeated `/api/health` and `--post-update-check` calls.
int? readDbSchemaVersionReadOnly(DataRoot root) {
  if (!root.dbFile.existsSync()) return null;
  final db = sqlite3.open(root.dbFile.path, mode: OpenMode.readOnly);
  try {
    return db.select('PRAGMA user_version').single.values.single as int;
  } finally {
    db.close();
  }
}

/// Detects cross-schema rollback conflict and preserves a WAL-consistent,
/// integrity-verified copy of the newer database before surfacing
/// [RollbackDbConflict] to the user.
///
/// NEVER restores the snapshot or overwrites the newer DB automatically.
RollbackDbConflict? detectRollbackDbConflict(
  DataRoot root, {
  required int currentAppMaxSchema,
}) {
  if (!root.dbFile.existsSync()) return null;
  int detectedSchema;
  int newMsgCount = 0;
  int newMemCount = 0;
  root.backupsDir.createSync(recursive: true);
  final ts = DateTime.now().microsecondsSinceEpoch;
  File? preservedFile;
  final roDb = sqlite3.open(root.dbFile.path, mode: OpenMode.readOnly);
  try {
    detectedSchema =
        roDb.select('PRAGMA user_version').single.values.single as int;
    if (detectedSchema <= currentAppMaxSchema) return null;
    newMsgCount = _safeCount(roDb, 'messages');
    newMemCount = _safeCount(roDb, 'memories');
    final target = File(
      p.join(
        root.backupsDir.path,
        'preserved-newer-v$detectedSchema-$ts.sqlite3',
      ),
    );
    try {
      roDb.execute("VACUUM INTO '${target.path.replaceAll("'", "''")}'");
      preservedFile = target;
    } catch (e) {
      try {
        if (target.existsSync()) target.deleteSync();
      } catch (_) {}
      throw StateError('无法生成 WAL 一致性数据库快照（VACUUM INTO 失败）：$e。已中止回退恢复以保护数据完整。');
    }
  } finally {
    roDb.close();
  }
  final preserved = preservedFile;
  if (!_verifyDbIntegrity(preserved, expectedMinSchema: detectedSchema)) {
    throw StateError('保留的新版本数据库副本未通过完整性校验，已中止自动回退检测。');
  }

  // Locate latest pre-update snapshot compatible with currentAppMaxSchema and passing integrity_check.
  File? bestSnapshot;
  var snapMsgCount = 0;
  var snapMemCount = 0;
  final snaps =
      root.backupsDir.listSync().whereType<File>().where((f) {
        final name = p.basename(f.path);
        return name.startsWith('pre-update-') || name.startsWith('companion-v');
      }).toList()..sort(
        (a, b) => b.statSync().modified.compareTo(a.statSync().modified),
      );

  for (final f in snaps) {
    try {
      final db = sqlite3.open(f.path, mode: OpenMode.readOnly);
      try {
        final v = db.select('PRAGMA user_version').single.values.single as int;
        final ok =
            db.select('PRAGMA integrity_check').single.values.single == 'ok';
        if (ok && v <= currentAppMaxSchema) {
          bestSnapshot = f;
          snapMsgCount = _safeCount(db, 'messages');
          snapMemCount = _safeCount(db, 'memories');
          break;
        }
      } finally {
        db.close();
      }
    } catch (_) {
      continue;
    }
  }

  return RollbackDbConflict(
    currentAppMaxSchema: currentAppMaxSchema,
    detectedDbSchema: detectedSchema,
    newerMessagesCount: (newMsgCount - snapMsgCount).clamp(0, newMsgCount),
    newerMemoriesCount: (newMemCount - snapMemCount).clamp(0, newMemCount),
    preservedNewDbCopyPath: preserved.path,
    preUpdateSnapshotPath: bestSnapshot?.path ?? '',
  );
}

bool _verifyDbIntegrity(
  File file, {
  int? expectedMinSchema,
  int? expectedMaxSchema,
  int? expectedExactSchema,
}) {
  if (!file.existsSync() || file.lengthSync() == 0) return false;
  try {
    final db = sqlite3.open(file.path, mode: OpenMode.readOnly);
    try {
      final check = db.select('PRAGMA integrity_check').single.values.single;
      if (check != 'ok') return false;
      final v = db.select('PRAGMA user_version').single.values.single as int;
      if (expectedExactSchema != null && v != expectedExactSchema) return false;
      if (expectedMinSchema != null && v < expectedMinSchema) return false;
      if (expectedMaxSchema != null && v > expectedMaxSchema) return false;
      return true;
    } finally {
      db.close();
    }
  } catch (_) {
    return false;
  }
}

int _safeCount(Database db, String table) {
  try {
    return db.select('SELECT COUNT(*) FROM $table').single.values.single as int;
  } catch (_) {
    return 0;
  }
}

/// Restores [conflict.preUpdateSnapshotPath] ONLY after acquiring the global
/// data root lock and verifying both preserved copy and target snapshot integrity & schema.
Future<void> restoreSnapshotPreservingNewCopyImpl(
  DataRoot root,
  RollbackDbConflict conflict, {
  DataRoot? lockRoot,
}) async {
  final effectiveLockRoot = lockRoot ?? root;
  effectiveLockRoot.rootDir.createSync(recursive: true);
  final lock = effectiveLockRoot.instanceLockFile.openSync(
    mode: FileMode.append,
  );
  var locked = false;
  try {
    try {
      lock.lockSync(FileLock.exclusive);
      locked = true;
    } on FileSystemException {
      throw StateError('检测到另一个实例正在读写该数据目录，已拒绝覆盖恢复。');
    }
    final backupsBase = p.canonicalize(root.backupsDir.path);
    root.backupsDir.createSync(recursive: true);
    if (conflict.preservedNewDbCopyPath.isNotEmpty) {
      final preserved = File(conflict.preservedNewDbCopyPath);
      if (!p.isWithin(backupsBase, p.canonicalize(preserved.path)) ||
          !_verifyDbIntegrity(
            preserved,
            expectedExactSchema: conflict.detectedDbSchema,
          )) {
        throw StateError('未找到完整且通过校验的新库副本，已拒绝执行快照恢复。');
      }
    } else {
      throw StateError('未找到完整且通过校验的新库副本，已拒绝执行快照恢复。');
    }
    // Re-check live DB under the exclusive global lock and capture a fresh
    // WAL-consistent snapshot so writes made between detection and user
    // confirmation are never lost.
    if (root.dbFile.existsSync()) {
      final ts = DateTime.now().microsecondsSinceEpoch;
      File? freshCopy;
      int liveSchema = 0;
      final roDb = sqlite3.open(root.dbFile.path, mode: OpenMode.readOnly);
      try {
        liveSchema =
            roDb.select('PRAGMA user_version').single.values.single as int;
        if (liveSchema > conflict.currentAppMaxSchema) {
          freshCopy = File(
            p.join(
              root.backupsDir.path,
              'preserved-newer-v$liveSchema-restore-$ts.sqlite3',
            ),
          );
          try {
            roDb.execute(
              "VACUUM INTO '${freshCopy.path.replaceAll("'", "''")}'",
            );
          } catch (e) {
            try {
              if (freshCopy.existsSync()) freshCopy.deleteSync();
            } catch (_) {}
            throw StateError('恢复锁内重新生成新库保护副本失败：$e。已中止快照恢复以保护最新数据。');
          }
        } else {
          throw StateError(
            '当前数据库版本（v$liveSchema）已兼容当前程序（<= v${conflict.currentAppMaxSchema}），已阻止快照覆盖，请重启程序重新核对。',
          );
        }
      } finally {
        roDb.close();
      }
      if (!_verifyDbIntegrity(freshCopy, expectedExactSchema: liveSchema)) {
        try {
          if (freshCopy.existsSync()) freshCopy.deleteSync();
        } catch (_) {}
        throw StateError('恢复锁内重新生成的新库保护副本未通过完整性校验，已中止快照恢复以保护最新数据。');
      }
    }
    final snap = File(conflict.preUpdateSnapshotPath);
    if (conflict.preUpdateSnapshotPath.isEmpty ||
        !p.isWithin(backupsBase, p.canonicalize(snap.path)) ||
        !_verifyDbIntegrity(
          snap,
          expectedMaxSchema: conflict.currentAppMaxSchema,
        )) {
      throw StateError('未找到可用的升级前兼容快照（或快照未通过完整性校验）。');
    }
    final staged = File('${root.dbFile.path}.restore-tmp');
    snap.copySync(staged.path);
    if (!_verifyDbIntegrity(
      staged,
      expectedMaxSchema: conflict.currentAppMaxSchema,
    )) {
      if (staged.existsSync()) staged.deleteSync();
      throw StateError('恢复临时文件校验失败，已中止覆盖。');
    }
    for (final sidecar in [
      File('${root.dbFile.path}-wal'),
      File('${root.dbFile.path}-shm'),
    ]) {
      if (sidecar.existsSync()) {
        try {
          sidecar.deleteSync();
        } catch (_) {}
      }
    }
    staged.renameSync(root.dbFile.path);
  } finally {
    if (locked) {
      try {
        lock.unlockSync();
      } catch (_) {}
    }
    lock.closeSync();
  }
}

/// Production [M4UpdateService] backed by Ed25519 manifest verification,
/// resumable SHA-256 package downloader, and isolated `updater.exe` handoff.
class LocalUpdateService implements M4UpdateService {
  LocalUpdateService({
    Store? store,
    Store? Function()? storeProvider,
    this.dataRoot,
    this.lockRoot,
    this.manifestUrl,
    this.publicKeyBase64 = kDefaultUpdatePublicKeyBase64,
    this.currentVersion = kCurrentAppVersion,
    this.currentBuild = kCurrentBuildNumber,
    this.rollbackConflict,
    this.onExitRequested,
    this.onBeforeInstall,
    this.onInstallFailed,
    this.assertInstallBarrierHeld,
    this.onRestoreSnapshot,
    this.allProfileRootsProvider,
    this.betaChannelEnabled = true,
    this.requiredPackagePrefix,
    this.shellPid,
    this.launchExe = 'companion.exe',
    this.ownerId,
    DateTime Function()? nowUtcProvider,
  }) : _fixedStore = store,
       _storeProvider = storeProvider,
       _nowUtc = nowUtcProvider ?? (() => DateTime.now().toUtc()),
       _channel =
           (betaChannelEnabled &&
               (storeProvider?.call() ?? store)?.preference('update_channel_beta') == true)
           ? UpdateChannel.beta
           : UpdateChannel.stable {
    _loadPersistedFloor();
  }

  final Store? _fixedStore;
  Store? Function()? _storeProvider;
  final DateTime Function() _nowUtc;
  Store? get store => _storeProvider?.call() ?? _fixedStore;

  /// Binds a dynamic active-store provider so a single app-level service keeps
  /// its state/locks consistent across account switches.
  void attachStoreProvider(Store? Function() provider) {
    _storeProvider = provider;
  }
  final DataRoot? dataRoot;
  final DataRoot? lockRoot;
  final Uri? manifestUrl;
  final String publicKeyBase64;
  final String currentVersion;
  final int currentBuild;
  final RollbackDbConflict? rollbackConflict;
  final VoidCallback? onExitRequested;
  final Future<void> Function()? onBeforeInstall;
  final Future<void> Function()? onInstallFailed;
  final void Function()? assertInstallBarrierHeld;
  final Future<void> Function(RollbackDbConflict conflict)? onRestoreSnapshot;
  final Iterable<DataRoot> Function()? allProfileRootsProvider;
  final bool betaChannelEnabled;
  final String? requiredPackagePrefix;
  final int? shellPid;
  final String launchExe;
  final String? ownerId;

  int _opEpoch = 0;
  bool _installing = false;
  UpdateChannel _channel;
  UpdatePhase _phase = UpdatePhase.idle;
  VerifiedUpdateManifest? _manifest;
  VerifiedUpdateManifest? _verifiedPackageManifest;
  String? _packageUrl;
  File? _verifiedPackage;
  double _progress = 0;
  String? _error;
  String? _lastAcceptedVersion;
  int? _lastAcceptedBuild;
  String? _lastAcceptedSha256;
  bool _stateCorrupted = false;
  DateTime? _lastCheckedAt;
  String? _remindedVersion;
  DateTime? _remindedUntilUtc;

  bool get isConfigured =>
      manifestUrl != null && publicKeyBase64.trim().isNotEmpty;
  String? get manifestSource => manifestUrl?.toString();
  DateTime? get lastCheckedAt => _lastCheckedAt;
  String? get remindedVersion => _remindedVersion;
  DateTime? get remindedUntilUtc => _remindedUntilUtc;
  bool get reminderActive =>
      _remindedVersion != null &&
      _remindedUntilUtc != null &&
      _nowUtc().isBefore(_remindedUntilUtc!);
  bool isReminderSuppressed(String version) =>
      _remindedVersion == version &&
      _remindedUntilUtc != null &&
      _nowUtc().isBefore(_remindedUntilUtc!);
  bool get isInstalling => _installing;

  void _deleteTempPackage() {
    final prev = _verifiedPackage;
    _verifiedPackage = null;
    _verifiedPackageManifest = null;
    if (prev != null) {
      try {
        if (prev.existsSync()) prev.deleteSync();
      } catch (_) {}
    }
  }

  void _clearPendingManifest() {
    _manifest = null;
    _packageUrl = null;
    _progress = 0;
    _deleteTempPackage();
  }

  File? get _stateFile {
    final base = lockRoot ?? dataRoot ?? store?.dataRoot;
    if (base == null) return null;
    return File(p.join(base.rootDir.path, 'update_state.json'));
  }

  void _loadPersistedFloor() {
    final file = _stateFile;
    if (file == null || !file.existsSync()) return;
    try {
      final raw = jsonDecode(_stripBom(file.readAsStringSync()));
      if (raw is! Map) {
        throw const FormatException('update_state.json is not an object');
      }
      final ver = raw['lastAcceptedVersion'];
      final build = raw['lastAcceptedBuild'];
      final sha = raw['lastAcceptedSha256'];
      final checked = raw['lastCheckedAt'];
      final remVer = raw['remindedVersion'];
      final remUntil = raw['remindedUntilUtc'];
      if (ver != null || build != null || sha != null) {
        if (ver is! String ||
            !_strictSemver.hasMatch(ver) ||
            build is! int ||
            build <= 0 ||
            (sha != null && (sha is! String || !_strictSha256.hasMatch(sha)))) {
          throw const FormatException('update_state.json watermark fields invalid');
        }
        _lastAcceptedVersion = ver;
        _lastAcceptedBuild = build;
        _lastAcceptedSha256 = (sha as String?)?.toLowerCase();
      }
      if (checked is String) {
        _lastCheckedAt = DateTime.tryParse(checked);
      }
      if (remVer is String && _strictSemver.hasMatch(remVer)) {
        _remindedVersion = remVer;
      }
      if (remUntil is String) {
        _remindedUntilUtc = DateTime.tryParse(remUntil);
      }
      _stateCorrupted = false;
    } catch (e) {
      // P1 #12: Fail closed when anti-replay state file is corrupted.
      _stateCorrupted = true;
      _error = '本地更新防重放状态文件已损坏（$e），为安全起见已阻止自动更新。';
    }
  }

  void _savePersistedFloor() {
    final file = _stateFile;
    if (file == null) return;
    file.parent.createSync(recursive: true);
    final tmp = File('${file.path}.tmp');
    final raf = tmp.openSync(mode: FileMode.write);
    try {
      raf.writeStringSync(
        jsonEncode({
          'lastAcceptedVersion': _lastAcceptedVersion,
          'lastAcceptedBuild': _lastAcceptedBuild,
          'lastAcceptedSha256': _lastAcceptedSha256,
          'lastCheckedAt': _lastCheckedAt?.toUtc().toIso8601String(),
          'remindedVersion': _remindedVersion,
          'remindedUntilUtc': _remindedUntilUtc?.toUtc().toIso8601String(),
        }),
        encoding: utf8,
      );
      raf.flushSync();
    } finally {
      raf.closeSync();
    }
    tmp.renameSync(file.path);
  }

  @override
  UpdateUiState currentState() => UpdateUiState(
    currentVersion: '$currentVersion+$currentBuild',
    channel: _channel,
    phase: _phase,
    manifest: _manifest,
    downloadProgress: _progress,
    errorMessage: _error,
    rollbackConflict: rollbackConflict,
  );

  @override
  Future<UpdateUiState> setChannel(UpdateChannel channel) async {
    if (_installing) {
      throw StateError('正在准备安装更新，请勿切换通道。');
    }
    if (channel == UpdateChannel.beta && !betaChannelEnabled) {
      throw StateError('测试版通道暂未开放，当前仅支持稳定版更新。');
    }
    _opEpoch++;
    _channel = channel;
    _clearPendingManifest();
    _error = null;
    _phase = UpdatePhase.idle;
    store?.setPreference('update_channel_beta', channel == UpdateChannel.beta);
    return currentState();
  }

  @override
  Future<UpdateUiState> checkForUpdates({bool background = false}) async {
    if (_installing) {
      throw const UpdateInstallBusyException('正在准备安装更新，请勿重新检查版本。');
    }
    if (_stateCorrupted) {
      _clearPendingManifest();
      _phase = UpdatePhase.failed;
      _error ??= '本地更新防重放状态文件已损坏，已拒绝检查更新。';
      return currentState();
    }
    final epoch = ++_opEpoch;
    final url = manifestUrl;
    if (url == null || publicKeyBase64.trim().isEmpty) {
      _phase = UpdatePhase.idle;
      _clearPendingManifest();
      _error = '尚未配置签名更新源（请在构建时注入 ASTRALIS_UPDATE_MANIFEST_URL 与 Ed25519 公钥）。';
      return currentState();
    }
    if (url.scheme != 'https' &&
        !(url.scheme == 'http' && _isLoopbackHost(url.host))) {
      _clearPendingManifest();
      _phase = UpdatePhase.failed;
      _error = '更新清单地址必须使用 HTTPS 协议。';
      return currentState();
    }
    final activeChannel = _channel;
    final enforceRepoPrefix =
        requiredPackagePrefix ??
        (_isLoopbackHost(url.host) ? null : kDefaultReleaseBaseUrl);
    _clearPendingManifest();
    _phase = UpdatePhase.checking;
    _error = null;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final res = await _getFollowingSafeRedirects(
        client,
        url,
        allowLoopback: _isLoopbackHost(url.host),
      );
      if (epoch != _opEpoch) return currentState();
      if (res.statusCode != HttpStatus.ok) {
        throw HttpException('无法拉取更新清单（HTTP ${res.statusCode}）', uri: url);
      }
      final body = await _readBoundedUtf8Body(res, maxBytes: _maxManifestBytes);
      if (epoch != _opEpoch) return currentState();
      final decoded = Map<String, Object?>.from(jsonDecode(body) as Map);
      Map<String, Object?> raw = decoded;
      if (decoded['channels'] is Map) {
        final channels = Map<String, Object?>.from(decoded['channels'] as Map);
        final selectedKey = activeChannel == UpdateChannel.beta
            ? 'beta'
            : 'stable';
        final picked = channels[selectedKey];
        if (picked is! Map) {
          throw FormatException('更新索引未包含当前通道（$selectedKey）的清单。');
        }
        raw = Map<String, Object?>.from(picked);
      }
      final verified = await verifySignedManifest(
        raw,
        publicKeyBase64: publicKeyBase64,
        requiredPackagePrefix: enforceRepoPrefix,
        allowLoopback: _isLoopbackHost(url.host),
      );
      if (epoch != _opEpoch) return currentState();
      if (activeChannel == UpdateChannel.stable &&
          verified.channel != UpdateChannel.stable) {
        throw const FormatException('当前为稳定通道，已拒绝非稳定通道清单。');
      }
      // Anti-downgrade & anti-equivocation freshness floor (P1 #12)
      if (_lastAcceptedVersion != null && _lastAcceptedBuild != null) {
        final olderThanFloor = isStrictlyNewerVersion(
          candidateVersion: _lastAcceptedVersion!,
          candidateBuild: _lastAcceptedBuild!,
          currentVersion: verified.version,
          currentBuild: verified.buildNumber,
        );
        if (olderThanFloor) {
          throw FormatException(
            '检测到旧版更新清单重放（v${verified.version}+${verified.buildNumber} < 已接受 v$_lastAcceptedVersion+$_lastAcceptedBuild），已拒绝降级安装。',
          );
        }
        final sameVersionAndBuild =
            verified.version == _lastAcceptedVersion &&
            verified.buildNumber == _lastAcceptedBuild;
        if (sameVersionAndBuild &&
            _lastAcceptedSha256 != null &&
            _lastAcceptedSha256 != verified.sha256.toLowerCase()) {
          throw FormatException(
            '检测到同版本（v${verified.version}+${verified.buildNumber}）不同摘要的异常清单，已拒绝安装。',
          );
        }
      }
      _lastCheckedAt = _nowUtc();
      if (!meetsMinVersion(
        minAppVersion: verified.minAppVersion,
        currentVersion: currentVersion,
      )) {
        _savePersistedFloor();
        _clearPendingManifest();
        _phase = UpdatePhase.failed;
        _error = '当前版本过低，需手动安装 v${verified.minAppVersion} 后再使用自动更新。';
        return currentState();
      }
      if (!isStrictlyNewerVersion(
        candidateVersion: verified.version,
        candidateBuild: verified.buildNumber,
        currentVersion: currentVersion,
        currentBuild: currentBuild,
      )) {
        _savePersistedFloor();
        _clearPendingManifest();
        _phase = UpdatePhase.upToDate;
        return currentState();
      }
      // Advance persisted freshness floor once the signed newer manifest is accepted.
      if (_lastAcceptedVersion == null ||
          _lastAcceptedBuild == null ||
          isStrictlyNewerVersion(
            candidateVersion: verified.version,
            candidateBuild: verified.buildNumber,
            currentVersion: _lastAcceptedVersion!,
            currentBuild: _lastAcceptedBuild!,
          ) ||
          (_lastAcceptedSha256 == null &&
              verified.version == _lastAcceptedVersion &&
              verified.buildNumber == _lastAcceptedBuild)) {
        _lastAcceptedVersion = verified.version;
        _lastAcceptedBuild = verified.buildNumber;
        _lastAcceptedSha256 = verified.sha256.toLowerCase();
      }
      // P1 #12: Honor persisted 24h "remind later" ONLY for background checks
      // on the same reminded version. Newer versions or manual checks still surface.
      if (background && isReminderSuppressed(verified.version)) {
        _savePersistedFloor();
        _clearPendingManifest();
        _error = null;
        _phase = UpdatePhase.idle;
        return currentState();
      }
      if (_remindedVersion != null &&
          (_remindedVersion != verified.version || !reminderActive)) {
        _remindedVersion = null;
        _remindedUntilUtc = null;
      }
      _savePersistedFloor();
      _manifest = verified;
      _packageUrl = raw['package_url'] as String?;
      _phase = UpdatePhase.available;
      return currentState();
    } catch (e) {
      if (epoch != _opEpoch) return currentState();
      _clearPendingManifest();
      _phase = UpdatePhase.failed;
      _error = '$e';
      return currentState();
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<UpdateUiState> downloadAndVerify() async {
    if (_installing) {
      throw const UpdateInstallBusyException('正在准备安装更新，请勿重复下载。');
    }
    if (_stateCorrupted) {
      _clearPendingManifest();
      _phase = UpdatePhase.failed;
      _error ??= '本地更新防重放状态文件已损坏，已阻止下载。';
      return currentState();
    }
    if (_phase != UpdatePhase.available && _phase != UpdatePhase.failed) {
      throw StateError('当前状态（${_phase.name}）不允许发起下载，请先检查更新。');
    }
    final epoch = ++_opEpoch;
    final manifest = _manifest;
    final pkgUrl = _packageUrl;
    if (manifest == null || !manifest.signatureVerified || pkgUrl == null) {
      _clearPendingManifest();
      _phase = UpdatePhase.failed;
      _error = '更新清单未通过验签或已过期，已阻止下载。';
      return currentState();
    }
    _deleteTempPackage();
    _phase = UpdatePhase.downloading;
    _progress = 0;
    _error = null;
    try {
      final dir = Directory(
        p.join(Directory.systemTemp.path, 'astralis_updates'),
      );
      dir.createSync(recursive: true);
      final file = File(
        p.join(
          dir.path,
          'astralis-${manifest.version}-e$epoch-${DateTime.now().microsecondsSinceEpoch}.zip',
        ),
      );
      final downloaded = await downloadAndVerifyPackage(
        url: Uri.parse(pkgUrl),
        targetFile: file,
        expectedSize: manifest.sizeBytes,
        expectedSha256: manifest.sha256,
        isCancelled: () => epoch != _opEpoch,
        onProgress: (v) {
          if (epoch == _opEpoch) _progress = v;
        },
      );
      if (epoch != _opEpoch) {
        try {
          if (downloaded.existsSync()) downloaded.deleteSync();
        } catch (_) {}
        return currentState();
      }
      _verifiedPackage = downloaded;
      _verifiedPackageManifest = manifest;
      _progress = 1;
      _phase = UpdatePhase.readyToInstall;
      return currentState();
    } catch (e) {
      if (epoch != _opEpoch) return currentState();
      _deleteTempPackage();
      _phase = UpdatePhase.failed;
      _error = '$e';
      return currentState();
    }
  }

  @override
  Future<void> launchInstallerAndExit() async {
    if (_installing) {
      throw const UpdateInstallBusyException();
    }
    if (_stateCorrupted) {
      throw StateError('本地更新防重放状态文件已损坏，已阻止安装。');
    }
    final pkg = _verifiedPackage;
    final manifest = _manifest;
    final pkgManifest = _verifiedPackageManifest;
    final epoch = _opEpoch;
    final expectedChannel = _channel;
    if (_phase != UpdatePhase.readyToInstall ||
        pkg == null ||
        !pkg.existsSync() ||
        manifest == null ||
        pkgManifest == null ||
        !manifest.signatureVerified) {
      throw StateError('尚未准备好已校验的安装包。');
    }
    if ((expectedChannel == UpdateChannel.stable &&
            manifest.channel != UpdateChannel.stable) ||
        pkgManifest.version != manifest.version ||
        pkgManifest.buildNumber != manifest.buildNumber ||
        pkgManifest.sha256 != manifest.sha256 ||
        pkgManifest.sizeBytes != manifest.sizeBytes) {
      throw StateError('安装包与当前更新清单不一致，请重新检查并下载更新。');
    }
    _installing = true;
    var calledBeforeInstall = false;
    try {
      // P0 #4: Acquire barrier & drain ALL already-entered mutations/account
      // switches FIRST before capturing Store or starting SHA/backup.
      // Drain timeout MUST throw and abort install (never swallowed).
      if (onBeforeInstall != null) {
        calledBeforeInstall = true;
        await onBeforeInstall!();
      }

      // Capture Store & active root ONLY AFTER barrier is held and drained.
      final s = store;
      if (s == null) {
        throw StateError('当前账户已锁定或不可用，已中止安装。');
      }

      final actualSize = pkg.lengthSync();
      if (actualSize != manifest.sizeBytes) {
        throw StateError('安装包安装前完整性复核失败：文件大小不一致，已中止安装。');
      }
      final actualDigest = (await crypto.sha256.bind(pkg.openRead()).first)
          .toString()
          .toLowerCase();
      if (actualDigest != manifest.sha256.toLowerCase()) {
        throw StateError('安装包安装前完整性复核失败：SHA-256 不一致，已中止安装。');
      }
      if (epoch != _opEpoch ||
          _channel != expectedChannel ||
          _phase != UpdatePhase.readyToInstall ||
          !identical(_manifest, manifest) ||
          !identical(_verifiedPackage, pkg)) {
        throw StateError('校验期间更新状态已发生变化，已中止安装，请重新核对。');
      }
      final appDir = File(Platform.resolvedExecutable).parent;
      final appCanon = p.canonicalize(appDir.path);
      final dataCanon = p.canonicalize(s.dataRoot.rootDir.path);
      final portableDir = DataRoot.portableDirectory(
        File(Platform.resolvedExecutable),
      );
      final sameLevelPortable =
          File(p.join(appDir.path, 'portable.flag')).existsSync() ||
          Directory(p.join(appDir.path, 'userdata')).existsSync() ||
          p.equals(dataCanon, appCanon) ||
          p.isWithin(appCanon, dataCanon) ||
          (portableDir != null &&
              p.isWithin(appCanon, p.canonicalize(portableDir.path)));
      if (sameLevelPortable) {
        throw StateError(
          '检测到便携用户数据位于程序目录内部，已阻止整目录替换。请将 portable.flag 与 userdata/ 放在程序目录上一级或使用独立安装目录后再更新。',
        );
      }
      final updaterExe = File(p.join(appDir.path, 'updater.exe'));
      if (!updaterExe.existsSync()) {
        throw StateError('未找到独立安装器 updater.exe。');
      }
      final freeAppBytes = getAvailableDiskBytes(appDir);
      final minInstallFree = manifest.sizeBytes * 2 + 64 * 1024 * 1024;
      if (freeAppBytes != null && freeAppBytes < minInstallFree) {
        final needMb = (minInstallFree / (1024 * 1024)).ceil();
        final haveMb = (freeAppBytes / (1024 * 1024)).floor();
        throw StateError('程序目录所在磁盘剩余空间不足（至少需要 $needMb MB，当前可用 $haveMb MB）。');
      }

      // Re-verify active Store identity and barrier immediately before snapshots.
      if (!identical(store, s)) {
        throw StateError('备份前检测到活动账户已切换，已中止安装以保护数据。');
      }
      assertInstallBarrierHeld?.call();

      // Create and integrity-verify consistent VACUUM INTO pre-update snapshots
      // for ALL local profiles (including inactive/other accounts).
      final ts = DateTime.now().microsecondsSinceEpoch;
      final profileRoots = <String, DataRoot>{};
      final activeRoot = s.dataRoot;
      profileRoots[p.canonicalize(activeRoot.dbFile.path)] = activeRoot;
      if (allProfileRootsProvider != null) {
        for (final pr in allProfileRootsProvider!()) {
          if (pr.dbFile.existsSync()) {
            profileRoots[p.canonicalize(pr.dbFile.path)] = pr;
          }
        }
      }
      for (final targetRoot in profileRoots.values) {
        if (!targetRoot.dbFile.existsSync()) continue;
        targetRoot.backupsDir.createSync(recursive: true);
        final snap = File(
          p.join(
            targetRoot.backupsDir.path,
            'pre-update-$currentVersion-v${Store.schemaVersion}-$ts.sqlite3',
          ),
        );
        if (p.canonicalize(targetRoot.dbFile.path) ==
            p.canonicalize(activeRoot.dbFile.path)) {
          s.snapshot(snap);
        } else {
          final roDb = sqlite3.open(
            targetRoot.dbFile.path,
            mode: OpenMode.readOnly,
          );
          try {
            roDb.execute("VACUUM INTO '${snap.path.replaceAll("'", "''")}'");
          } finally {
            roDb.close();
          }
        }
        if (!_verifyDbIntegrity(snap)) {
          try {
            if (snap.existsSync()) snap.deleteSync();
          } catch (_) {}
          throw StateError('升级前数据库备份未通过完整性校验，已中止安装以保护数据。');
        }
      }

      final backupDir = Directory(p.join(appDir.parent.path, 'app_prev'));
      final logFile = File(p.join(s.dataRoot.backupsDir.path, 'update.log'));
      final resultFile = File(
        p.join(s.dataRoot.backupsDir.path, 'last_update_result.json'),
      );
      final tempUpdater = File(
        p.join(Directory.systemTemp.path, 'astralis_updater_$ts.exe'),
      );
      updaterExe.copySync(tempUpdater.path);
      final pidList = [
        pid,
        if (shellPid != null && shellPid! > 0) shellPid!,
      ].join(',');
      final launchArgs = <String>[
        '--pids',
        pidList,
        '--app-dir',
        appDir.path,
        '--pkg',
        pkg.path,
        '--expected-sha256',
        manifest.sha256.toLowerCase(),
        '--expected-size',
        '${manifest.sizeBytes}',
        '--expected-version',
        manifest.version,
        '--expected-build',
        '${manifest.buildNumber}',
        '--expected-schema',
        '${manifest.schemaVersion}',
        '--backup-dir',
        backupDir.path,
        '--launch-exe',
        launchExe,
        '--log',
        logFile.path,
        '--result-file',
        resultFile.path,
        if (ownerId != null && ownerId!.isNotEmpty) ...['--owner-id', ownerId!],
      ];
      await Process.start(
        tempUpdater.path,
        launchArgs,
        mode: ProcessStartMode.detached,
        workingDirectory: Directory.systemTemp.path,
      );
      onExitRequested?.call();
    } catch (_) {
      _installing = false;
      if (calledBeforeInstall && onInstallFailed != null) {
        try {
          await onInstallFailed!();
        } catch (_) {}
      }
      rethrow;
    }
  }

  @override
  Future<void> remindLater() async {
    _opEpoch++;
    if (_manifest != null) {
      _remindedVersion = _manifest!.version;
      _remindedUntilUtc = _nowUtc().add(const Duration(hours: 24));
      try {
        _savePersistedFloor();
      } catch (_) {}
    }
    _clearPendingManifest();
    _error = null;
    _phase = UpdatePhase.idle;
  }

  @override
  Future<void> restoreSnapshotPreservingNewCopy(
    RollbackDbConflict conflict,
  ) async {
    if (onRestoreSnapshot != null) {
      await onRestoreSnapshot!(conflict);
      return;
    }
    final root = dataRoot ?? store?.dataRoot;
    if (root == null) {
      throw StateError('未指定数据目录。');
    }
    await restoreSnapshotPreservingNewCopyImpl(
      root,
      conflict,
      lockRoot: lockRoot,
    );
  }
}

typedef VoidCallback = void Function();
