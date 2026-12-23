import 'dart:io';

import 'archive_errors.dart';
import 'archive_models.dart';
import 'process_runner.dart';
import 'seven_zip_backend.dart';
import 'seven_zip_parser.dart';

/// Thin adapter around the 7z command line tool.
///
/// Passwords are always supplied through stdin, never as command line
/// arguments, so they do not leak through process listings.
class SevenZipService implements SevenZipBackend {
  SevenZipService({
    required this.executable,
    this.runner = const SystemProcessRunner(),
  });

  final String executable;
  final ProcessRunner runner;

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

    final output = await _run(
      ['a', '-t7z', '-p', '-mhe=on', '-y', outputFile.absolute.path, '.'],
      workingDirectory: sourceDir.path,
      password: password,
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
      if (!await FileSystemEntity.type(path)
          .then((t) => t != FileSystemEntityType.notFound)) {
        throw ArchiveException(
          ArchiveErrorCode.ioFailure,
          'Source path does not exist: $path',
        );
      }
    }
    await outputFile.parent.create(recursive: true);
    final args = <String>[
      'a',
      '-t7z',
      if (password != null) ...['-p', '-mhe=on'],
      '-y',
      outputFile.absolute.path,
      ...sourcePaths,
    ];
    final output = await _run(args, password: password);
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

  /// Runs `7z t`; succeeds only when archive integrity and password are valid.
  @override
  Future<void> testArchive({required File archive, String? password}) async {
    if (password != null) {
      _validatePassword(password);
    }
    await _ensureArchiveExists(archive);
    final output = await _run([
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
    final output = await _run([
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
    return parseListing(output.stdout);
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

    // Refuse path traversal before touching the destination.
    final listing = await inspectArchive(archive: archive, password: password);
    for (final entry in listing.entries) {
      _validateEntryPath(entry.path);
    }

    final output = await _run([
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

  /// Mandatory verification pipeline:
  /// 1) `7z t` succeeds with password;
  /// 2) encrypted headers cannot be listed without the password;
  /// 3) every non-empty file is encrypted and uses 7zAES.
  @override
  Future<VerificationReport> verifyArchive({
    required File archive,
    required String password,
  }) async {
    _validatePassword(password);
    await _ensureArchiveExists(archive);

    await testArchive(archive: archive, password: password);

    final headerProbe = await _run([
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
    final probe = await _run([
      'l',
      '-slt',
      '-t7z',
      '-y',
      archive.absolute.path,
    ], password: null);
    if (probe.exitCode != 0) {
      // Headers are encrypted (or the archive is unreadable); in either case
      // extraction needs a password attempt before it can proceed.
      return true;
    }
    final listing = parseListing(probe.stdout);
    if (listing.hasAnyAesMethod) {
      return true;
    }
    return listing.nonEmptyFiles.any((entry) => entry.encrypted);
  }

  ArchiveListing parseListing(String output) => parseSevenZipListing(output);

  Future<ProcessOutput> _run(
    List<String> args, {
    String? workingDirectory,
    required String? password,
  }) async {
    final stdinText = password == null ? null : '$password\n';
    try {
      return await runner.run(
        executable,
        args,
        workingDirectory: workingDirectory,
        stdinText: stdinText,
      );
    } on ArchiveProcessStartException catch (error) {
      throw ArchiveException(
        ArchiveErrorCode.sevenZipNotFound,
        'Could not start 7z executable: $executable',
        cause: error.cause,
      );
    } on ArchiveProcessTimeoutException catch (error) {
      throw ArchiveException(
        ArchiveErrorCode.processFailed,
        '7z operation timed out after ${error.timeout.inSeconds}s.',
      );
    } on ProcessException catch (error) {
      throw ArchiveException(
        ArchiveErrorCode.sevenZipNotFound,
        'Could not start 7z executable: $executable',
        cause: error,
      );
    }
  }

  String _diagnostics(ProcessOutput output) {
    final combined = [
      if (output.stderr.trim().isNotEmpty) output.stderr.trim(),
      if (output.stdout.trim().isNotEmpty) output.stdout.trim(),
    ].join('\n');
    if (combined.length <= 2000) {
      return combined;
    }
    return combined.substring(combined.length - 2000);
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

  Future<void> _ensureArchiveExists(File archive) async {
    if (!await archive.exists()) {
      throw ArchiveException(
        ArchiveErrorCode.archiveNotFound,
        'Archive does not exist: ${archive.path}',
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
}
