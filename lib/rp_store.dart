part of 'store.dart';

const _rpWorkshopSchema = '''
CREATE TABLE IF NOT EXISTS rp_characters (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  spec_version TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  personality TEXT NOT NULL DEFAULT '',
  scenario TEXT NOT NULL DEFAULT '',
  first_mes TEXT NOT NULL DEFAULT '',
  mes_example TEXT NOT NULL DEFAULT '',
  system_prompt TEXT NOT NULL DEFAULT '',
  post_history_instructions TEXT NOT NULL DEFAULT '',
  alternate_greetings_json TEXT NOT NULL DEFAULT '[]',
  tags_json TEXT NOT NULL DEFAULT '[]',
  avatar_path TEXT,
  raw_extensions_json TEXT NOT NULL DEFAULT '{}',
  created INTEGER NOT NULL,
  updated INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS rp_worldbooks (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  scan_depth INTEGER NOT NULL DEFAULT 6,
  token_budget INTEGER NOT NULL DEFAULT 1500,
  created INTEGER NOT NULL,
  updated INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS rp_worldbook_entries (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  worldbook_id INTEGER NOT NULL REFERENCES rp_worldbooks(id) ON DELETE CASCADE,
  title TEXT NOT NULL DEFAULT '',
  keys_json TEXT NOT NULL DEFAULT '[]',
  secondary_keys_json TEXT NOT NULL DEFAULT '[]',
  content TEXT NOT NULL,
  constant INTEGER NOT NULL DEFAULT 0 CHECK(constant IN (0,1)),
  enabled INTEGER NOT NULL DEFAULT 1 CHECK(enabled IN (0,1)),
  priority INTEGER NOT NULL DEFAULT 100,
  insertion_order INTEGER NOT NULL DEFAULT 100,
  position TEXT NOT NULL DEFAULT 'before_char',
  depth INTEGER NOT NULL DEFAULT 4
);

CREATE TABLE IF NOT EXISTS rp_presets (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  params_json TEXT NOT NULL DEFAULT '{}',
  prompts_json TEXT NOT NULL DEFAULT '[]',
  created INTEGER NOT NULL,
  updated INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS rp_personas (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  avatar_path TEXT,
  created INTEGER NOT NULL,
  updated INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS session_rp_bindings (
  session_id INTEGER PRIMARY KEY REFERENCES sessions(id) ON DELETE CASCADE,
  character_id INTEGER REFERENCES rp_characters(id) ON DELETE SET NULL,
  worldbook_id INTEGER REFERENCES rp_worldbooks(id) ON DELETE SET NULL,
  preset_id INTEGER REFERENCES rp_presets(id) ON DELETE SET NULL,
  persona_id INTEGER REFERENCES rp_personas(id) ON DELETE SET NULL,
  pin_mode TEXT NOT NULL DEFAULT 'pinned' CHECK(pin_mode IN ('pinned','follow_global')),
  pinned_snapshot_json TEXT,
  allow_shared_memory INTEGER NOT NULL DEFAULT 0 CHECK(allow_shared_memory IN (0,1)),
  allow_tools INTEGER NOT NULL DEFAULT 0 CHECK(allow_tools = 0),
  created INTEGER NOT NULL,
  updated INTEGER NOT NULL
);
''';

const _rpVariablesSchema = '''
CREATE TABLE IF NOT EXISTS rp_var_schemas (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  character_id INTEGER REFERENCES rp_characters(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  definition_json TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS rp_var_states (
  session_id INTEGER PRIMARY KEY REFERENCES sessions(id) ON DELETE CASCADE,
  state_json TEXT NOT NULL DEFAULT '{}',
  updated INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS rp_var_snapshots (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
  turn_id INTEGER NOT NULL,
  state_json TEXT NOT NULL,
  diff_json TEXT NOT NULL,
  label TEXT,
  created INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS rp_story_summaries (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
  from_turn_id INTEGER NOT NULL,
  to_turn_id INTEGER NOT NULL,
  summary TEXT NOT NULL,
  created INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS rp_branches (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  parent_session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
  branch_session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
  fork_turn_id INTEGER NOT NULL,
  title TEXT NOT NULL,
  created INTEGER NOT NULL
);
''';

void _upgradeRpWorkshop(Database db) => db.execute(_rpWorkshopSchema);
void _upgradeRpVariables(Database db) => db.execute(_rpVariablesSchema);

extension RpStoreExtension on Store {
  static const _stagePartnerName = '剧本舞台';

  // ---------------- Binding queries ----------------
  bool isRpSession(int sessionId) => _db
      .select(
        'SELECT 1 FROM session_rp_bindings WHERE session_id = ? LIMIT 1',
        [sessionId],
      )
      .isNotEmpty;

  Record? rpBinding(int sessionId) => _db
      .select('SELECT * FROM session_rp_bindings WHERE session_id = ?', [
        sessionId,
      ])
      .firstOrNull;

  Set<int> rpSessionIds() => {
    for (final row in _db.select('SELECT session_id FROM session_rp_bindings'))
      row['session_id'] as int,
  };

  // ---------------- Character CRUD ----------------
  List<Record> rpCharacters() => List<Record>.from(
    _db.select('SELECT * FROM rp_characters ORDER BY updated DESC, id DESC'),
  );

  Record? rpCharacter(int id) =>
      _db.select('SELECT * FROM rp_characters WHERE id = ?', [id]).firstOrNull;

