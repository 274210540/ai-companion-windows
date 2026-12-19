import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Structured character card parsed from SillyTavern V1/V2/V3 PNG or JSON.
class ImportedRpCard {
  const ImportedRpCard({
    required this.name,
    required this.specVersion,
    this.description = '',
    this.personality = '',
    this.scenario = '',
    this.firstMes = '',
    this.mesExample = '',
    this.systemPrompt = '',
    this.postHistoryInstructions = '',
    this.alternateGreetings = const [],
    this.tags = const [],
    this.rawExtensions = const {},
    this.avatarBytes,
    this.characterBook,
  });

  final String name;

  /// `'v1'`, `'v2'`, `'v3'`, or `'native'`.
  final String specVersion;
  final String description;
  final String personality;
  final String scenario;
  final String firstMes;
  final String mesExample;
  final String systemPrompt;
  final String postHistoryInstructions;
  final List<String> alternateGreetings;
  final List<String> tags;

  /// Preserved unknown fields & `extensions` so round-trip exports never drop data.
  final Map<String, Object?> rawExtensions;

  /// Original PNG bytes when imported from a PNG card.
  final Uint8List? avatarBytes;

  /// Embedded `character_book`, if present inside the card.
  final ImportedWorldbook? characterBook;
}

class ImportedWorldbookEntry {
  const ImportedWorldbookEntry({
    required this.title,
    required this.keys,
    required this.secondaryKeys,
    required this.content,
    this.constant = false,
    this.enabled = true,
    this.priority = 100,
    this.insertionOrder = 100,
    this.position = 'before_char',
    this.depth = 4,
  });

  final String title;
  final List<String> keys;
  final List<String> secondaryKeys;
  final String content;
  final bool constant;
  final bool enabled;
  final int priority;
  final int insertionOrder;
  final String position;
  final int depth;
}

class ImportedWorldbook {
  const ImportedWorldbook({
    required this.name,
    this.description = '',
    this.scanDepth = 6,
    this.tokenBudget = 1500,
    this.entries = const [],
  });

  final String name;
  final String description;
  final int scanDepth;
  final int tokenBudget;
  final List<ImportedWorldbookEntry> entries;
}

/// Pure-Dart SillyTavern V1/V2/V3 PNG (`tEXt`/`iTXt` `ccv3`/`chara`) & JSON codec.
class RpCardCodec {
  const RpCardCodec._();

  static const _pngSignature = <int>[137, 80, 78, 71, 13, 10, 26, 10];
  static const _knownDataKeys = <String>{
    'name',
    'description',
    'personality',
    'scenario',
    'first_mes',
    'mes_example',
    'system_prompt',
    'post_history_instructions',
    'alternate_greetings',
    'tags',
    'character_book',
    'extensions',
  };

  static ImportedRpCard parseFile(String filePath) {
    final file = File(filePath);
    if (!file.existsSync()) {
      throw FormatException('未找到角色卡文件：$filePath');
    }
    final bytes = file.readAsBytesSync();
    if (_looksLikePng(bytes)) {
      return parsePngBytes(bytes);
    }
    return parseJsonString(utf8.decode(bytes));
  }

  static bool _looksLikePng(Uint8List bytes) {
    if (bytes.length < 8) return false;
    for (var i = 0; i < 8; i++) {
      if (bytes[i] != _pngSignature[i]) return false;
    }
    return true;
  }

  /// Parses a PNG file containing SillyTavern `ccv3` (preferred) or `chara`
  /// Base64 JSON metadata inside `tEXt` or uncompressed `iTXt` chunks.
  static ImportedRpCard parsePngBytes(Uint8List bytes) {
    if (!_looksLikePng(bytes)) {
      throw const FormatException('文件不是有效的 PNG 图像。');
    }
    final metadata = <String, String>{};
    var offset = 8;
    while (offset + 8 <= bytes.length) {
      final length = _readUint32(bytes, offset);
      final type = ascii.decode(bytes.sublist(offset + 4, offset + 8));
      final dataStart = offset + 8;
      final dataEnd = dataStart + length;
      if (dataEnd + 4 > bytes.length) {
        throw const FormatException('PNG 数据块长度损坏。');
      }
      if (type == 'tEXt' || type == 'iTXt') {
        final chunk = bytes.sublist(dataStart, dataEnd);
        final parsed = type == 'tEXt' ? _decodeTextChunk(chunk) : _decodeITxtChunk(chunk);
        if (parsed != null) {
          final key = parsed.$1.toLowerCase();
          if (key == 'ccv3' || key == 'chara') {
            metadata[key] = parsed.$2;
          }
        }
      }
      offset = dataEnd + 4; // skip CRC
      if (type == 'IEND') break;
    }
    final payload = metadata['ccv3'] ?? metadata['chara'];
    if (payload == null || payload.trim().isEmpty) {
      throw const FormatException('PNG 中未找到 chara 或 ccv3 角色卡元数据。');
    }
    final normalized = payload.replaceAll(RegExp(r'\s+'), '');
    final jsonBytes = base64Decode(base64.normalize(normalized));
    final jsonText = utf8.decode(jsonBytes);
    return parseJsonString(jsonText, avatarBytes: bytes);
  }

