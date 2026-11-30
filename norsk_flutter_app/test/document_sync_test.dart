import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:norsk_audio_groups/services/doc_links.dart';
import 'package:norsk_audio_groups/services/document_store.dart';
import 'package:norsk_audio_groups/services/document_sync.dart';
import 'package:norsk_audio_groups/services/folders.dart';
import 'package:norsk_audio_groups/services/sources/source.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'memory_source.dart';

/// Documents kept in memory, like on web (no files).
class MemoryDocumentStore extends DocumentStore {
  final docs = <String, Uint8List>{};
  String _key(DocFolder f, String name) => '${f.folder}/$name';
  Iterable<(String, int)> _all(DocFolder folder) =>
    [for (final e in docs.entries) if (e.key.startsWith('${folder.folder}/')) (e.key.substring(folder.folder.length + 1), e.value.length)];
  @override Future<List<DocEntry>> list(DocFolder folder) async => DocumentStore.sorted([
    for (final (name, size) in _all(folder)) if (DocumentStore.isDocument(folder, name)) DocEntry(name, size)]);
  @override Future<Set<String>> folders(DocFolder folder) async => foldersOf([for (final (name, _) in _all(folder)) name]);
  @override Future<void> createFolder(DocFolder folder, String path) async => docs[_key(folder, '$path/$folderMarker')] = Uint8List(0);
  @override Future<void> deleteFolder(DocFolder folder, String path) async => docs.remove(_key(folder, '$path/$folderMarker'));
  @override Future<bool> exists(DocFolder folder, String name) async => docs.containsKey(_key(folder, name));
  @override Future<Uint8List> read(DocFolder folder, String name) async => docs[_key(folder, name)]!;
  @override Future<String?> filePath(DocFolder folder, String name) async => null;
  @override Future<void> write(DocFolder folder, String name, Uint8List bytes) async => docs[_key(folder, name)] = bytes;
  @override Future<void> copyFile(DocFolder folder, String name, String sourcePath) => throw UnsupportedError('no files');
  @override Future<void> moveFile(DocFolder folder, String name, String sourcePath) => throw UnsupportedError('no files');
  @override Future<void> delete(DocFolder folder, String name) async => docs.remove(_key(folder, name));
}

Uint8List bytes(int n) => Uint8List.fromList(List.filled(n, 7));