  int saveRpCharacter(
    ImportedRpCard card, {
    int? id,
    String? avatarFileName,
  }) {
    final now = _now;
    if (id == null) {
      _db.execute(
        '''INSERT INTO rp_characters(
          name, spec_version, description, personality, scenario, first_mes,
          mes_example, system_prompt, post_history_instructions,
          alternate_greetings_json, tags_json, avatar_path, raw_extensions_json,
          created, updated
        ) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)''',
        [
          card.name.trim(),
          card.specVersion,
          card.description,
          card.personality,
          card.scenario,
          card.firstMes,
          card.mesExample,
          card.systemPrompt,
          card.postHistoryInstructions,
          jsonEncode(card.alternateGreetings),
          jsonEncode(card.tags),
          avatarFileName,
          jsonEncode(card.rawExtensions),
          now,
          now,
        ],
      );
      return _db.lastInsertRowId;
    }
    _db.execute(
      '''UPDATE rp_characters SET
        name=?, spec_version=?, description=?, personality=?, scenario=?,
        first_mes=?, mes_example=?, system_prompt=?, post_history_instructions=?,
        alternate_greetings_json=?, tags_json=?, avatar_path=COALESCE(?, avatar_path),
        raw_extensions_json=?, updated=?
        WHERE id=?''',
      [
        card.name.trim(),
        card.specVersion,
        card.description,
        card.personality,
        card.scenario,
        card.firstMes,
        card.mesExample,
        card.systemPrompt,
        card.postHistoryInstructions,
        jsonEncode(card.alternateGreetings),
        jsonEncode(card.tags),
        avatarFileName,
        jsonEncode(card.rawExtensions),
        now,
        id,
      ],
    );
    return id;
  }

  ImportedRpCard? exportRpCharacter(int id) {
    final row = rpCharacter(id);
    if (row == null) return null;
    final ext = row['raw_extensions_json'] as String? ?? '{}';
    final bookRows = _db.select(
      '''SELECT w.* FROM rp_worldbooks w
         INNER JOIN session_rp_bindings b ON b.worldbook_id = w.id
         WHERE b.character_id = ? LIMIT 1''',
      [id],
    );
    ImportedWorldbook? book;
    if (bookRows.isNotEmpty) {
      final w = bookRows.first;
      final wId = w['id'] as int;
      book = ImportedWorldbook(
        name: w['name'] as String,
        description: w['description'] as String,
        scanDepth: w['scan_depth'] as int,
        tokenBudget: w['token_budget'] as int,
        entries: [
          for (final e in rpWorldbookEntries(wId))
            ImportedWorldbookEntry(
              title: e.title,
              keys: e.keys,
              secondaryKeys: e.secondaryKeys,
              content: e.content,
              constant: e.constant,
              enabled: e.enabled,
              priority: e.priority,
              insertionOrder: e.insertionOrder,
              position: e.position,
              depth: e.depth,
            ),
        ],
      );
    }
    return ImportedRpCard(
      name: row['name'] as String,
      specVersion: row['spec_version'] as String,
      description: row['description'] as String,
      personality: row['personality'] as String,
      scenario: row['scenario'] as String,
      firstMes: row['first_mes'] as String,
      mesExample: row['mes_example'] as String,
      systemPrompt: row['system_prompt'] as String,
      postHistoryInstructions: row['post_history_instructions'] as String,
      alternateGreetings: List<String>.from(
        jsonDecode(row['alternate_greetings_json'] as String) as List,
      ),
      tags: List<String>.from(jsonDecode(row['tags_json'] as String) as List),
      rawExtensions: Map<String, Object?>.from(jsonDecode(ext) as Map),
      characterBook: book,
    );
  }

  // ---------------- Worldbook CRUD ----------------
  List<Record> rpWorldbooks() => List<Record>.from(
    _db.select('SELECT * FROM rp_worldbooks ORDER BY updated DESC, id DESC'),
  );

  Record? rpWorldbook(int id) =>
      _db.select('SELECT * FROM rp_worldbooks WHERE id = ?', [id]).firstOrNull;

  int saveRpWorldbook({
    int? id,
    required String name,
    String description = '',
    int scanDepth = 6,
    int tokenBudget = 1500,
  }) {
    final now = _now;
    if (id == null) {
      _db.execute(
        '''INSERT INTO rp_worldbooks(name, description, scan_depth, token_budget, created, updated)
           VALUES(?,?,?,?,?,?)''',
        [
          name.trim(),
          description,
          scanDepth.clamp(1, 64),
          tokenBudget.clamp(128, 16000),
          now,
          now,
        ],
      );
      return _db.lastInsertRowId;
    }
    _db.execute(
      '''UPDATE rp_worldbooks SET name=?, description=?, scan_depth=?, token_budget=?, updated=?
         WHERE id=?''',
      [
        name.trim(),
        description,
        scanDepth.clamp(1, 64),
        tokenBudget.clamp(128, 16000),
        now,
        id,
      ],
    );
    return id;
  }

  List<WorldbookEntryRecord> rpWorldbookEntries(int worldbookId) => [
    for (final r in _db.select(
      '''SELECT * FROM rp_worldbook_entries
         WHERE worldbook_id = ?
         ORDER BY constant DESC, priority DESC, insertion_order ASC, id ASC''',
      [worldbookId],
    ))
      WorldbookEntryRecord(
        id: r['id'] as int,
        title: r['title'] as String,
        keys: List<String>.from(jsonDecode(r['keys_json'] as String) as List),
        secondaryKeys: List<String>.from(
          jsonDecode(r['secondary_keys_json'] as String) as List,
        ),
        content: r['content'] as String,
        constant: r['constant'] == 1,
        enabled: r['enabled'] == 1,
        priority: r['priority'] as int,
        insertionOrder: r['insertion_order'] as int,
        position: r['position'] as String,
        depth: r['depth'] as int,
      ),
  ];

  int addRpWorldbookEntry(int worldbookId, ImportedWorldbookEntry entry) {
    _db.execute(
      '''INSERT INTO rp_worldbook_entries(
        worldbook_id, title, keys_json, secondary_keys_json, content,
        constant, enabled, priority, insertion_order, position, depth
      ) VALUES(?,?,?,?,?,?,?,?,?,?,?)''',
      [
        worldbookId,
        entry.title,
        jsonEncode(entry.keys),
        jsonEncode(entry.secondaryKeys),
        entry.content,
        entry.constant ? 1 : 0,
        entry.enabled ? 1 : 0,
        entry.priority,
        entry.insertionOrder,
        entry.position,
        entry.depth,
      ],
    );
    return _db.lastInsertRowId;
  }