  static (String, String)? _decodeTextChunk(Uint8List data) {
    final sep = data.indexOf(0);
    if (sep <= 0) return null;
    final key = latin1.decode(data.sublist(0, sep));
    final value = utf8.decode(data.sublist(sep + 1), allowMalformed: true);
    return (key, value);
  }

  static (String, String)? _decodeITxtChunk(Uint8List data) {
    final kwEnd = data.indexOf(0);
    if (kwEnd <= 0 || kwEnd + 3 > data.length) return null;
    final key = latin1.decode(data.sublist(0, kwEnd));
    final compressionFlag = data[kwEnd + 1];
    if (compressionFlag != 0) {
      // Compressed iTXt (rare for SillyTavern) is inflated with zlib.
      final langEnd = data.indexOf(0, kwEnd + 3);
      if (langEnd < 0) return null;
      final transEnd = data.indexOf(0, langEnd + 1);
      if (transEnd < 0) return null;
      final compressed = data.sublist(transEnd + 1);
      try {
        final raw = zlib.decode(compressed);
        return (key, utf8.decode(raw, allowMalformed: true));
      } catch (_) {
        return null;
      }
    }
    final langEnd = data.indexOf(0, kwEnd + 3);
    if (langEnd < 0) return null;
    final transEnd = data.indexOf(0, langEnd + 1);
    if (transEnd < 0) return null;
    final value = utf8.decode(data.sublist(transEnd + 1), allowMalformed: true);
    return (key, value);
  }