void main() {
  late MemorySource remote;
  late SourceDocumentStore there;
  setUp(() { remote = MemorySource(); there = SourceDocumentStore(remote); });

  Map<String, int> remoteFiles(DocFolder f) => {
    for (final e in remote.files.entries) if (e.key.startsWith('${f.path}/')) e.key.substring(f.path.length + 1): e.value.$1.length};

  for (final files in [false, true]) {
    test('copies missing files both ways, skips equal sizes and reports different sizes (${files ? 'files' : 'web'})', () async {
      final DocumentStore store;
      Directory? tmp;
      if (files) { tmp = await Directory.systemTemp.createTemp('docs'); store = FileDocumentStore(root: tmp.path); }
      else { store = MemoryDocumentStore(); }
      try {
        await store.write(DocFolder.pictures, 'local.jpg', bytes(3));     // only here → uploaded
        await store.write(DocFolder.pictures, 'same.png', bytes(5));      // equal → skipped
        await there.write(DocFolder.pictures, 'same.png', bytes(5));
        await store.write(DocFolder.pdf, 'differs.pdf', bytes(10));       // different size → conflict
        await there.write(DocFolder.pdf, 'differs.pdf', bytes(12));
        await there.write(DocFolder.pdf, 'remote.pdf', bytes(4));         // only there → downloaded
        await remote.writeBytes('document/pdf/notes.txt', bytes(1), 'text/plain');     // wrong type → ignored
        await remote.writeBytes('document/pdf/sub/x.pdf', bytes(1), 'application/pdf'); // in a subfolder → downloaded
        await remote.writeBytes('document/pdf/.hidden/y.pdf', bytes(1), 'application/pdf'); // in a hidden folder → ignored
        await store.write(DocFolder.pictures, 'Trips/2024/b.png', bytes(2));      // in a subfolder → uploaded
        await store.createFolder(DocFolder.sheets, 'Empty/Inner');                // empty folder → created there
        await there.createFolder(DocFolder.pdf, 'Remote empty');                  // and here

        final progress = <(int, int)>[];
        final report = await DocumentSync(there, store).run(onProgress: (d, t, _) => progress.add((d, t)));

        expect(report.errors, isEmpty);
        expect((report.uploaded, report.downloaded, report.unchanged), (2, 2, 1));
        expect(report.conflicts.single.name, 'differs.pdf');
        expect((report.conflicts.single.localSize, report.conflicts.single.remoteSize), (10, 12));
        expect(progress.last, (4, 4));
        expect(remoteFiles(DocFolder.pictures), {'local.jpg': 3, 'same.png': 5, 'Trips/2024/b.png': 2});
        expect(await store.read(DocFolder.pdf, 'sub/x.pdf'), bytes(1));
        expect(await there.folders(DocFolder.sheets), {'Empty', 'Empty/Inner'});
        expect(await store.folders(DocFolder.pdf), {'Remote empty', 'sub'});
        expect(remote.files['document/pictures/local.jpg']!.$2, 'image/jpeg');
        expect((await store.list(DocFolder.pdf)).map((e) => (e.name, e.size)), [('differs.pdf', 10), ('remote.pdf', 4), ('sub/x.pdf', 1)]);
        expect(await store.read(DocFolder.pdf, 'differs.pdf'), bytes(10), reason: 'a conflict changes nothing');
        expect(remoteFiles(DocFolder.pdf)['differs.pdf'], 12);
        if (tmp != null) {
          expect(await tmp.list(recursive: true).where((e) => e.path.endsWith('.partial')).isEmpty, isTrue);
          expect(File(p.join(tmp.path, 'document', 'pdf', 'remote.pdf')).existsSync(), isTrue);
        }

        // A second run finds everything in place.
        final again = await DocumentSync(there, store).run();
        expect((again.uploaded, again.downloaded, again.unchanged, again.conflicts.length), (0, 0, 5, 1));
        expect(remote.files.keys.where((k) => k.endsWith(folderMarker)).toSet(),
          {'document/sheets/Empty/Inner/.folder', 'document/pdf/Remote empty/.folder'}, reason: 'no markers for folders with files');
      } finally {
        await tmp?.delete(recursive: true);
      }
    });
  }

  test('an unreachable source stops the synchronization with a readable error', () async {
    remote.broken = true;
    expect(DocumentSync(there, MemoryDocumentStore()).run(), throwsA(isA<SourceException>()));
  });

  test('the file store keeps only documents of the folder, and replaces by name', () async {
    final tmp = await Directory.systemTemp.createTemp('docs');
    try {
      final store = FileDocumentStore(root: tmp.path);
      await store.write(DocFolder.sheets, 'b.xlsx', bytes(2));
      await store.write(DocFolder.sheets, 'A.xlsx', bytes(1));
      await store.write(DocFolder.sheets, 'A.xlsx', bytes(3));
      File(p.join(tmp.path, 'document', 'sheets', 'x.xlsx.partial')).writeAsBytesSync([1]);
      File(p.join(tmp.path, 'document', 'sheets', 'readme.txt')).writeAsBytesSync([1]);
      expect((await store.list(DocFolder.sheets)).map((e) => (e.name, e.size)), [('A.xlsx', 3), ('b.xlsx', 2)]);
      await store.delete(DocFolder.sheets, 'A.xlsx');
      expect(await store.exists(DocFolder.sheets, 'A.xlsx'), isFalse);
      // Folders are real folders, at any depth.
      await store.write(DocFolder.sheets, 'Year/Term 1/c.xlsx', bytes(4));
      await store.createFolder(DocFolder.sheets, 'Empty');
      expect(File(p.join(tmp.path, 'document', 'sheets', 'Year', 'Term 1', 'c.xlsx')).existsSync(), isTrue);
      expect((await store.list(DocFolder.sheets)).map((e) => (e.name, e.folder, e.fileName)),
        [('b.xlsx', '', 'b.xlsx'), ('Year/Term 1/c.xlsx', 'Year/Term 1', 'c.xlsx')]);
      expect(await store.folders(DocFolder.sheets), {'Year', 'Year/Term 1', 'Empty'});
      await store.deleteFolder(DocFolder.sheets, 'Empty');
      await expectLater(store.deleteFolder(DocFolder.sheets, 'Year'), throwsA(isA<FileSystemException>()), reason: 'only an empty folder');
      expect(await store.folders(DocFolder.sheets), {'Year', 'Year/Term 1'});
    } finally {
      await tmp.delete(recursive: true);
    }
  });

  test('helpers', () {
    expect(DocFolder.forFile('Photo.JPEG'), DocFolder.pictures);
    expect(DocFolder.forFile('table.xlsx'), DocFolder.sheets);
    expect(DocFolder.forFile('old.xls'), isNull);
    expect(documentMimeType('a.gif'), 'image/gif');
    expect(formatBytes(512), '512 B');
    expect(formatBytes(1536), '1.5 KB');
    expect(validDocumentName('a/b.png'), isFalse);
    expect(normalizeLink('example.com/x'), 'https://example.com/x');
    expect(normalizeLink('http://a.no'), 'http://a.no');
    expect(normalizeLink('ftp://a.no'), isNull);
    expect(normalizeLink('not a link'), isNull);
  });

  test('links: create, read, update and delete', () async {
    SharedPreferences.setMockInitialValues({});
    final b = await DocLinks.create('beta', 'https://b.no');
    await DocLinks.create('Alpha', 'https://a.no');
    expect((await DocLinks.all()).map((l) => l.name), ['Alpha', 'beta']);
    await DocLinks.update(DocLink(b.id, 'Beta', 'https://b2.no'));
    expect((await DocLinks.all()).last.url, 'https://b2.no');
    await DocLinks.delete(b.id);
    expect((await DocLinks.all()).map((l) => l.name), ['Alpha']);
  });
}