  // ---------------- Preset & Persona CRUD ----------------
  List<Record> rpPresets() => List<Record>.from(
    _db.select('SELECT * FROM rp_presets ORDER BY updated DESC, id DESC'),
  );

  Record? rpPreset(int id) =>
      _db.select('SELECT * FROM rp_presets WHERE id = ?', [id]).firstOrNull;

  int saveRpPreset({
    int? id,
    required String name,
    Map<String, Object?> params = const {},
    List<Map<String, Object?>> prompts = const [],
  }) {
    final now = _now;
    if (id == null) {
      _db.execute(
        '''INSERT INTO rp_presets(name, params_json, prompts_json, created, updated)
           VALUES(?,?,?,?,?)''',
        [name.trim(), jsonEncode(params), jsonEncode(prompts), now, now],
      );
      return _db.lastInsertRowId;
    }
    _db.execute(
      '''UPDATE rp_presets SET name=?, params_json=?, prompts_json=?, updated=?
         WHERE id=?''',
      [name.trim(), jsonEncode(params), jsonEncode(prompts), now, id],
    );
    return id;
  }

  List<Record> rpPersonas() => List<Record>.from(
    _db.select('SELECT * FROM rp_personas ORDER BY updated DESC, id DESC'),
  );

  Record? rpPersona(int id) =>
      _db.select('SELECT * FROM rp_personas WHERE id = ?', [id]).firstOrNull;

  int saveRpPersona({
    int? id,
    required String name,
    String description = '',
    String? avatarPath,
  }) {
    final now = _now;
    if (id == null) {
      _db.execute(
        '''INSERT INTO rp_personas(name, description, avatar_path, created, updated)
           VALUES(?,?,?,?,?)''',
        [name.trim(), description, avatarPath, now, now],
      );
      return _db.lastInsertRowId;
    }
    _db.execute(
      '''UPDATE rp_personas SET name=?, description=?, avatar_path=COALESCE(?, avatar_path), updated=?
         WHERE id=?''',
      [name.trim(), description, avatarPath, now, id],
    );
    return id;
  }

  // ---------------- Deletion Guard ----------------
  int countFollowGlobalBindings(RpAssetKind kind, int assetId) {
    final col = _rpAssetColumn(kind);
    return _db
            .select(
              '''SELECT COUNT(*) FROM session_rp_bindings
                 WHERE $col = ? AND pin_mode = 'follow_global' ''',
              [assetId],
            )
            .single
            .values
            .single
        as int;
  }

  void deleteRpAsset(RpAssetKind kind, int id) {
    final count = countFollowGlobalBindings(kind, id);
    if (count > 0) {
      throw StateError(
        '该素材仍被 $count 个“跟随全局更新”的剧本会话引用，请先切换为固定快照或解绑后再删除。',
      );
    }
    final table = _rpAssetTable(kind);
    _db.execute('DELETE FROM $table WHERE id = ?', [id]);
  }

  String _rpAssetTable(RpAssetKind kind) => switch (kind) {
    RpAssetKind.character => 'rp_characters',
    RpAssetKind.worldbook => 'rp_worldbooks',
    RpAssetKind.preset => 'rp_presets',
    RpAssetKind.persona => 'rp_personas',
  };

  String _rpAssetColumn(RpAssetKind kind) => switch (kind) {
    RpAssetKind.character => 'character_id',
    RpAssetKind.worldbook => 'worldbook_id',
    RpAssetKind.preset => 'preset_id',
    RpAssetKind.persona => 'persona_id',
  };

  // ---------------- Import & Start Script Session ----------------
  List<RpVarDef> _defaultRpVarDefs() => const [
    RpVarDef(
      name: 'affection',
      type: 'int',
      defaultValue: 50,
      label: '好感度',
      min: 0,
      max: 100,
      hudKind: RpHudMetricKind.bar,
    ),
    RpVarDef(
      name: 'mood',
      type: 'string',
      defaultValue: '平静',
      label: '心情',
      hudKind: RpHudMetricKind.badge,
    ),
    RpVarDef(
      name: 'location',
      type: 'string',
      defaultValue: '初遇之地',
      label: '地点',
      hudKind: RpHudMetricKind.badge,
    ),
  ];

  void _ensureDefaultRpVarSchemas(
    int characterId, {
    Map<String, Object?> rawExtensions = const {},
  }) {
    if (rpVarSchemas(characterId).isNotEmpty) return;
    final candidates =
        rawExtensions['astralis_variables'] ?? rawExtensions['variables'];
    var seeded = 0;
    if (candidates is List) {
      for (final item in candidates) {
        if (item is Map) {
          try {
            final def = RpVarDef.fromJson(Map<String, Object?>.from(item));
            if (def.name.trim().isNotEmpty) {
              saveRpVarSchema(characterId, def);
              seeded++;
            }
          } catch (_) {}
        }
      }
    }
    if (seeded == 0) {
      for (final def in _defaultRpVarDefs()) {
        saveRpVarSchema(characterId, def);
      }
    }
  }

  ({int characterId, int? worldbookId, String name}) importRpCardFile(
    String filePath,
  ) {
    final card = RpCardCodec.parseFile(filePath);
    String? avatarFile;
    if (card.avatarBytes != null) {
      dataRoot.avatarsDir.createSync(recursive: true);
      final name = 'rp_${DateTime.now().microsecondsSinceEpoch}.png';
      File(
        p.join(dataRoot.avatarsDir.path, name),
      ).writeAsBytesSync(card.avatarBytes!);
      avatarFile = name;
    }
    late int charId;
    int? wbId;
    _transaction(() {
      charId = saveRpCharacter(card, avatarFileName: avatarFile);
      _ensureDefaultRpVarSchemas(charId, rawExtensions: card.rawExtensions);
      final book = card.characterBook;
      if (book != null && book.entries.isNotEmpty) {
        wbId = saveRpWorldbook(
          name: book.name,
          description: book.description,
          scanDepth: book.scanDepth,
          tokenBudget: book.tokenBudget,
        );
        for (final e in book.entries) {
          addRpWorldbookEntry(wbId!, e);
        }
      }
    });
    return (characterId: charId, worldbookId: wbId, name: card.name);
  }

