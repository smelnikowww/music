import 'dart:io';

import 'archive_errors.dart';

/// Resolves the 7z executable for the current platform.
///
/// Priority:
/// 1. `MUSIC_7Z_PATH` environment variable (explicit override);
/// 2. bundled executable next to the app or in a configured directory;
/// 3. system PATH (`7z`, `7zz`, on Windows also `7z.exe`).
class SevenZipLocator {
  const SevenZipLocator({
    this.environment = const {},
    this.bundledDirectory,
    this.systemCandidates = const [],
  });

  final Map<String, String> environment;
  final String? bundledDirectory;
  final List<String> systemCandidates;

  static const String envOverrideName = 'MUSIC_7Z_PATH';

  /// Environment merged with the current process environment when not provided.
  factory SevenZipLocator.forCurrentProcess({
    String? appDirectory,
    String? bundledDirectory,
  }) {
    return SevenZipLocator(
      environment: Platform.environment,
      bundledDirectory: bundledDirectory ?? appDirectory,
    );
  }

  String locate() {
    final override = environment[envOverrideName];
    if (override != null && override.trim().isNotEmpty) {
      final candidate = override.trim();
      if (!File(candidate).existsSync()) {
        throw ArchiveException(
          ArchiveErrorCode.sevenZipNotFound,
          'MUSIC_7Z_PATH points to a missing file: $candidate',
        );
      }
      return candidate;
    }

    final bundled = _locateBundled();
    if (bundled != null) {
      return bundled;
    }

    final system = _locateOnPath();
    if (system != null) {
      return system;
    }

    throw ArchiveException(
      ArchiveErrorCode.sevenZipNotFound,
      '7z executable not found. Install 7-Zip (Linux: 7zip or p7zip-full, '
      'Windows: 7-Zip) or set $envOverrideName.',
    );
  }

  String? _locateBundled() {
    final directory = bundledDirectory;
    if (directory == null || directory.isEmpty) {
      return null;
    }
    for (final name in _binaryNames) {
      final candidate = File('$directory${Platform.pathSeparator}$name');
      if (candidate.existsSync()) {
        return candidate.path;
      }
    }
    return null;
  }

  String? _locateOnPath() {
    final names = systemCandidates.isNotEmpty ? systemCandidates : _binaryNames;
    final path = environment['PATH'] ?? environment['Path'];
    if (path == null || path.isEmpty) {
      return null;
    }
    final separator = Platform.isWindows ? ';' : ':';
    for (final dir in path.split(separator)) {
      if (dir.isEmpty) {
        continue;
      }
      for (final name in names) {
        final candidate = File('$dir${Platform.pathSeparator}$name');
        if (candidate.existsSync()) {
          return candidate.path;
        }
      }
    }
    return null;
  }

  List<String> get _binaryNames {
    if (Platform.isWindows) {
      return const ['7z.exe', '7zz.exe', '7za.exe'];
    }
    if (Platform.isAndroid) {
      return const ['7zz', '7z', 'lib7zz.so'];
    }
    return const ['7z', '7zz'];
  }
}
