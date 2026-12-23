import 'dart:io';

import 'package:flutter/services.dart';

import 'archive_errors.dart';
import 'archive_models.dart';
import 'seven_zip_backend.dart';
import 'seven_zip_parser.dart';

/// 7-Zip backend that calls the in-process 7-Zip SDK through a JNI bridge.
class AndroidSevenZipService implements SevenZipBackend {
  AndroidSevenZipService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('music/7z');

  final MethodChannel _channel;

  Future<_NativeResult> _execute(
    List<String> args, {
    String? password,
    String? workingDirectory,
  }) async {
    try {
      final result = await _channel.invokeMethod<List<dynamic>>('execute', {
        'args': ['7zz', ...args],
        'password': password,
        'workingDirectory': workingDirectory,
      });
      if (result == null || result.length < 3) {
        throw const ArchiveException(
          ArchiveErrorCode.processFailed,
          '7z JNI bridge returned an invalid result.',
        );
      }
      final rawCode = result[0];
      final exitCode = rawCode is int
          ? rawCode
          : int.tryParse(rawCode?.toString() ?? '') ?? 1;
      return _NativeResult(
        exitCode: exitCode,
        stdout: (result[1] ?? '').toString(),
        stderr: (result[2] ?? '').toString(),
      );
    } on PlatformException catch (error) {
      throw ArchiveException(
        ArchiveErrorCode.sevenZipNotFound,
        'Не удалось вызвать 7-Zip JNI: ${error.message}',
        cause: error.details,
      );
    } on MissingPluginException catch (error) {
      throw ArchiveException(
        ArchiveErrorCode.sevenZipNotFound,
        '7-Zip JNI мост недоступен.',
        cause: error,
      );
    }
  }

  @override
  Future<void> createArchive({
    required Directory sourceDir,
    required File outputFile,
    required String password,
  }) async {
    _validatePassword(password);
    if (!await sourceDir.exists()) {
      throw ArchiveException(
        ArchiveErrorCode.ioFailure,
        'Source directory does not exist: ${sourceDir.path}',
      );
    }
    await outputFile.parent.create(recursive: true);
    final output = await _execute(
      ['a', '-t7z', '-p', '-mhe=on', '-y', outputFile.absolute.path, '.'],
      password: password,
      workingDirectory: sourceDir.path,
    );
    if (output.exitCode != 0) {
      throw ArchiveException(
        ArchiveErrorCode.processFailed,
        '7z failed to create archive (exit ${output.exitCode}).',
        cause: _diagnostics(output),
      );
    }
    if (!await outputFile.exists()) {
      throw const ArchiveException(
        ArchiveErrorCode.ioFailure,
        '7z reported success but archive file is missing.',
      );
    }
  }

  @override
  Future<void> createArchiveFromPaths({
    required List<String> sourcePaths,
    required File outputFile,
    String? password,
  }) async {
    if (sourcePaths.isEmpty) {
      throw const ArchiveException(
        ArchiveErrorCode.ioFailure,
        'No source paths were provided.',
      );
    }
    if (password != null) {
      _validatePassword(password);
    }
    for (final path in sourcePaths) {
      final type = await FileSystemEntity.type(path);
      if (type == FileSystemEntityType.notFound) {
        throw ArchiveException(
          ArchiveErrorCode.ioFailure,
          'Source path does not exist: $path',
        );
      }
    }
    await outputFile.parent.create(recursive: true);
    final output = await _execute([
      'a',
      '-t7z',
      if (password != null) ...['-p', '-mhe=on'],
      '-y',
      outputFile.absolute.path,
      ...sourcePaths,
    ], password: password);
    if (output.exitCode != 0) {
      throw ArchiveException(
        ArchiveErrorCode.processFailed,
        '7z failed to create archive (exit ${output.exitCode}).',
        cause: _diagnostics(output),
      );
    }
    if (!await outputFile.exists()) {
      throw const ArchiveException(
        ArchiveErrorCode.ioFailure,
        '7z reported success but archive file is missing.',
      );
    }
  }

  @override
  Future<void> testArchive({required File archive, String? password}) async {
    if (password != null) {
      _validatePassword(password);
    }
    await _ensureArchiveExists(archive);
    final output = await _execute([
      't',
      '-t7z',
      '-y',
      archive.absolute.path,
    ], password: password);
    if (output.exitCode != 0) {
      throw ArchiveException(
        ArchiveErrorCode.wrongPasswordOrCorrupt,
        'Archive integrity or password check failed.',
        cause: _diagnostics(output),
      );
    }
  }

  @override
  Future<ArchiveListing> inspectArchive({
    required File archive,
    String? password,
  }) async {
    if (password != null) {
      _validatePassword(password);
    }
    await _ensureArchiveExists(archive);
    final output = await _execute([
      'l',
      '-slt',
      '-t7z',
      '-y',
      archive.absolute.path,
    ], password: password);
    if (output.exitCode != 0) {
      throw ArchiveException(
        ArchiveErrorCode.invalidArchive,
        'Could not read archive listing (exit ${output.exitCode}).',
        cause: _diagnostics(output),
      );
    }
    return parseSevenZipListing(output.stdout);
  }

