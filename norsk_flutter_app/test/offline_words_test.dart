import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:norsk_audio_groups/models/entities.dart';
import 'package:norsk_audio_groups/screens/recording_media_screen.dart';
import 'package:norsk_audio_groups/services/api.dart';
import 'package:norsk_audio_groups/services/offline_chapters.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'memory_source.dart';

/// The app's folders in a temporary folder.
class _TempPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _TempPaths(this.root);
  final String root;
  @override Future<String?> getApplicationDocumentsPath() async => root;
  @override Future<String?> getTemporaryPath() async => root;
}

void main() {
  late Directory tmp;
  setUp(() async { tmp = await Directory.systemTemp.createTemp('offline'); PathProviderPlatform.instance = _TempPaths(tmp.path); });
  tearDown(() async => tmp.delete(recursive: true));

  test('saving a recording locally downloads its words audio too, and removing it deletes them', () async {
    final source = MemorySource();
    await source.writeBytes('media/audio/Hei.m4a', Uint8List(10), 'audio/mp4');
    await source.writeBytes('media/audio/Ord/nb.m4a', Uint8List(4), 'audio/mp4');
    await source.writeBytes('media/audio/Ord/uk.mp3', Uint8List(5), 'audio/mpeg');
    final recording = Recording('own-1', '', 'Hei',
      {'nb': const RecordingAudio('ready', '', 0, null, [0], [1000], null, null, 'media/audio/Hei.m4a')},
      {'nb': ['Hei.']}, null, const RecordingInfo(), {
        'nb': const RecordingWords('private:mem', 'media/audio/Ord/nb.m4a', {'hei': (550, 936)}, fileName: 'nb.m4a', mimeType: 'audio/mp4'),
        'uk': const RecordingWords('private:mem', 'media/audio/Ord/uk.mp3', {'привіт': (100, 600)}, fileName: 'uk.mp3'),
      });
    final store = OfflineChapters(Api(), recordings: true);
    final progress = <double>[];

    final saved = await saveRecordingLocally(store, source, recording, 'media/audio/Hei.m4a', 'audio/mp4', 'Hei.m4a', progress.add);

    expect(saved.audio['nb']!.localFile, 'nb.m4a');
    expect((saved.words['nb']!.localFile, saved.words['uk']!.localFile), ('words-nb.m4a', 'words-uk.mp3'));
    expect(saved.info.sizeBytes, greaterThanOrEqualTo(10 + 4 + 5));
    expect(progress.last, 1);
    final loaded = (await store.load('own-1'))!;
    expect(loaded.words['uk']!.timings, {'привіт': (100, 600)});
    expect((await store.wordsFile(loaded, 'nb'))!.lengthSync(), 4);
    expect((await store.wordsFile(loaded, 'uk'))!.lengthSync(), 5);

    await store.remove('own-1');
    expect(Directory(p.join(tmp.path, 'local_recordings', 'own-1')).existsSync(), isFalse);
  });

  test('a words audio that is missing in the source stops the saving and leaves nothing behind', () async {
    final source = MemorySource();
    await source.writeBytes('media/audio/Hei.m4a', Uint8List(10), 'audio/mp4');
    final recording = Recording('own-2', '', 'Hei',
      {'nb': const RecordingAudio('ready', '', 0, null, [0], [1000], null, null, 'media/audio/Hei.m4a')},
      {'nb': ['Hei.']}, null, const RecordingInfo(),
      {'nb': const RecordingWords('private:mem', 'media/audio/gone.m4a', {'hei': (550, 936)})});
    final store = OfflineChapters(Api(), recordings: true);
    await expectLater(saveRecordingLocally(store, source, recording, 'media/audio/Hei.m4a', 'audio/mp4', 'Hei.m4a', (_) {}), throwsA(anything));
    expect(await store.load('own-2'), isNull);
    expect(Directory(p.join(tmp.path, 'local_recordings', 'own-2')).existsSync(), isFalse);
  });
}
