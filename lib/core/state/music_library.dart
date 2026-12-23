import 'dart:io';
import 'dart:math';

import 'atomic_file.dart';
import 'music_config.dart';

class MusicLibrary {
  MusicLibrary(this.root, this._config, {Directory? configDirectory})
    : _configDirectory = configDirectory ?? root;

  final Directory root;
  final Directory _configDirectory;
  final MusicConfig _config;

  MusicConfig get config => _config;
  Map<String, TrackMeta> get tracks => Map.unmodifiable(_config.tracks);
  List<MusicTreeEntry> get tree => List.unmodifiable(_config.tree);
  File get configFile => File('${_configDirectory.path}/config.json');
  Directory get mediaDir => Directory('${root.path}/media');

  static Future<MusicLibrary> load(
    Directory root, {
    bool createIfMissing = false,
    Directory? configDirectory,
  }) async {
    final configDir = configDirectory ?? root;
    final file = File('${configDir.path}/config.json');
    if (!await file.exists()) {
      if (!createIfMissing) {
        throw const MusicConfigException(
          'Не найден config.json локального состояния.',
        );
      }
      await root.create(recursive: true);
      await configDir.create(recursive: true);
      final library = MusicLibrary(
        root,
        MusicConfig.empty(),
        configDirectory: configDir,
      );
      await library.save();
      return library;
    }
    final text = await file.readAsString();
    return MusicLibrary(
      root,
      MusicConfig.parse(text),
      configDirectory: configDir,
    );
  }

  Future<void> save() async {
    await AtomicFile.writeString(configFile, _config.toPrettyJson());
  }

