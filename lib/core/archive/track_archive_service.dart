import 'dart:io';

import 'package:crypto/crypto.dart';

import '../state/atomic_file.dart';
import 'archive_errors.dart';
import 'archive_models.dart';
import 'seven_zip_backend.dart';

/// Creates and extracts per-track encrypted 7z archives.
class TrackArchiveService {
  TrackArchiveService({required this.backend, required this.tempRoot});

  final SevenZipBackend backend;
  final Directory tempRoot;

  void _validatePassword(String password) {
    if (password.isEmpty) {
      throw const ArchiveException(
        ArchiveErrorCode.invalidPassword,
        'Пароль архива не может быть пустым.',
      );
    }
    if (password.contains('\n') ||
        password.contains('\r') ||
        password.contains('\u0000')) {
      throw const ArchiveException(
        ArchiveErrorCode.invalidPassword,
        'Пароль не должен содержать перевод строки или NUL.',
      );
    }
  }

  /// Compresses/encrypts one audio file into [outputFile] and verifies it.
  Future<VerificationReport> createArchive({
    required File source,
    required File outputFile,
    required String password,
  }) async {
    _validatePassword(password);
    if (!await source.exists()) {
      throw ArchiveException(
        ArchiveErrorCode.ioFailure,
        'Файл не найден: ${source.path}',
      );
    }
    await tempRoot.create(recursive: true);
    await outputFile.parent.create(recursive: true);
    final tempArchive = File(
      '${tempRoot.path}/track-${DateTime.now().microsecondsSinceEpoch}.7z',
    );
    try {
      await backend.createArchiveFromPaths(
        sourcePaths: [source.absolute.path],
        outputFile: tempArchive,
        password: password,
      );
      final report = await backend.verifyArchive(
        archive: tempArchive,
        password: password,
      );
      await AtomicFile.copy(tempArchive, outputFile);
      return VerificationReport(
        archivePath: outputFile.absolute.path,
        entryCount: report.entryCount,
        nonEmptyFileCount: report.nonEmptyFileCount,
        methods: report.methods,
      );
    } finally {
      if (await tempArchive.exists()) {
        await tempArchive.delete();
      }
    }
  }

  Future<VerificationReport> verifyArchive({
    required File archive,
    required String password,
  }) {
    _validatePassword(password);
    return backend.verifyArchive(archive: archive, password: password);
  }

  Future<File> extractArchive({
    required File archive,
    required File destination,
    required String password,
  }) async {
    _validatePassword(password);
    if (!await archive.exists()) {
      throw const ArchiveException(
        ArchiveErrorCode.archiveNotFound,
        'Архив трека не найден.',
      );
    }
    final listing = await backend.inspectArchive(
      archive: archive,
      password: password,
    );
    final files = listing.nonEmptyFiles.toList();
    for (final entry in listing.entries) {
      final normalized = entry.path.replaceAll(r'\', '/');
      if (normalized.startsWith('/') ||
          normalized == '..' ||
          normalized.startsWith('../') ||
          normalized.contains('/../') ||
          RegExp(r'^[A-Za-z]:').hasMatch(normalized)) {
        throw ArchiveException(
          ArchiveErrorCode.unsafeArchivePath,
          'Unsafe path in track archive: ${entry.path}',
        );
      }
    }
    if (files.length != 1) {
      throw const ArchiveException(
        ArchiveErrorCode.invalidArchive,
        'Архив трека должен содержать ровно один файл.',
      );
    }
    await tempRoot.create(recursive: true);
    final extractDir = Directory(
      '${tempRoot.path}/extract-${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      await backend.testArchive(archive: archive, password: password);
      await backend.extractArchive(
        archive: archive,
        destination: extractDir,
        password: password,
      );
      File? extracted;
      await for (final entity in extractDir.list(recursive: true)) {
        if (entity is File) {
          extracted = entity;
          break;
        }
      }
      if (extracted == null) {
        throw const ArchiveException(
          ArchiveErrorCode.invalidArchive,
          'В архиве трека не найден аудиофайл.',
        );
      }
      await destination.parent.create(recursive: true);
      await AtomicFile.copy(extracted, destination);
      return destination;
    } finally {
      if (await extractDir.exists()) {
        await extractDir.delete(recursive: true);
      }
    }
  }

  static Future<String> sha256OfFile(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }
}
