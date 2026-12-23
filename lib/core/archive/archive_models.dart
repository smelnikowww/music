class ArchiveEntry {
  const ArchiveEntry({
    required this.path,
    required this.size,
    required this.isDirectory,
    required this.encrypted,
    required this.method,
  });

  final String path;
  final int size;
  final bool isDirectory;
  final bool encrypted;
  final String method;

  bool get isNonEmptyFile => !isDirectory && size > 0;

  bool get hasAesEncryption => encrypted && method.contains('7zAES');
}

class ArchiveListing {
  const ArchiveListing({
    required this.entries,
    required this.archiveMethod,
    required this.allMethods,
  });

  final List<ArchiveEntry> entries;
  final String archiveMethod;
  final Set<String> allMethods;

  Iterable<ArchiveEntry> get nonEmptyFiles =>
      entries.where((entry) => entry.isNonEmptyFile);

  bool get hasAnyAesMethod =>
      allMethods.any((method) => method.contains('7zAES'));
}

class VerificationReport {
  const VerificationReport({
    required this.archivePath,
    required this.entryCount,
    required this.nonEmptyFileCount,
    required this.methods,
  });

  final String archivePath;
  final int entryCount;
  final int nonEmptyFileCount;
  final Set<String> methods;
}
