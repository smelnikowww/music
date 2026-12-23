import 'dart:io';

import 'package:android_file_picker/android_file_picker.dart';
import 'package:file_picker/file_picker.dart';

import '../core/state/music_config.dart';

class PickedDirectory {
  const PickedDirectory({this.path, this.safUri, required this.displayName});
  final String? path;
  final String? safUri;
  final String displayName;
  bool get isSaf => safUri != null;
}

abstract interface class FileActions {
  Future<List<String>> pickAudioFiles();
  Future<PickedDirectory?> pickBackupDestination();
}

class PlatformFileActions implements FileActions {
  const PlatformFileActions();

  @override
  Future<List<String>> pickAudioFiles() async {
    final picked = await FilePicker.pickFiles(
      dialogTitle: 'Выбрать музыку',
      type: FileType.custom,
      allowedExtensions: supportedAudioExts.toList(),
    );
    return picked
        .map((file) => file.path)
        .whereType<String>()
        .toList(growable: false);
  }

  @override
  Future<PickedDirectory?> pickBackupDestination() async {
    if (Platform.isAndroid) {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: 'Выбрать папку для бэкапа',
        androidOptions: const FilePickerAndroidOptions(
          safOptions: AndroidSAFOptions(
            grant: AndroidSAFGrant.lifetime,
            accessMode: AndroidSAFAccessMode.readWrite,
            persistGrant: true,
          ),
        ),
      );
      if (uri == null) return null;
      final raw = uri.toString();
      var displayName = 'Выбранная папка';
      try {
        final decoded = Uri.decodeComponent(raw);
        final slash = decoded.lastIndexOf('/');
        final candidate = slash == -1 ? decoded : decoded.substring(slash + 1);
        final colon = candidate.lastIndexOf(':');
        final clean = colon == -1 ? candidate : candidate.substring(colon + 1);
        if (clean.isNotEmpty) displayName = clean;
      } catch (_) {}
      return PickedDirectory(safUri: raw, displayName: displayName);
    }
    final uri = await FilePicker.pickDirectory(
      dialogTitle: 'Выбрать папку для бэкапа',
    );
    if (uri == null) return null;
    String? path;
    if (uri.scheme == 'file') {
      path = uri.toFilePath();
    } else {
      path = uri.toString();
    }
    if (path.isEmpty) return null;
    final parts = path.replaceAll(r'\', '/').split('/');
    return PickedDirectory(
      path: path,
      displayName: parts.where((p) => p.isNotEmpty).lastOrNull ?? path,
    );
  }
}
