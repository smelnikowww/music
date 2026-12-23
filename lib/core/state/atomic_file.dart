import 'dart:convert';
import 'dart:io';

/// Writes files atomically: temp file in the same directory, flush, rename.
class AtomicFile {
  AtomicFile._();

  static Future<void> writeString(File target, String content) {
    return writeBytes(target, utf8.encode(content));
  }

  /// Copies [source] to [target] atomically without loading it into memory.
  static Future<void> copy(File source, File target) async {
    await target.parent.create(recursive: true);
    final baseName = target.path.split(Platform.pathSeparator).last;
    final temp = File(
      '${target.parent.path}${Platform.pathSeparator}.$baseName'
      '.tmp-${DateTime.now().microsecondsSinceEpoch}-$pid',
    );
    try {
      final raf = await temp.open(mode: FileMode.writeOnly);
      try {
        await for (final chunk in source.openRead()) {
          await raf.writeFrom(chunk);
        }
        await raf.flush();
      } finally {
        await raf.close();
      }
      try {
        await temp.rename(target.path);
      } on FileSystemException {
        if (await target.exists()) {
          await target.delete();
        }
        await temp.rename(target.path);
      }
    } catch (_) {
      if (await temp.exists()) {
        await temp.delete();
      }
      rethrow;
    }
  }

  static Future<void> writeBytes(File target, List<int> bytes) async {
    await target.parent.create(recursive: true);
    final baseName = target.path.split(Platform.pathSeparator).last;
    final temp = File(
      '${target.parent.path}${Platform.pathSeparator}.$baseName'
      '.tmp-${DateTime.now().microsecondsSinceEpoch}-$pid',
    );
    try {
      final handle = await temp.open(mode: FileMode.writeOnly);
      try {
        await handle.writeFrom(bytes);
        await handle.flush();
      } finally {
        await handle.close();
      }
      try {
        await temp.rename(target.path);
      } on FileSystemException {
        // Windows cannot always rename over an existing file.
        if (await target.exists()) {
          await target.delete();
        }
        await temp.rename(target.path);
      }
    } catch (_) {
      if (await temp.exists()) {
        await temp.delete();
      }
      rethrow;
    }
  }
}
