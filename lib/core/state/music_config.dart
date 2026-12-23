import 'dart:convert';

class MusicConfigException implements Exception {
  const MusicConfigException(this.message);
  final String message;
  @override
  String toString() => 'MusicConfigException: $message';
}

const Set<String> supportedAudioExts = {
  'mp3',
  'm4a',
  'aac',
  'flac',
  'ogg',
  'opus',
  'wav',
};

String normalizeAudioExt(String fileName) {
  final dot = fileName.lastIndexOf('.');
  if (dot <= 0 || dot == fileName.length - 1) return '';
  return fileName.substring(dot + 1).toLowerCase();
}

class TrackMeta {
  const TrackMeta({
    required this.id,
    required this.name,
    required this.ext,
    required this.title,
    required this.artist,
    required this.archiveSize,
    required this.archiveSha256,
    required this.sourceSha256,
    this.durationMs,
    this.createdAt,
    this.extra = const {},
  });

  final String id;
  final String name;
  final String ext;
  final String title;
  final String artist;
  final int? durationMs;
  final int archiveSize;
  final String archiveSha256;
  final String sourceSha256;
  final DateTime? createdAt;
  final Map<String, dynamic> extra;

  String get archivePath => 'media/$id.7z';

  Map<String, dynamic> toJson() => {
    'name': name,
    'ext': ext,
    'title': title,
    'artist': artist,
    if (durationMs != null) 'durationMs': durationMs,
    'archiveSize': archiveSize,
    'archiveSha256': archiveSha256,
    'sourceSha256': sourceSha256,
    if (createdAt != null) 'createdAt': createdAt!.toUtc().toIso8601String(),
    ...extra,
  };

  static TrackMeta fromJson(String id, Object? raw) {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(id)) {
      throw MusicConfigException('Недопустимый идентификатор трека: "$id".');
    }
    if (raw is! Map) {
      throw MusicConfigException('Трек "$id" должен быть объектом.');
    }
    final map = Map<String, dynamic>.from(raw);
    String requireString(String key) {
      final value = map[key];
      if (value is! String || value.isEmpty) {
        throw MusicConfigException(
          'Трек "$id": поле "$key" должно быть непустой строкой.',
        );
      }
      return value;
    }

    final archiveSize = map['archiveSize'];
    if (archiveSize is! int || archiveSize < 0) {
      throw MusicConfigException('Трек "$id": некорректный размер архива.');
    }
    final ext = requireString('ext').toLowerCase();
    if (!supportedAudioExts.contains(ext)) {
      throw MusicConfigException('Трек "$id": неподдерживаемый формат "$ext".');
    }
    final durationRaw = map['durationMs'];
    int? durationMs;
    if (durationRaw != null) {
      if (durationRaw is! int || durationRaw < 0) {
        throw MusicConfigException('Трек "$id": некорректная длительность.');
      }
      durationMs = durationRaw;
    }
    DateTime? createdAt;
    if (map['createdAt'] is String) {
      createdAt = DateTime.tryParse(map['createdAt'] as String)?.toUtc();
    }
    const known = {
      'name',
      'ext',
      'title',
      'artist',
      'durationMs',
      'archiveSize',
      'archiveSha256',
      'sourceSha256',
      'createdAt',
    };
    final extra = <String, dynamic>{
      for (final entry in map.entries)
        if (!known.contains(entry.key)) entry.key: entry.value,
    };
    return TrackMeta(
      id: id,
      name: requireString('name'),
      ext: ext,
      title: map['title'] is String && (map['title'] as String).isNotEmpty
          ? map['title'] as String
          : requireString('name'),
      artist: map['artist'] is String ? map['artist'] as String : '',
      durationMs: durationMs,
      archiveSize: archiveSize,
      archiveSha256: requireString('archiveSha256'),
      sourceSha256: requireString('sourceSha256'),
      createdAt: createdAt,
      extra: extra,
    );
  }

  TrackMeta copyWith({
    String? name,
    String? title,
    String? artist,
    int? durationMs,
  }) {
    return TrackMeta(
      id: id,
      name: name ?? this.name,
      ext: ext,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      durationMs: durationMs ?? this.durationMs,
      archiveSize: archiveSize,
      archiveSha256: archiveSha256,
      sourceSha256: sourceSha256,
      createdAt: createdAt,
      extra: extra,
    );
  }
}

class MusicTreeEntry {
  MusicTreeEntry.folder({
    required this.id,
    required this.name,
    List<MusicTreeEntry>? children,
  }) : type = 'folder',
       children = children ?? <MusicTreeEntry>[];

  MusicTreeEntry.track({required this.id})
    : type = 'track',
      name = '',
      children = <MusicTreeEntry>[];

  final String type;
  final String id;
  String name;
  final List<MusicTreeEntry> children;

  bool get isFolder => type == 'folder';
  bool get isTrack => type == 'track';