  int _ensureStagePartnerId(int? preferredPartnerId) {
    if (preferredPartnerId != null && partner(preferredPartnerId) != null) {
      return preferredPartnerId;
    }
    final existing = partners();
    if (existing.isNotEmpty) return existing.first['id'] as int;
    return savePartner(null, {
      'name': _stagePartnerName,
      'description': '角色与剧本工坊统一承载伙伴（剧本会话已硬隔离电脑工具与现实记忆）。',
    });
  }

  int startRpSession({
    required int characterId,
    int? worldbookId,
    int? presetId,
    int? personaId,
    int? partnerId,
  }) {
    final character = rpCharacter(characterId);
    if (character == null) throw StateError('未找到指定角色卡。');
    final hostPartnerId = _ensureStagePartnerId(partnerId);
    final now = _now;
    final snapshot = _buildBindingSnapshot(
      characterId: characterId,
      worldbookId: worldbookId,
      presetId: presetId,
      personaId: personaId,
    );
    late int sessionId;
    _transaction(() {
      _db.execute('INSERT INTO sessions(partner_id, created) VALUES(?,?)', [
        hostPartnerId,
        now,
      ]);
      sessionId = _db.lastInsertRowId;
      _db.execute(
        '''INSERT INTO session_rp_bindings(
          session_id, character_id, worldbook_id, preset_id, persona_id,
          pin_mode, pinned_snapshot_json, allow_shared_memory, allow_tools,
          created, updated
        ) VALUES(?,?,?,?,?,'pinned',?,0,0,?,?)''',
        [
          sessionId,
          characterId,
          worldbookId,
          presetId,
          personaId,
          jsonEncode(snapshot),
          now,
          now,
        ],
      );
      final firstMes = (character['first_mes'] as String? ?? '').trim();
      if (firstMes.isNotEmpty) {
        _db.execute(
          '''INSERT INTO messages(session_id, turn_id, role, body, state, created)
             VALUES(?,1,'assistant',?,'complete',?)''',
          [sessionId, firstMes, now],
        );
      }
      _ensureDefaultRpVarSchemas(characterId);
      final schema = rpVarSchemas(characterId);
      final initState = <String, Object?>{
        for (final def in schema) def.name: def.defaultValue,
      };
      _db.execute(
        '''INSERT OR REPLACE INTO rp_var_states(session_id, state_json, updated)
           VALUES(?,?,?)''',
        [sessionId, jsonEncode(initState), now],
      );
      _db.execute(
        '''INSERT INTO rp_var_snapshots(session_id, turn_id, state_json, diff_json, label, created)
           VALUES(?,0,?,?,'初始状态',?)''',
        [
          sessionId,
          jsonEncode(initState),
          jsonEncode({'action': 'init'}),
          now,
        ],
      );
    });
    return sessionId;
  }

