import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music/core/state/music_config.dart';
import 'package:music/core/state/music_library.dart';

TrackMeta _track(String id, {String title = 'Track'}) => TrackMeta(
  id: id,
  name: '$title.mp3',
  ext: 'mp3',
  title: title,
  artist: '',
  archiveSize: 10,
  archiveSha256: 'sha-$id',
  sourceSha256: 'src-$id',
);

void main() {
  late Directory tempDir;
  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('music_library_');
  });
  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  test('config roundtrip and validation', () {
    final config = MusicConfig(
      tracks: {'t1': _track('t1', title: 'Первый')},
      tree: [
        MusicTreeEntry.folder(
          id: 'f1',
          name: 'Папка',
          children: [
            MusicTreeEntry.track(id: 't1'),
            MusicTreeEntry.folder(id: 'f2', name: 'Вложенная'),
          ],
        ),
      ],
    );
    final restored = MusicConfig.parse(config.toPrettyJson());
    expect(restored.tracks['t1']!.title, 'Первый');
    expect(restored.tree.single.name, 'Папка');
    expect(restored.tree.single.children, hasLength(2));
    expect(
      () => MusicConfig.parse(
        '{"schemaVersion":1,"tracks":{},"tree":[{"type":"track","id":"missing"}]}',
      ),
      throwsA(isA<MusicConfigException>()),
    );
  });

  test('folders, mixed reorder, move and recursive play order', () async {
    final library = await MusicLibrary.load(
      Directory('${tempDir.path}/repo'),
      createIfMissing: true,
    );
    await library.createFolder('Папка A');
    final folderA = library.tree.single;
    await library.createFolder('Подпапка A1', parentId: folderA.id);
    await library.createFolder('Папка B');
    final folderB = library.tree[1];
    await library.addTrack(_track('t1', title: 'Трек 1'));
    await library.addTrack(_track('t2', title: 'Трек 2'));
    final entries = library.tree;
    await library.reorderChildren(
      orderedIds: [entries[2].id, entries[0].id, entries[3].id, entries[1].id],
    );
    expect(library.tree.map((e) => e.id).toList(), [
      't1',
      entries[0].id,
      't2',
      entries[1].id,
    ]);
    await library.moveTrack('t2', targetFolderId: folderA.id);
    expect(library.playOrder().map((t) => t.id).toList(), ['t1', 't2']);
    await library.renameTrack('t1', 'Новое имя');
    final reloaded = await MusicLibrary.load(Directory('${tempDir.path}/repo'));
    expect(reloaded.track('t1')!.title, 'Новое имя');
    expect(reloaded.tree.first.type, 'track');
    final removed = await reloaded.deleteFolder(folderA.id);
    expect(removed.map((t) => t.id), ['t2']);
    expect(reloaded.track('t2'), isNull);
    expect(reloaded.tree.any((e) => e.isFolder && e.id == folderB.id), isTrue);
  });
}
