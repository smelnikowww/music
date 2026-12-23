import 'archive_models.dart';

final RegExp _keyValuePattern = RegExp(r'^([^=]+?) = (.*)$');

ArchiveListing parseSevenZipListing(String output) {
  final blocks = <Map<String, String>>[];
  var current = <String, String>{};

  void flush() {
    if (current.isNotEmpty) {
      blocks.add(current);
      current = <String, String>{};
    }
  }

  for (final rawLine in output.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trimRight();
    if (line.isEmpty || line == '----------') {
      flush();
      continue;
    }
    final match = _keyValuePattern.firstMatch(line);
    if (match == null) {
      continue;
    }
    final key = match.group(1)!.trim();
    final value = match.group(2)!.trim();
    current[key] = value;
  }
  flush();

  String archiveMethod = '';
  final entries = <ArchiveEntry>[];
  for (final block in blocks) {
    final path = block['Path'];
    if (path == null || path.isEmpty) {
      continue;
    }
    final method = block['Method'] ?? '';
    final type = block['Type'];
    final isArchiveBlock =
        type == '7z' ||
        (block.containsKey('Headers Size') &&
            block.containsKey('Physical Size'));
    if (isArchiveBlock) {
      if (method.isNotEmpty) {
        archiveMethod = method;
      }
      continue;
    }
    final folder = block['Folder'] == '+';
    final attributes = block['Attributes'] ?? '';
    final isDirectory =
        folder || attributes.startsWith('D') || attributes.contains(' D');
    final size = int.tryParse((block['Size'] ?? '0').replaceAll(' ', '')) ?? 0;
    entries.add(
      ArchiveEntry(
        path: path,
        size: size,
        isDirectory: isDirectory,
        encrypted: block['Encrypted'] == '+',
        method: method,
      ),
    );
  }

  final methods = <String>{};
  if (archiveMethod.isNotEmpty) {
    methods.add(archiveMethod);
  }
  for (final entry in entries) {
    if (entry.method.isNotEmpty) {
      methods.add(entry.method);
    }
  }

  return ArchiveListing(
    entries: entries,
    archiveMethod: archiveMethod,
    allMethods: methods,
  );
}