  Map<String, dynamic> toJson() {
    if (isFolder) {
      return {
        'type': 'folder',
        'id': id,
        'name': name,
        'children': children.map((child) => child.toJson()).toList(),
      };
    }
    return {'type': 'track', 'id': id};
  }

  static MusicTreeEntry fromJson(Object? raw) {
    if (raw is! Map) {
      throw const MusicConfigException('Элемент дерева должен быть объектом.');
    }
    final map = Map<String, dynamic>.from(raw);
    final type = map['type'];
    final id = map['id'];
    if (id is! String || !RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(id)) {
      throw const MusicConfigException('Некорректный id элемента дерева.');
    }
    if (type == 'track') {
      return MusicTreeEntry.track(id: id);
    }
    if (type == 'folder') {
      final name = map['name'];
      if (name is! String || name.trim().isEmpty) {
        throw const MusicConfigException('У папки должно быть имя.');
      }
      final rawChildren = map['children'];
      final children = <MusicTreeEntry>[];
      if (rawChildren is List) {
        for (final child in rawChildren) {
          children.add(MusicTreeEntry.fromJson(child));
        }
      } else if (rawChildren != null) {
        throw const MusicConfigException(
          'Поле "children" папки должно быть массивом.',
        );
      }
      return MusicTreeEntry.folder(id: id, name: name, children: children);
    }
    throw const MusicConfigException('Неизвестный тип элемента дерева.');
  }
}

class MusicConfig {
  MusicConfig({
    this.schemaVersion = currentSchemaVersion,
    required this.tracks,
    required this.tree,
    this.extra = const {},
  });

  static const int currentSchemaVersion = 1;
  final int schemaVersion;
  final Map<String, TrackMeta> tracks;
  final List<MusicTreeEntry> tree;
  final Map<String, dynamic> extra;

  static MusicConfig empty() =>
      MusicConfig(tracks: {}, tree: [], extra: const {});

  static MusicConfig parse(String text) {
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (error) {
      throw MusicConfigException(
        'config.json не является корректным JSON: ${error.message}',
      );
    }
    return fromJson(decoded);
  }

  static MusicConfig fromJson(Object? raw) {
    if (raw is! Map) {
      throw const MusicConfigException(
        'config.json должен быть JSON-объектом.',
      );
    }
    final map = Map<String, dynamic>.from(raw);
    final version = map['schemaVersion'];
    if (version != currentSchemaVersion) {
      throw MusicConfigException(
        'Неподдерживаемая версия config.json: $version.',
      );
    }
    final tracks = <String, TrackMeta>{};
    final rawTracks = map['tracks'];
    if (rawTracks is! Map) {
      throw const MusicConfigException(
        'Поле "tracks" в config.json должно быть объектом.',
      );
    }
    for (final entry in rawTracks.entries) {
      final id = entry.key;
      if (id is! String || id.isEmpty) {
        throw const MusicConfigException(
          'Ключи tracks должны быть непустыми строками.',
        );
      }
      tracks[id] = TrackMeta.fromJson(id, entry.value);
    }
    final tree = <MusicTreeEntry>[];
    final rawTree = map['tree'];
    if (rawTree is! List) {
      throw const MusicConfigException(
        'Поле "tree" в config.json должно быть массивом.',
      );
    }
    for (final item in rawTree) {
      tree.add(MusicTreeEntry.fromJson(item));
    }
    final seenEntries = <String>{};
    final seenTracks = <String>{};
    void validateTree(List<MusicTreeEntry> entries, int depth) {
      if (depth > 64) {
        throw const MusicConfigException('Слишком глубокая вложенность папок.');
      }
      for (final entry in entries) {
        if (!seenEntries.add(entry.id)) {
          throw MusicConfigException('Дубликат id в дереве: ${entry.id}.');
        }
        if (entry.isTrack) {
          if (!tracks.containsKey(entry.id)) {
            throw MusicConfigException(
              'Дерево ссылается на неизвестный трек: ${entry.id}.',
            );
          }
          if (!seenTracks.add(entry.id)) {
            throw MusicConfigException(
              'Трек повторяется в дереве: ${entry.id}.',
            );
          }
        } else {
          validateTree(entry.children, depth + 1);
        }
      }
    }

    validateTree(tree, 0);
    const known = {'schemaVersion', 'tracks', 'tree'};
    final extra = <String, dynamic>{
      for (final entry in map.entries)
        if (!known.contains(entry.key)) entry.key: entry.value,
    };
    return MusicConfig(
      schemaVersion: currentSchemaVersion,
      tracks: tracks,
      tree: tree,
      extra: extra,
    );
  }

  Map<String, dynamic> toJson() => {
    'schemaVersion': schemaVersion,
    'tracks': {
      for (final entry in tracks.entries) entry.key: entry.value.toJson(),
    },
    'tree': tree.map((entry) => entry.toJson()).toList(),
    ...extra,
  };

  String toPrettyJson() =>
      '${const JsonEncoder.withIndent('  ').convert(toJson())}\n';
}