  Map<String, Object?> _buildBindingSnapshot({
    int? characterId,
    int? worldbookId,
    int? presetId,
    int? personaId,
  }) => {
    if (characterId != null) 'character': rpCharacter(characterId),
    if (worldbookId != null)
      'worldbook': {
        ...?rpWorldbook(worldbookId),
        'entries': [
          for (final e in rpWorldbookEntries(worldbookId))
            {
              'id': e.id,
              'title': e.title,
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
    if (presetId != null) 'preset': rpPreset(presetId),
    if (personaId != null) 'persona': rpPersona(personaId),
  };

  void setRpPinMode(int sessionId, RpPinMode mode) {
    final binding = rpBinding(sessionId);
    if (binding == null) return;
    final snapJson = mode == RpPinMode.pinned
        ? jsonEncode(
            _buildBindingSnapshot(
              characterId: binding['character_id'] as int?,
              worldbookId: binding['worldbook_id'] as int?,
              presetId: binding['preset_id'] as int?,
              personaId: binding['persona_id'] as int?,
            ),
          )
        : binding['pinned_snapshot_json'] as String?;
    _db.execute(
      '''UPDATE session_rp_bindings
         SET pin_mode = ?, pinned_snapshot_json = ?, updated = ?
         WHERE session_id = ?''',
      [
        mode == RpPinMode.pinned ? 'pinned' : 'follow_global',
        snapJson,
        _now,
        sessionId,
      ],
    );
  }

  void updateRpSessionAssets(
    int sessionId, {
    int? worldbookId,
    bool clearWorldbook = false,
    int? presetId,
    bool clearPreset = false,
    int? personaId,
    bool clearPersona = false,
  }) {
    final binding = rpBinding(sessionId);
    if (binding == null) return;
    final nextWb = clearWorldbook
        ? null
        : (worldbookId ?? binding['worldbook_id'] as int?);
    final nextPreset = clearPreset
        ? null
        : (presetId ?? binding['preset_id'] as int?);
    final nextPersona = clearPersona
        ? null
        : (personaId ?? binding['persona_id'] as int?);
    final pinMode = binding['pin_mode'] as String? ?? 'pinned';
    final snapJson = pinMode == 'pinned'
        ? jsonEncode(
            _buildBindingSnapshot(
              characterId: binding['character_id'] as int?,
              worldbookId: nextWb,
              presetId: nextPreset,
              personaId: nextPersona,
            ),
          )
        : binding['pinned_snapshot_json'] as String?;
    _db.execute(
      '''UPDATE session_rp_bindings
         SET worldbook_id = ?, preset_id = ?, persona_id = ?,
             pinned_snapshot_json = ?, updated = ?
         WHERE session_id = ?''',
      [nextWb, nextPreset, nextPersona, snapJson, _now, sessionId],
    );
  }

  void setRpAllowSharedMemory(int sessionId, bool allow) {
    _db.execute(
      'UPDATE session_rp_bindings SET allow_shared_memory = ?, updated = ? WHERE session_id = ?',
      [allow ? 1 : 0, _now, sessionId],
    );
  }

  /// Resolves the effective character / worldbook / preset / persona for a
  /// script session according to `pin_mode`.
  ({
    Record? character,
    Record? worldbook,
    List<WorldbookEntryRecord> entries,
    Record? preset,
    Record? persona,
    bool allowSharedMemory,
  })
  resolveRpContext(int sessionId) {
    final b = rpBinding(sessionId);
    if (b == null) {
      throw StateError('会话 $sessionId 不是剧本会话。');
    }
    final allowShared = b['allow_shared_memory'] == 1;
    if (b['pin_mode'] == 'pinned' && b['pinned_snapshot_json'] != null) {
      final snap = Map<String, Object?>.from(
        jsonDecode(b['pinned_snapshot_json'] as String) as Map,
      );
      final charRow = snap['character'] is Map
          ? Map<String, Object?>.from(snap['character'] as Map)
          : null;
      final wbRow = snap['worldbook'] is Map
          ? Map<String, Object?>.from(snap['worldbook'] as Map)
          : null;
      final entries = <WorldbookEntryRecord>[];
      if (wbRow != null && wbRow['entries'] is List) {
        for (final item in wbRow['entries'] as List) {
          if (item is! Map) continue;
          final m = Map<String, Object?>.from(item);
          entries.add(
            WorldbookEntryRecord(
              id: (m['id'] as num?)?.toInt() ?? 0,
              title: m['title'] as String? ?? '',
              keys: List<String>.from(m['keys'] as List? ?? const []),
              secondaryKeys: List<String>.from(
                m['secondary_keys'] as List? ?? const [],
              ),
              content: m['content'] as String? ?? '',
              constant: m['constant'] == true,
              enabled: m['enabled'] != false,
              priority: (m['priority'] as num?)?.toInt() ?? 100,
              insertionOrder: (m['insertion_order'] as num?)?.toInt() ?? 100,
              position: m['position'] as String? ?? 'before_char',
              depth: (m['depth'] as num?)?.toInt() ?? 4,
            ),
          );
        }
      }
      final presetRow = snap['preset'] is Map
          ? Map<String, Object?>.from(snap['preset'] as Map)
          : null;
      final personaRow = snap['persona'] is Map
          ? Map<String, Object?>.from(snap['persona'] as Map)
          : null;
      return (
        character: charRow,
        worldbook: wbRow,
        entries: entries,
        preset: presetRow,
        persona: personaRow,
        allowSharedMemory: allowShared,
      );
    }
    final charId = b['character_id'] as int?;
    final wbId = b['worldbook_id'] as int?;
    final presetId = b['preset_id'] as int?;
    final personaId = b['persona_id'] as int?;
    return (
      character: charId == null ? null : rpCharacter(charId),
      worldbook: wbId == null ? null : rpWorldbook(wbId),
      entries: wbId == null ? const [] : rpWorldbookEntries(wbId),
      preset: presetId == null ? null : rpPreset(presetId),
      persona: personaId == null ? null : rpPersona(personaId),
      allowSharedMemory: allowShared,
    );
  }

  // ---------------- M3-2B Variables, Snapshots & Branches ----------------
  int saveRpVarSchema(int characterId, RpVarDef def) {
    _db.execute(
      'INSERT INTO rp_var_schemas(character_id, name, definition_json) VALUES(?,?,?)',
      [characterId, def.name, jsonEncode(def.toJson())],
    );
    return _db.lastInsertRowId;
  }

  List<RpVarDef> rpVarSchemas(int? characterId) {
    if (characterId == null) return const [];
    return [
      for (final r in _db.select(
        'SELECT * FROM rp_var_schemas WHERE character_id = ? ORDER BY id ASC',
        [characterId],
      ))
        RpVarDef.fromJson(
          Map<String, Object?>.from(
            jsonDecode(r['definition_json'] as String) as Map,
          ),
        ),
    ];
  }

  Map<String, Object?> rpVarState(int sessionId) {
    final row = _db
        .select('SELECT state_json FROM rp_var_states WHERE session_id = ?', [
          sessionId,
        ])
        .firstOrNull;
    if (row == null) return {};
    return Map<String, Object?>.from(
      jsonDecode(row['state_json'] as String) as Map,
    );
  }

  RpPatchResult _applyRpTurnVariablesBody({
    required int sessionId,
    required int turnId,
    required List<RpVarDef> schema,
    required Map<String, Object?> current,
    required String rawReply,
  }) {
    final result = applyStatePatch(
      schema: schema,
      currentState: current,
      rawReply: rawReply,
    );
    final now = _now;
    _db.execute(
      '''INSERT OR REPLACE INTO rp_var_states(session_id, state_json, updated)
         VALUES(?,?,?)''',
      [sessionId, jsonEncode(result.nextState), now],
    );
    _db.execute(
      '''INSERT INTO rp_var_snapshots(session_id, turn_id, state_json, diff_json, label, created)
         VALUES(?,?,?,?,NULL,?)''',
      [
        sessionId,
        turnId,
        jsonEncode(result.nextState),
        jsonEncode({
          'changes': result.diff,
          if (result.rejected.isNotEmpty) 'rejected': result.rejected,
        }),
        now,
      ],
    );
    return result;
  }

  RpPatchResult applyRpTurnVariables({
    required int sessionId,
    required int turnId,
    required String rawReply,
  }) {
    final b = rpBinding(sessionId);
    if (b == null) {
      return (nextState: {}, diff: {}, rejected: const ['not_rp_session']);
    }
    final schema = rpVarSchemas(b['character_id'] as int?);
    if (schema.isEmpty) {
      return (nextState: rpVarState(sessionId), diff: {}, rejected: const []);
    }
    late final RpPatchResult result;
    _transaction(() {
      result = _applyRpTurnVariablesBody(
        sessionId: sessionId,
        turnId: turnId,
        schema: schema,
        current: rpVarState(sessionId),
        rawReply: rawReply,
      );
    });
    return result;
  }

  /// Non-transactional helper for replaying turn [turnId]'s variable patch
  /// inside an existing SQLite transaction (e.g. `revise` / `commitEditedTurn`).
  RpPatchResult _reapplyRpTurnVariablesInTx({
    required int sessionId,
    required int turnId,
    required String rawReply,
  }) {
    final b = rpBinding(sessionId);
    if (b == null) {
      return (nextState: {}, diff: {}, rejected: const ['not_rp_session']);
    }
    final schema = rpVarSchemas(b['character_id'] as int?);
    if (schema.isEmpty) {
      return (nextState: rpVarState(sessionId), diff: {}, rejected: const []);
    }
    final prevRow = _db
        .select(
          '''SELECT state_json FROM rp_var_snapshots
             WHERE session_id = ? AND turn_id < ?
             ORDER BY turn_id DESC, id DESC LIMIT 1''',
          [sessionId, turnId],
        )
        .firstOrNull;
    final baseline = prevRow != null
        ? Map<String, Object?>.from(
            jsonDecode(prevRow['state_json'] as String) as Map,
          )
        : <String, Object?>{
            for (final def in schema) def.name: def.defaultValue,
          };
    return _applyRpTurnVariablesBody(
      sessionId: sessionId,
      turnId: turnId,
      schema: schema,
      current: baseline,
      rawReply: rawReply,
    );
  }

  /// Atomically replays turn [turnId]'s variable patch against the snapshot
  /// strictly prior to [turnId] (or schema defaults if none) in one transaction
  /// so regenerate/edit never double-applies deltas or leaves half-reset state.
  RpPatchResult reapplyRpTurnVariables({
    required int sessionId,
    required int turnId,
    required String rawReply,
  }) {
    late final RpPatchResult result;
    _transaction(() {
      result = _reapplyRpTurnVariablesInTx(
        sessionId: sessionId,
        turnId: turnId,
        rawReply: rawReply,
      );
    });
    return result;
  }

  List<RpCheckpointSummary> rpCheckpoints(int sessionId) => [
    for (final r in _db.select(
      '''SELECT * FROM rp_var_snapshots
         WHERE session_id = ?
         ORDER BY id DESC''',
      [sessionId],
    ))
      RpCheckpointSummary(
        snapshotId: r['id'] as int,
        turnId: r['turn_id'] as int,
        diffSummary: _summarizeDiff(r['diff_json'] as String),
        createdAt: DateTime.fromMillisecondsSinceEpoch(r['created'] as int),
        label: r['label'] as String?,
      ),
  ];

  String _summarizeDiff(String rawJson) {
    try {
      final map = Map<String, Object?>.from(jsonDecode(rawJson) as Map);
      if (map['action'] == 'rollback') {
        return '已回滚至快照 #${map['target_snapshot']}';
      }
      if (map['action'] == 'checkpoint') {
        return '手动标记检查点';
      }
      final changes = map['changes'] is Map
          ? Map<String, Object?>.from(map['changes'] as Map)
          : const <String, Object?>{};
      final rejected = map['rejected'] is List
          ? (map['rejected'] as List).length
          : 0;
      if (changes.isEmpty && rejected == 0) return '变量无变化';
      final parts = [
        for (final e in changes.entries)
          if (e.value is Map) '${e.key} → ${(e.value as Map)['to']}',
      ];
      if (rejected > 0) parts.add('拦截 $rejected 条非法指令');
      return parts.join(' · ');
    } catch (_) {
      return '状态快照';
    }
  }

  void markRpCheckpoint(int sessionId, String label) {
    final state = rpVarState(sessionId);
    final lastTurn =
        _db
                .select(
                  'SELECT COALESCE(MAX(turn_id), 0) FROM messages WHERE session_id = ?',
                  [sessionId],
                )
                .single
                .values
                .single
            as int;
    _db.execute(
      '''INSERT INTO rp_var_snapshots(session_id, turn_id, state_json, diff_json, label, created)
         VALUES(?,?,?,?,?,?)''',
      [
        sessionId,
        lastTurn,
        jsonEncode(state),
        jsonEncode({'action': 'checkpoint'}),
        label.trim(),
        _now,
      ],
    );
  }

  /// Rolls back ONLY variable state to [snapshotId] and appends an audit
  /// snapshot. NEVER deletes chat messages or reality long-term memories.
  void rollbackRpCheckpoint(int sessionId, int snapshotId) {
    final row = _db
        .select(
          'SELECT * FROM rp_var_snapshots WHERE id = ? AND session_id = ?',
          [snapshotId, sessionId],
        )
        .firstOrNull;
    if (row == null) throw StateError('未找到指定检查点。');
    final now = _now;
    final stateJson = row['state_json'] as String;
    final turnId = row['turn_id'] as int;
    _transaction(() {
      _db.execute(
        '''INSERT OR REPLACE INTO rp_var_states(session_id, state_json, updated)
           VALUES(?,?,?)''',
        [sessionId, stateJson, now],
      );
      _db.execute(
        '''INSERT INTO rp_var_snapshots(session_id, turn_id, state_json, diff_json, label, created)
           VALUES(?,?,?,?,?,?)''',
        [
          sessionId,
          turnId,
          stateJson,
          jsonEncode({'action': 'rollback', 'target_snapshot': snapshotId}),
          '回滚审计',
          now,
        ],
      );
    });
  }

  /// Forks an independent branch session up to [forkTurnId] preserving the
  /// original main storyline 100% intact.
  int forkRpBranch({
    required int parentSessionId,
    required int forkTurnId,
    required String title,
  }) {
    final parentSession = _db
        .select('SELECT * FROM sessions WHERE id = ?', [parentSessionId])
        .firstOrNull;
    final binding = rpBinding(parentSessionId);
    if (parentSession == null || binding == null) {
      throw StateError('原会话不是有效的剧本会话。');
    }
    final now = _now;
    final snapAtTurn = _db
        .select(
          '''SELECT state_json FROM rp_var_snapshots
             WHERE session_id = ? AND turn_id <= ?
             ORDER BY turn_id DESC, id DESC LIMIT 1''',
          [parentSessionId, forkTurnId],
        )
        .firstOrNull;
    final branchStateJson =
        snapAtTurn?['state_json'] as String? ??
        jsonEncode({
          for (final def in rpVarSchemas(binding['character_id'] as int?))
            def.name: def.defaultValue,
        });

    late int branchId;
    _transaction(() {
      _db.execute('INSERT INTO sessions(partner_id, created) VALUES(?,?)', [
        parentSession['partner_id'],
        now,
      ]);
      branchId = _db.lastInsertRowId;
      _db.execute(
        '''INSERT INTO session_rp_bindings(
          session_id, character_id, worldbook_id, preset_id, persona_id,
          pin_mode, pinned_snapshot_json, allow_shared_memory, allow_tools,
          created, updated
        ) VALUES(?,?,?,?,?,?,?,?,0,?,?)''',
        [
          branchId,
          binding['character_id'],
          binding['worldbook_id'],
          binding['preset_id'],
          binding['persona_id'],
          binding['pin_mode'],
          binding['pinned_snapshot_json'],
          binding['allow_shared_memory'],
          now,
          now,
        ],
      );
      final msgs = _db.select(
        '''SELECT turn_id, role, body, state, error, created, selected_version, reply_model
           FROM messages
           WHERE session_id = ? AND turn_id <= ?
           ORDER BY id ASC''',
        [parentSessionId, forkTurnId],
      );
      for (final m in msgs) {
        _db.execute(
          '''INSERT INTO messages(
            session_id, turn_id, role, body, state, error, created, selected_version, reply_model
          ) VALUES(?,?,?,?,?,?,?,?,?)''',
          [
            branchId,
            m['turn_id'],
            m['role'],
            m['body'],
            m['state'],
            m['error'],
            m['created'],
            m['selected_version'],
            m['reply_model'],
          ],
        );
      }
      _db.execute(
        '''INSERT INTO rp_var_states(session_id, state_json, updated)
           VALUES(?,?,?)''',
        [branchId, branchStateJson, now],
      );
      _db.execute(
        '''INSERT INTO rp_var_snapshots(session_id, turn_id, state_json, diff_json, label, created)
           VALUES(?,?,?,?,?,?)''',
        [
          branchId,
          forkTurnId,
          branchStateJson,
          jsonEncode({'action': 'branch_init', 'parent_session': parentSessionId}),
          '分支起点',
          now,
        ],
      );
      _db.execute(
        '''INSERT INTO rp_branches(
          parent_session_id, branch_session_id, fork_turn_id, title, created
        ) VALUES(?,?,?,?,?)''',
        [parentSessionId, branchId, forkTurnId, title.trim(), now],
      );
    });
    return branchId;
  }

  List<Record> rpBranches(int parentSessionId) => List<Record>.from(
    _db.select(
      'SELECT * FROM rp_branches WHERE parent_session_id = ? ORDER BY id DESC',
      [parentSessionId],
    ),
  );

  int saveRpStorySummary(
    int sessionId, {
    required int fromTurnId,
    required int toTurnId,
    required String summary,
  }) {
    _db.execute(
      '''INSERT INTO rp_story_summaries(session_id, from_turn_id, to_turn_id, summary, created)
         VALUES(?,?,?,?,?)''',
      [sessionId, fromTurnId, toTurnId, summary.trim(), _now],
    );
    return _db.lastInsertRowId;
  }

  List<Record> rpStorySummaries(int sessionId) => List<Record>.from(
    _db.select(
      'SELECT * FROM rp_story_summaries WHERE session_id = ? ORDER BY from_turn_id ASC',
      [sessionId],
    ),
  );

  /// Deterministically compresses older completed turns into a concise story
  /// summary so long RP sessions retain plot continuity within context budget.
  void maybeCompressRpSummary(
    int sessionId, {
    int keepRecentTurns = 8,
    int triggerTurns = 12,
  }) {
    if (!isRpSession(sessionId)) return;
    final existing = rpStorySummaries(sessionId);
    final coveredUntil = existing.isEmpty
        ? 0
        : (existing.last['to_turn_id'] as int? ?? 0);
    final completedTurns = _db
        .select(
          '''SELECT turn_id, role, body FROM messages
             WHERE session_id = ? AND state = 'complete' AND turn_id > ?
             ORDER BY turn_id ASC, id ASC''',
          [sessionId, coveredUntil],
        )
        .toList();
    final turnIds = <int>{for (final r in completedTurns) r['turn_id'] as int}
        .toList()
      ..sort();
    if (turnIds.length < triggerTurns) return;
    final cutoff = turnIds.length - keepRecentTurns;
    if (cutoff <= 0) return;
    final toSummarize = turnIds.take(cutoff).toList();
    final fromTurn = toSummarize.first;
    final toTurn = toSummarize.last;
    final snippets = <String>[];
    for (final tid in toSummarize) {
      final rows = completedTurns.where((r) => r['turn_id'] == tid);
      final userText = rows
          .where((r) => r['role'] == 'user')
          .map((r) => (r['body'] as String? ?? '').replaceAll(RegExp(r'\s+'), ' ').trim())
          .join(' ');
      final aiText = rows
          .where((r) => r['role'] == 'assistant')
          .map((r) => stripStatePatch(r['body'] as String? ?? '').replaceAll(RegExp(r'\s+'), ' ').trim())
          .join(' ');
      String clip(String s, int n) => s.length <= n ? s : '${s.substring(0, n)}…';
      if (userText.isNotEmpty || aiText.isNotEmpty) {
        snippets.add('第$tid轮：玩家「${clip(userText, 48)}」→ 回应「${clip(aiText, 64)}」');
      }
    }
    if (snippets.isEmpty) return;
    saveRpStorySummary(
      sessionId,
      fromTurnId: fromTurn,
      toTurnId: toTurn,
      summary: snippets.join('；'),
    );
  }
}

/// Concrete [M3WorkshopRepository] backed by SQLite [Store].
class RpStoreWorkshop implements M3WorkshopRepository {
  RpStoreWorkshop(this.store, {this.defaultPartnerId});

  final Store store;
  final int? defaultPartnerId;

  @override
  List<RpAssetSummary> listAssets(RpAssetKind kind) => switch (kind) {
    RpAssetKind.character => [
      for (final r in store.rpCharacters())
        RpAssetSummary(
          id: r['id'] as int,
          kind: kind,
          name: r['name'] as String,
          subtitle: (r['description'] as String).isEmpty
              ? '暂无简介'
              : (r['description'] as String),
          specTag: (r['spec_version'] as String).toUpperCase(),
          boundSessionCount: store.countFollowGlobalBindings(
            kind,
            r['id'] as int,
          ),
        ),
    ],
    RpAssetKind.worldbook => [
      for (final r in store.rpWorldbooks())
        RpAssetSummary(
          id: r['id'] as int,
          kind: kind,
          name: r['name'] as String,
          subtitle:
              '${store.rpWorldbookEntries(r['id'] as int).length} 条 · 预算 ${r['token_budget']} tok',
          specTag: 'WORLDBOOK',
          boundSessionCount: store.countFollowGlobalBindings(
            kind,
            r['id'] as int,
          ),
        ),
    ],
    RpAssetKind.preset => [
      for (final r in store.rpPresets())
        RpAssetSummary(
          id: r['id'] as int,
          kind: kind,
          name: r['name'] as String,
          subtitle: r['params_json'] as String,
          specTag: 'PRESET',
          boundSessionCount: store.countFollowGlobalBindings(
            kind,
            r['id'] as int,
          ),
        ),
    ],
    RpAssetKind.persona => [
      for (final r in store.rpPersonas())
        RpAssetSummary(
          id: r['id'] as int,
          kind: kind,
          name: r['name'] as String,
          subtitle: r['description'] as String,
          specTag: 'PERSONA',
          boundSessionCount: store.countFollowGlobalBindings(
            kind,
            r['id'] as int,
          ),
        ),
    ],
  };

  @override
  Future<RpAssetSummary> importCharacterCard(String filePath) async {
    final imported = store.importRpCardFile(filePath);
    final row = store.rpCharacter(imported.characterId)!;
    return RpAssetSummary(
      id: imported.characterId,
      kind: RpAssetKind.character,
      name: imported.name,
      subtitle: imported.worldbookId != null
          ? '已同时导入内嵌世界书'
          : (row['description'] as String),
      specTag: (row['spec_version'] as String).toUpperCase(),
    );
  }

  @override
  Future<void> deleteAsset(RpAssetKind kind, int id) async {
    store.deleteRpAsset(kind, id);
  }

  @override
  Future<int> startScriptSession({
    required int characterId,
    int? worldbookId,
    int? presetId,
    int? personaId,
  }) async => store.startRpSession(
    characterId: characterId,
    worldbookId: worldbookId,
    presetId: presetId,
    personaId: personaId,
    partnerId: defaultPartnerId,
  );
}

/// Concrete [M3StageController] backed by SQLite [Store] + per-session inspect cache.
class RpSessionStageController implements M3StageController {
  RpSessionStageController({
    required this.store,
    required this.sessionId,
    this.inspectSnapshot,
  });

  final Store store;
  final int sessionId;
  RequestInspectSnapshot? inspectSnapshot;

  @override
  SessionRpBindingSummary binding() {
    final b = store.rpBinding(sessionId)!;
    final ctx = store.resolveRpContext(sessionId);
    return SessionRpBindingSummary(
      sessionId: sessionId,
      characterName: ctx.character?['name'] as String? ?? '未知角色',
      pinMode: b['pin_mode'] == 'follow_global'
          ? RpPinMode.followGlobal
          : RpPinMode.pinned,
      worldbookName: ctx.worldbook?['name'] as String?,
      presetName: ctx.preset?['name'] as String?,
      personaName: ctx.persona?['name'] as String?,
      allowSharedMemory: ctx.allowSharedMemory,
    );
  }

  @override
  List<RpHudMetric> hudMetrics() {
    final b = store.rpBinding(sessionId);
    if (b == null) return const [];
    final schema = store.rpVarSchemas(b['character_id'] as int?);
    final state = store.rpVarState(sessionId);
    return buildHudMetrics(schema, state);
  }

  @override
  List<RpCheckpointSummary> checkpoints() => store.rpCheckpoints(sessionId);

  @override
  RequestInspectSnapshot? latestInspect() => inspectSnapshot;

  @override
  Future<void> setPinMode(RpPinMode mode) async {
    store.setRpPinMode(sessionId, mode);
  }

  @override
  Future<void> setAllowSharedMemory(bool allow) async {
    store.setRpAllowSharedMemory(sessionId, allow);
  }

  @override
  Future<void> rollbackToCheckpoint(int snapshotId) async {
    store.rollbackRpCheckpoint(sessionId, snapshotId);
  }

  @override
  Future<void> markCheckpoint(String label) async {
    store.markRpCheckpoint(sessionId, label);
  }

  Future<int> forkBranch(int forkTurnId, String title) async =>
      store.forkRpBranch(
        parentSessionId: sessionId,
        forkTurnId: forkTurnId,
        title: title,
      );
}