  static String generateId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int value) => value.toRadixString(16).padLeft(2, '0');
    final buffer = StringBuffer();
    for (var i = 0; i < bytes.length; i++) {
      if (i == 4 || i == 6 || i == 8 || i == 10) buffer.write('-');
      buffer.write(hex(bytes[i]));
    }
    return buffer.toString();
  }

  TrackMeta? track(String id) => _config.tracks[id];

  List<TrackMeta> get allTracks => List.unmodifiable(_config.tracks.values);

  List<TrackMeta> playOrder() {
    final result = <TrackMeta>[];
    void visit(List<MusicTreeEntry> entries) {
      for (final entry in entries) {
        if (entry.isFolder) {
          visit(entry.children);
        } else {
          final meta = _config.tracks[entry.id];
          if (meta != null) result.add(meta);
        }
      }
    }

    visit(_config.tree);
    return result;
  }

  List<({String id, String name, int depth, String path})> folderList() {
    final out = <({String id, String name, int depth, String path})>[];
    void visit(List<MusicTreeEntry> entries, int depth, String parentPath) {
      for (final entry in entries) {
        if (!entry.isFolder) continue;
        final path = parentPath.isEmpty
            ? entry.name
            : '$parentPath/${entry.name}';
        out.add((id: entry.id, name: entry.name, depth: depth, path: path));
        visit(entry.children, depth + 1, path);
      }
    }

    visit(_config.tree, 0, '');
    return out;
  }

  MusicTreeEntry? _findFolder(List<MusicTreeEntry> entries, String id) {
    for (final entry in entries) {
      if (entry.isFolder) {
        if (entry.id == id) return entry;
        final found = _findFolder(entry.children, id);
        if (found != null) return found;
      }
    }
    return null;
  }

  String? _validateFolderName(String raw) {
    final name = raw.trim();
    if (name.isEmpty) return 'Имя папки не может быть пустым.';
    if (name.length > 200) return 'Имя папки слишком длинное.';
    if (name.contains('/') ||
        name.contains(r'\') ||
        RegExp(r'[<>:"|?*\x00-\x1F]').hasMatch(name)) {
      return r'Имя папки содержит запрещённые символы: < > : " / \ | ? *';
    }
    if (name == '.' || name == '..') return 'Недопустимое имя папки.';
    return null;
  }

  Future<MusicTreeEntry> createFolder(String name, {String? parentId}) async {
    final error = _validateFolderName(name);
    if (error != null) throw MusicConfigException(error);
    final List<MusicTreeEntry> target;
    if (parentId == null) {
      target = _config.tree;
    } else {
      final parent = _findFolder(_config.tree, parentId);
      if (parent == null) {
        throw MusicConfigException('Папка не найдена: $parentId');
      }
      target = parent.children;
    }
    var id = generateId();
    final usedIds = _allIds();
    while (usedIds.contains(id)) {
      id = generateId();
    }
    final folder = MusicTreeEntry.folder(id: id, name: name.trim());
    target.add(folder);
    await save();
    return folder;
  }

  Future<void> renameFolder(String id, String newName) async {
    final error = _validateFolderName(newName);
    if (error != null) throw MusicConfigException(error);
    final folder = _findFolder(_config.tree, id);
    if (folder == null) throw MusicConfigException('Папка не найдена: $id');
    folder.name = newName.trim();
    await save();
  }

  Future<List<TrackMeta>> deleteFolder(String id) async {
    final removed = <TrackMeta>[];
    bool removeFrom(List<MusicTreeEntry> entries) {
      final index = entries.indexWhere((e) => e.id == id && e.isFolder);
      if (index != -1) {
        final folder = entries.removeAt(index);
        void collect(MusicTreeEntry entry) {
          if (entry.isTrack) {
            final meta = _config.tracks.remove(entry.id);
            if (meta != null) removed.add(meta);
          } else {
            for (final child in entry.children) {
              collect(child);
            }
          }
        }

        collect(folder);
        return true;
      }
      for (final entry in entries) {
        if (entry.isFolder && removeFrom(entry.children)) return true;
      }
      return false;
    }

    if (!removeFrom(_config.tree)) {
      throw MusicConfigException('Папка не найдена: $id');
    }
    await save();
    return removed;
  }

  Set<String> trackIdsInFolder(String folderId) {
    final folder = _findFolder(_config.tree, folderId);
    if (folder == null) return const {};
    final ids = <String>{};
    void visit(MusicTreeEntry entry) {
      if (entry.isTrack) {
        ids.add(entry.id);
      } else {
        for (final child in entry.children) {
          visit(child);
        }
      }
    }

    visit(folder);
    return ids;
  }

  Future<TrackMeta> deleteTrack(String id) async {
    final meta = _config.tracks[id];
    if (meta == null) throw MusicConfigException('Трек не найден: $id');
    bool removeFrom(List<MusicTreeEntry> entries) {
      final index = entries.indexWhere((e) => e.isTrack && e.id == id);
      if (index != -1) {
        entries.removeAt(index);
        return true;
      }
      for (final entry in entries) {
        if (entry.isFolder && removeFrom(entry.children)) return true;
      }
      return false;
    }

    removeFrom(_config.tree);
    _config.tracks.remove(id);
    await save();
    return meta;
  }

  Future<void> addTrack(TrackMeta meta, {String? parentId}) async {
    if (_config.tracks.containsKey(meta.id)) {
      throw MusicConfigException('Трек уже существует: ${meta.id}');
    }
    final List<MusicTreeEntry> target;
    if (parentId == null) {
      target = _config.tree;
    } else {
      final parent = _findFolder(_config.tree, parentId);
      if (parent == null) {
        throw MusicConfigException('Папка не найдена: $parentId');
      }
      target = parent.children;
    }
    _config.tracks[meta.id] = meta;
    target.add(MusicTreeEntry.track(id: meta.id));
    await save();
  }

  Future<TrackMeta> renameTrack(String id, String newTitle) async {
    final meta = _config.tracks[id];
    if (meta == null) throw MusicConfigException('Трек не найден: $id');
    var title = newTitle.trim();
    if (title.isEmpty) {
      throw const MusicConfigException('Название трека не может быть пустым.');
    }
    title = title.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_');
    if (title.length > 200) title = title.substring(0, 200);
    final name = title.toLowerCase().endsWith('.${meta.ext}')
        ? title
        : '$title.${meta.ext}';
    final updated = meta.copyWith(
      name: name,
      title: title.toLowerCase().endsWith('.${meta.ext}')
          ? title.substring(0, title.length - meta.ext.length - 1)
          : title,
    );
    _config.tracks[id] = updated;
    await save();
    return updated;
  }

  Future<void> moveTrack(String id, {String? targetFolderId}) async {
    if (!_config.tracks.containsKey(id)) {
      throw MusicConfigException('Трек не найден: $id');
    }
    MusicTreeEntry? removed;
    void removeFrom(List<MusicTreeEntry> entries) {
      final index = entries.indexWhere((e) => e.isTrack && e.id == id);
      if (index != -1) {
        removed = entries.removeAt(index);
        return;
      }
      for (final entry in entries) {
        if (entry.isFolder) removeFrom(entry.children);
      }
    }

    removeFrom(_config.tree);
    if (removed == null) {
      throw MusicConfigException('Трек не найден в дереве: $id');
    }
    final List<MusicTreeEntry> target;
    if (targetFolderId == null) {
      target = _config.tree;
    } else {
      final parent = _findFolder(_config.tree, targetFolderId);
      if (parent == null) {
        throw MusicConfigException('Папка не найдена: $targetFolderId');
      }
      target = parent.children;
    }
    target.add(removed!);
    await save();
  }

  Future<void> reorderChildren({
    String? parentFolderId,
    required List<String> orderedIds,
  }) async {
    final List<MusicTreeEntry> target;
    if (parentFolderId == null) {
      target = _config.tree;
    } else {
      final parent = _findFolder(_config.tree, parentFolderId);
      if (parent == null) {
        throw MusicConfigException('Папка не найдена: $parentFolderId');
      }
      target = parent.children;
    }
    if (orderedIds.length != target.length) {
      throw const MusicConfigException(
        'Новый порядок должен содержать все элементы уровня.',
      );
    }
    final byId = {for (final entry in target) entry.id: entry};
    if (orderedIds.toSet().length != orderedIds.length ||
        orderedIds.any((id) => !byId.containsKey(id))) {
      throw const MusicConfigException('Некорректный новый порядок элементов.');
    }
    final reordered = [for (final id in orderedIds) byId[id]!];
    target
      ..clear()
      ..addAll(reordered);
    await save();
  }

  Set<String> _allIds() {
    final ids = <String>{};
    void visit(List<MusicTreeEntry> entries) {
      for (final entry in entries) {
        ids.add(entry.id);
        if (entry.isFolder) visit(entry.children);
      }
    }

    visit(_config.tree);
    ids.addAll(_config.tracks.keys);
    return ids;
  }
}
