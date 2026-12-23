import 'dart:convert';
import 'dart:io';

import '../state/atomic_file.dart';

class SettingsException implements Exception {
  const SettingsException(this.message);
  final String message;
  @override
  String toString() => 'SettingsException: $message';
}

class LocalSettings {
  LocalSettings({
    this.initialized = false,
    this.repoUrl = '',
    this.branch = 'main',
    this.localDirty = false,
    this.secretsPersisted = true,
    this.lastSyncAt,
    this.cacheLimitMb = 2048,
  });

  bool initialized;
  String repoUrl;
  String branch;
  bool localDirty;
  bool secretsPersisted;
  DateTime? lastSyncAt;
  int cacheLimitMb;

  Map<String, dynamic> toJson() => {
    'schemaVersion': 1,
    'initialized': initialized,
    'repoUrl': repoUrl,
    'branch': branch,
    'localDirty': localDirty,
    'secretsPersisted': secretsPersisted,
    'lastSyncAt': lastSyncAt?.toUtc().toIso8601String(),
    'cacheLimitMb': cacheLimitMb,
  };

  static LocalSettings fromJson(Object? raw) {
    if (raw is! Map) {
      throw const SettingsException('settings.json должен быть JSON-объектом.');
    }
    final map = Map<String, dynamic>.from(raw);
    final version = map['schemaVersion'];
    if (version != 1) {
      throw SettingsException(
        'Неподдерживаемая версия settings.json: $version',
      );
    }
    String str(String key, [String defaultValue = '']) {
      final value = map[key];
      return value is String ? value : defaultValue;
    }

    bool boolF(String key, bool defaultValue) {
      final value = map[key];
      return value is bool ? value : defaultValue;
    }

    DateTime? dateF(String key) {
      final value = map[key];
      return value is String ? DateTime.tryParse(value)?.toUtc() : null;
    }

    final cache = map['cacheLimitMb'];
    return LocalSettings(
      initialized: boolF('initialized', false),
      repoUrl: str('repoUrl'),
      branch: str('branch', 'main'),
      localDirty: boolF('localDirty', false),
      secretsPersisted: boolF('secretsPersisted', true),
      lastSyncAt: dateF('lastSyncAt'),
      cacheLimitMb: cache is int && cache > 0 ? cache : 2048,
    );
  }
}

class LocalSettingsStore {
  LocalSettingsStore._(this.file, this.settings);
  final File file;
  LocalSettings settings;

  static Future<LocalSettingsStore> open(Directory appDataDir) async {
    final file = File('${appDataDir.path}/settings.json');
    if (!await file.exists()) {
      return LocalSettingsStore._(file, LocalSettings());
    }
    final text = await file.readAsString();
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (error) {
      throw SettingsException('settings.json повреждён: ${error.message}');
    }
    return LocalSettingsStore._(file, LocalSettings.fromJson(decoded));
  }

  Future<void> save() async {
    await AtomicFile.writeString(
      file,
      '${const JsonEncoder.withIndent('  ').convert(settings.toJson())}\n',
    );
  }
}
