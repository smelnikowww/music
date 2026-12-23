import 'dart:io';

import '../archive/track_archive_service.dart';
import '../state/music_config.dart';

/// LRU cache of decrypted audio files extracted from per-track 7z archives.
class TrackCache {
  TrackCache({required this.root, required this.limitBytes});

  final Directory root;
  final int limitBytes;

  Future<File> prepare({
    required TrackMeta track,
    required File archiveFile,
    required TrackArchiveService archiveService,
    required String password,
    Set<String> protectedIds = const {},
  }) async {
    await root.create(recursive: true);
    final target = File('${root.path}/${track.id}.${track.ext}');
    if (await target.exists() && await target.length() > 0) {
      await _touch(target);
      await cleanup(protectedIds: {...protectedIds, track.id});
      return target;
    }
    await archiveService.extractArchive(
      archive: archiveFile,
      destination: target,
      password: password,
    );
    await cleanup(protectedIds: {...protectedIds, track.id});
    return target;
  }

  Future<void> cleanup({Set<String> protectedIds = const {}}) async {
    if (!await root.exists()) return;
    final files = <File>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is File) files.add(entity);
    }
    var total = 0;
    for (final file in files) {
      total += await file.length();
    }
    if (total <= limitBytes) return;
    final protectedPaths = protectedIds
        .map((id) => '${root.path}/$id.')
        .toList();
    final removable =
        files
            .where((file) => !protectedPaths.any(file.path.startsWith))
            .toList()
          ..sort(
            (a, b) => a.statSync().modified.compareTo(b.statSync().modified),
          );
    for (final file in removable) {
      if (total <= limitBytes) break;
      final length = await file.length();
      try {
        await file.delete();
        total -= length;
      } catch (_) {
        // Ignore files locked by the player.
      }
    }
  }

  Future<void> clear() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }

  Future<void> _touch(File file) async {
    try {
      await file.setLastModified(DateTime.now());
    } catch (_) {}
  }
}