  static ImportedRpCard parseJsonString(
    String rawJson, {
    Uint8List? avatarBytes,
  }) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map) {
      throw const FormatException('角色卡 JSON 顶层必须是对象。');
    }
    final root = Map<String, Object?>.from(decoded);
    final specRaw = (root['spec'] as String? ?? '').toLowerCase();
    final hasData = root['data'] is Map;

    String specVersion = 'v1';
    Map<String, Object?> data;
    final rawExt = <String, Object?>{};

    if (hasData) {
      data = Map<String, Object?>.from(root['data'] as Map);
      if (specRaw.contains('v3')) {
        specVersion = 'v3';
      } else {
        specVersion = 'v2';
      }
      // Preserve unknown top-level wrapper fields (e.g., spec_version, custom keys).
      for (final entry in root.entries) {
        if (entry.key == 'data' || entry.key == 'spec') continue;
        if (entry.key == 'spec_version') continue;
        rawExt['__root__${entry.key}'] = entry.value;
      }
    } else {
      data = root;
      specVersion = 'v1';
    }

    // Preserve unknown keys inside data + extensions verbatim.
    for (final entry in data.entries) {
      if (!_knownDataKeys.contains(entry.key)) {
        rawExt[entry.key] = entry.value;
      }
    }
    if (data['extensions'] is Map) {
      rawExt['extensions'] = Map<String, Object?>.from(
        data['extensions'] as Map,
      );
    }

    final name = _str(data['name']).trim();
    if (name.isEmpty) {
      throw const FormatException('角色卡缺少 name 字段。');
    }

    ImportedWorldbook? book;
    if (data['character_book'] is Map) {
      book = _parseCharacterBook(
        Map<String, Object?>.from(data['character_book'] as Map),
        fallbackName: '$name 的世界书',
      );
    }

    return ImportedRpCard(
      name: name,
      specVersion: specVersion,
      description: _str(data['description']),
      personality: _str(data['personality']),
      scenario: _str(data['scenario']),
      firstMes: _str(data['first_mes']),
      mesExample: _str(data['mes_example']),
      systemPrompt: _str(data['system_prompt']),
      postHistoryInstructions: _str(data['post_history_instructions']),
      alternateGreetings: _strList(data['alternate_greetings']),
      tags: _strList(data['tags']),
      rawExtensions: rawExt,
      avatarBytes: avatarBytes,
      characterBook: book,
    );
  }

  static ImportedWorldbook _parseCharacterBook(
    Map<String, Object?> book, {
    required String fallbackName,
  }) {
    final entriesRaw = book['entries'];
    final entries = <ImportedWorldbookEntry>[];
    if (entriesRaw is List) {
      for (final item in entriesRaw) {
        if (item is! Map) continue;
        final m = Map<String, Object?>.from(item);
        final content = _str(m['content']);
        if (content.trim().isEmpty) continue;
        final keys = _strList(m['keys'].runtimeType == Null ? m['key'] : m['keys']);
        final secKeys = _strList(
          m['secondary_keys'].runtimeType == Null
              ? m['keysecondary']
              : m['secondary_keys'],
        );
        final posRaw = _str(m['position']);
        final pos = switch (posRaw) {
          'after_char' => 'after_char',
          'before_history' => 'before_history',
          'depth' || 'at_depth' => 'depth',
          _ => 'before_char',
        };
        final enabled = m['enabled'] is bool
            ? (m['enabled'] as bool)
            : (m['disable'] is bool ? !(m['disable'] as bool) : true);
        entries.add(
          ImportedWorldbookEntry(
            title: _str(m['comment']).trim().isNotEmpty
                ? _str(m['comment']).trim()
                : (_str(m['name']).trim().isNotEmpty
                      ? _str(m['name']).trim()
                      : (keys.isNotEmpty ? keys.first : '未命名条目')),
            keys: keys,
            secondaryKeys: secKeys,
            content: content,
            constant: m['constant'] == true || m['constant'] == 1,
            enabled: enabled,
            priority: _int(m['priority'], 100),
            insertionOrder: _int(m['insertion_order'] ?? m['order'], 100),
            position: pos,
            depth: _int(m['depth'], 4),
          ),
        );
      }
    }
    final name = _str(book['name']).trim();
    return ImportedWorldbook(
      name: name.isEmpty ? fallbackName : name,
      description: _str(book['description']),
      scanDepth: _int(book['scan_depth'], 6).clamp(1, 64),
      tokenBudget: _int(book['token_budget'], 1500).clamp(128, 16000),
      entries: entries,
    );
  }

  /// Exports a card losslessly to SillyTavern V2/V3 JSON string.
  static String exportToJson(
    ImportedRpCard card, {
    bool asV3 = false,
  }) {
    final data = <String, Object?>{
      'name': card.name,
      'description': card.description,
      'personality': card.personality,
      'scenario': card.scenario,
      'first_mes': card.firstMes,
      'mes_example': card.mesExample,
      'system_prompt': card.systemPrompt,
      'post_history_instructions': card.postHistoryInstructions,
      'alternate_greetings': card.alternateGreetings,
      'tags': card.tags,
      if (card.characterBook != null)
        'character_book': {
          'name': card.characterBook!.name,
          'description': card.characterBook!.description,
          'scan_depth': card.characterBook!.scanDepth,
          'token_budget': card.characterBook!.tokenBudget,
          'entries': [
            for (final e in card.characterBook!.entries)
              {
                'comment': e.title,
                'keys': e.keys,
                'secondary_keys': e.secondaryKeys,
                'content': e.content,
                'constant': e.constant,
                'enabled': e.enabled,
                'priority': e.priority,
                'insertion_order': e.insertionOrder,
                'position': e.position,
                'depth': e.depth,
              },
          ],
        },
    };
    final rootExtras = <String, Object?>{};
    for (final entry in card.rawExtensions.entries) {
      if (entry.key.startsWith('__root__')) {
        rootExtras[entry.key.substring(8)] = entry.value;
      } else {
        data[entry.key] = entry.value;
      }
    }
    final useV3 = asV3 || card.specVersion == 'v3';
    final root = <String, Object?>{
      'spec': useV3 ? 'chara_card_v3' : 'chara_card_v2',
      'spec_version': useV3 ? '3.0' : '2.0',
      ...rootExtras,
      'data': data,
    };
    return const JsonEncoder.withIndent('  ').convert(root);
  }

  /// Embeds card JSON into PNG `tEXt` chunks (`ccv3` and `chara`), stripping
  /// any prior `chara`/`ccv3` chunks so round-trips stay clean.
  static Uint8List exportToPng(
    Uint8List basePngBytes,
    ImportedRpCard card,
  ) {
    if (!_looksLikePng(basePngBytes)) {
      throw const FormatException('目标底图不是有效的 PNG 文件。');
    }
    final out = BytesBuilder(copy: false);
    out.add(_pngSignature);
    var offset = 8;
    Uint8List? iendChunk;
    while (offset + 8 <= basePngBytes.length) {
      final length = _readUint32(basePngBytes, offset);
      final type = ascii.decode(basePngBytes.sublist(offset + 4, offset + 8));
      final totalLen = 8 + length + 4;
      if (offset + totalLen > basePngBytes.length) break;
      final fullChunk = basePngBytes.sublist(offset, offset + totalLen);
      offset += totalLen;

      if (type == 'tEXt' || type == 'iTXt') {
        final payload = fullChunk.sublist(8, 8 + length);
        final sep = payload.indexOf(0);
        if (sep > 0) {
          final kw = latin1.decode(payload.sublist(0, sep)).toLowerCase();
          if (kw == 'chara' || kw == 'ccv3') {
            continue; // replace old metadata chunk
          }
        }
      }
      if (type == 'IEND') {
        iendChunk = fullChunk;
        break;
      }
      out.add(fullChunk);
    }

    final v2B64 = base64Encode(utf8.encode(exportToJson(card, asV3: false)));
    out.add(_buildTextChunk('chara', v2B64));
    if (card.specVersion == 'v3') {
      final v3B64 = base64Encode(utf8.encode(exportToJson(card, asV3: true)));
      out.add(_buildTextChunk('ccv3', v3B64));
    }
    out.add(iendChunk ?? _buildChunk('IEND', Uint8List(0)));
    return out.toBytes();
  }

  /// Creates a valid 1×1 transparent PNG for test or text-only PNG export.
  static Uint8List buildMinimalPng() => base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  );

  static Uint8List _buildTextChunk(String keyword, String text) {
    final data = BytesBuilder(copy: false)
      ..add(latin1.encode(keyword))
      ..addByte(0)
      ..add(latin1.encode(text));
    return _buildChunk('tEXt', data.toBytes());
  }

  static Uint8List _buildChunk(String type, Uint8List data) {
    final typeBytes = ascii.encode(type);
    final crcInput = BytesBuilder(copy: false)
      ..add(typeBytes)
      ..add(data);
    final crc = _crc32(crcInput.toBytes());
    final header = ByteData(4)..setUint32(0, data.length, Endian.big);
    final footer = ByteData(4)..setUint32(0, crc, Endian.big);
    final chunk = BytesBuilder(copy: false)
      ..add(header.buffer.asUint8List())
      ..add(typeBytes)
      ..add(data)
      ..add(footer.buffer.asUint8List());
    return chunk.toBytes();
  }

  static int _readUint32(Uint8List bytes, int offset) =>
      ByteData.sublistView(bytes, offset, offset + 4).getUint32(0, Endian.big);

  static int _crc32(Uint8List bytes) {
    var crc = 0xFFFFFFFF;
    for (final b in bytes) {
      crc ^= b;
      for (var i = 0; i < 8; i++) {
        final mask = -(crc & 1);
        crc = (crc >> 1) ^ (0xEDB88320 & mask);
      }
    }
    return (~crc) & 0xFFFFFFFF;
  }

  static String _str(Object? v) => v is String ? v : (v == null ? '' : '$v');

  static int _int(Object? v, int fallback) =>
      v is int ? v : (v is num ? v.toInt() : int.tryParse('$v') ?? fallback);

  static List<String> _strList(Object? v) {
    if (v is List) {
      return [
        for (final item in v)
          if (item != null && '$item'.trim().isNotEmpty) '$item'.trim(),
      ];
    }
    if (v is String && v.trim().isNotEmpty) {
      return [
        for (final part in v.split(','))
          if (part.trim().isNotEmpty) part.trim(),
      ];
    }
    return const [];
  }
}
