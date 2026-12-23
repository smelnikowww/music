enum ArchiveErrorCode {
  sevenZipNotFound,
  processFailed,
  invalidPassword,
  archiveNotFound,
  invalidArchive,
  wrongPasswordOrCorrupt,
  headersNotEncrypted,
  dataNotEncrypted,
  unsafeArchivePath,
  ioFailure,
}

/// Error raised by the archive layer. Messages must never contain passwords.
class ArchiveException implements Exception {
  const ArchiveException(this.code, this.message, {this.cause});

  final ArchiveErrorCode code;
  final String message;
  final Object? cause;

  @override
  String toString() => 'ArchiveException(${code.name}): $message';
}
