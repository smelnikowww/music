import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music/core/archive/archive_errors.dart';
import 'package:music/core/archive/seven_zip.dart';
import 'package:music/core/archive/seven_zip_locator.dart';
import 'package:music/core/archive/track_archive_service.dart';

void main() {
  String? sevenZip;
  try {
    sevenZip = SevenZipLocator(environment: Platform.environment).locate();
  } on ArchiveException {
    sevenZip = null;
  }
  const password = 'Music-Test-Password-2026!';

  test('creates verified encrypted track archive and extracts it', () async {
    final exe = sevenZip;
    if (exe == null) {
      markTestSkipped('7z is not installed');
      return;
    }
    final temp = await Directory.systemTemp.createTemp('music_archive_');
    addTearDown(() => temp.delete(recursive: true));
    final backend = SevenZipService(executable: exe);
    final service = TrackArchiveService(
      backend: backend,
      tempRoot: Directory('${temp.path}/tmp'),
    );
    final source = File('${temp.path}/song.wav')
      ..writeAsBytesSync(List.generate(4096, (i) => i % 251));
    final archive = File('${temp.path}/track.7z');
    await service.createArchive(
      source: source,
      outputFile: archive,
      password: password,
    );
    await service.verifyArchive(archive: archive, password: password);
    await expectLater(
      service.verifyArchive(archive: archive, password: 'wrong'),
      throwsA(isA<ArchiveException>()),
    );
    final destination = File('${temp.path}/cache/song.wav');
    await service.extractArchive(
      archive: archive,
      destination: destination,
      password: password,
    );
    expect(await destination.readAsBytes(), await source.readAsBytes());
    final bytes = await archive.readAsBytes();
    bytes[bytes.length ~/ 2] ^= 0xFF;
    await archive.writeAsBytes(bytes);
    await expectLater(
      service.extractArchive(
        archive: archive,
        destination: File('${temp.path}/cache2/song.wav'),
        password: password,
      ),
      throwsA(isA<ArchiveException>()),
    );
  });
}
