import 'dart:io';

import 'archive_models.dart';

abstract interface class SevenZipBackend {
  Future<void> createArchive({
    required Directory sourceDir,
    required File outputFile,
    required String password,
  });

  /// Creates an archive from absolute file/folder paths. 7z stores the
  /// basenames at the archive root. A null password creates a plain archive.
  Future<void> createArchiveFromPaths({
    required List<String> sourcePaths,
    required File outputFile,
    String? password,
  });

  Future<void> testArchive({required File archive, String? password});

  Future<ArchiveListing> inspectArchive({
    required File archive,
    String? password,
  });

  Future<void> extractArchive({
    required File archive,
    required Directory destination,
    String? password,
  });

  Future<VerificationReport> verifyArchive({
    required File archive,
    required String password,
  });

  Future<VerificationReport> verifyPlainArchive({required File archive});

  Future<bool> archiveNeedsPassword({required File archive});
}