  @override
  Future<void> extractArchive({
    required File archive,
    required Directory destination,
    String? password,
  }) async {
    if (password != null) {
      _validatePassword(password);
    }
    await _ensureArchiveExists(archive);
    await destination.create(recursive: true);
    final listing = await inspectArchive(archive: archive, password: password);
    for (final entry in listing.entries) {
      _validateEntryPath(entry.path);
    }
    final output = await _execute([
      'x',
      '-t7z',
      '-y',
      '-o${destination.absolute.path}',
      archive.absolute.path,
    ], password: password);
    if (output.exitCode != 0) {
      throw ArchiveException(
        ArchiveErrorCode.processFailed,
        '7z failed to extract archive (exit ${output.exitCode}).',
        cause: _diagnostics(output),
      );
    }
  }

  @override
  Future<VerificationReport> verifyArchive({
    required File archive,
    required String password,
  }) async {
    _validatePassword(password);
    await _ensureArchiveExists(archive);
    await testArchive(archive: archive, password: password);

    final headerProbe = await _execute([
      'l',
      '-slt',
      '-t7z',
      '-y',
      archive.absolute.path,
    ], password: null);
    if (headerProbe.exitCode == 0) {
      throw const ArchiveException(
        ArchiveErrorCode.headersNotEncrypted,
        'Archive headers are readable without a password.',
      );
    }

    final listing = await inspectArchive(archive: archive, password: password);
    for (final entry in listing.nonEmptyFiles) {
      if (!entry.encrypted || !entry.method.contains('7zAES')) {
        throw ArchiveException(
          ArchiveErrorCode.dataNotEncrypted,
          'Unencrypted data entry: ${entry.path}',
        );
      }
    }
    if (!listing.hasAnyAesMethod) {
      throw const ArchiveException(
        ArchiveErrorCode.dataNotEncrypted,
        'No 7zAES encryption method was found in the archive.',
      );
    }
    return VerificationReport(
      archivePath: archive.absolute.path,
      entryCount: listing.entries.length,
      nonEmptyFileCount: listing.nonEmptyFiles.length,
      methods: listing.allMethods,
    );
  }

  @override
  Future<VerificationReport> verifyPlainArchive({required File archive}) async {
    await _ensureArchiveExists(archive);
    await testArchive(archive: archive, password: null);
    final listing = await inspectArchive(archive: archive, password: null);
    return VerificationReport(
      archivePath: archive.absolute.path,
      entryCount: listing.entries.length,
      nonEmptyFileCount: listing.nonEmptyFiles.length,
      methods: listing.allMethods,
    );
  }

  @override
  Future<bool> archiveNeedsPassword({required File archive}) async {
    await _ensureArchiveExists(archive);
    final probe = await _execute([
      'l',
      '-slt',
      '-t7z',
      '-y',
      archive.absolute.path,
    ], password: null);
    if (probe.exitCode != 0) {
      return true;
    }
    final listing = parseSevenZipListing(probe.stdout);
    if (listing.hasAnyAesMethod) {
      return true;
    }
    return listing.nonEmptyFiles.any((entry) => entry.encrypted);
  }

  Future<void> _ensureArchiveExists(File archive) async {
    if (!await archive.exists()) {
      throw ArchiveException(
        ArchiveErrorCode.archiveNotFound,
        'Archive does not exist: ${archive.path}',
      );
    }
  }

  void _validatePassword(String password) {
    if (password.isEmpty) {
      throw const ArchiveException(
        ArchiveErrorCode.invalidPassword,
        'Archive password must not be empty.',
      );
    }
    if (password.contains('\n') ||
        password.contains('\r') ||
        password.contains('\u0000')) {
      throw const ArchiveException(
        ArchiveErrorCode.invalidPassword,
        'Archive password must not contain newline or NUL characters.',
      );
    }
  }

  void _validateEntryPath(String path) {
    final normalized = path.replaceAll(r'\', '/');
    if (normalized.startsWith('/') ||
        normalized == '..' ||
        normalized.startsWith('../') ||
        normalized.contains('/../') ||
        RegExp(r'^[A-Za-z]:').hasMatch(normalized)) {
      throw ArchiveException(
        ArchiveErrorCode.unsafeArchivePath,
        'Unsafe path in archive: $path',
      );
    }
  }

  String _diagnostics(_NativeResult output) {
    final combined = [
      if (output.stderr.trim().isNotEmpty) output.stderr.trim(),
      if (output.stdout.trim().isNotEmpty) output.stdout.trim(),
    ].join('\n');
    if (combined.length <= 2000) {
      return combined;
    }
    return combined.substring(combined.length - 2000);
  }
}

class _NativeResult {
  const _NativeResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
}
