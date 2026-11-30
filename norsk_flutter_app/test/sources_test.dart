import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:norsk_audio_groups/models/chat.dart';
import 'package:norsk_audio_groups/models/entities.dart';
import 'package:norsk_audio_groups/services/folders.dart';
import 'package:norsk_audio_groups/services/media_library.dart';
import 'package:norsk_audio_groups/services/media_store.dart';
import 'package:norsk_audio_groups/services/sources/s3_client.dart';
import 'package:norsk_audio_groups/services/sources/sources.dart';
import 'package:path/path.dart' as p;
import 'memory_source.dart';

/// Records each request and answers with [reply].
class _Adapter implements HttpClientAdapter {
  _Adapter(this.reply);
  final ResponseBody Function(RequestOptions o) reply;
  final requests = <RequestOptions>[];
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async { requests.add(o); return reply(o); }
  @override void close({bool force = false}) {}
}

S3Settings settings({String endpoint = 'https://acc.r2.cloudflarestorage.com', String bucket = 'my-bucket',
    String region = 'auto', String style = 'path'}) =>
  S3Settings(id: 'x', name: 'Mine', endpoint: endpoint, accessKeyId: 'AKID', secretAccessKey: 'SECRET/key+x',
    bucket: bucket, region: region, addressingStyle: style);

void main() {
  final fixed = DateTime.utc(2026, 11, 29, 8, 5, 9);

  // The expected signatures were computed with botocore's S3SigV4Auth for the same requests, at the same
  // time, with payload signing off (UNSIGNED-PAYLOAD).
  test('SigV4: path style, with a key that needs encoding', () {
    final (url, headers) = S3Client(settings(), now: () => fixed).sign('GET', 'media/audio/Lesson 1 æ.m4a');
    expect(url, 'https://acc.r2.cloudflarestorage.com/my-bucket/media/audio/Lesson%201%20%C3%A6.m4a');
    expect(headers['x-amz-date'], '20261129T080509Z');
    expect(headers['authorization'], 'AWS4-HMAC-SHA256 Credential=AKID/20261129/auto/s3/aws4_request, '
      'SignedHeaders=host;x-amz-content-sha256;x-amz-date, '
      'Signature=c90bc22d08ebe0879f36e44b76cd8fcde6e98c0ab9b878fe5fb223baf82a8314');
  });

  test('SigV4: virtual-hosted style, with a sorted, encoded query', () {
    final client = S3Client(settings(endpoint: 'https://s3.eu-central-003.backblazeb2.com', region: 'eu-central-003', style: 'virtual'),
      now: () => fixed);
    final (url, headers) = client.sign('GET', '', query: {'list-type': '2', 'prefix': 'media/audio/', 'max-keys': '1000', 'continuation-token': 'a/b='});
    expect(url, 'https://my-bucket.s3.eu-central-003.backblazeb2.com/?continuation-token=a%2Fb%3D&list-type=2&max-keys=1000&prefix=media%2Faudio%2F');
    expect(headers['authorization'], endsWith('Signature=e79fa21675244f02eb9a08be4fc180b25c2c047b795ff5620d0930b1e304ccd6'));
  });

  test('listing follows continuation tokens and skips folder markers', () async {
    final adapter = _Adapter((o) {
      final second = o.uri.queryParameters['continuation-token'] == 't2';
      final xml = '<ListBucketResult>'
        '${second ? '<Contents><Key>media/audio/b.m4a</Key><Size>7</Size></Contents>'
                  : '<Contents><Key>media/audio/</Key><Size>0</Size></Contents><Contents><Key>media/audio/a.m4a</Key><Size>5</Size></Contents>'
                    '<IsTruncated>true</IsTruncated><NextContinuationToken>t2</NextContinuationToken>'}'
        '</ListBucketResult>';
      return ResponseBody.fromString(xml, 200, headers: {'content-type': ['application/xml']});
    });
    final files = await S3Client(settings(), dio: Dio()..httpClientAdapter = adapter).list('media/audio/');
    expect(files.map((f) => (f.key, f.size)), [('media/audio/a.m4a', 5), ('media/audio/b.m4a', 7)]);
    expect(adapter.requests, hasLength(2));
  });

  test('an S3 error becomes a readable SourceException', () async {
    final adapter = _Adapter((_) => ResponseBody.fromString(
      '<Error><Code>AccessDenied</Code><Message>Access Denied</Message></Error>', 403, headers: {'content-type': ['application/xml']}));
    expect(S3Client(settings(), dio: Dio()..httpClientAdapter = adapter).list(''),
      throwsA(isA<SourceException>().having((e) => e.message, 'message', contains('AccessDenied: Access Denied'))));
  });

  test('settings keep the server field names', () {
    final s = settings(style: 'virtual');
    final back = S3Settings.fromJson(jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>);
    expect((back.endpoint, back.bucket, back.addressingStyle, back.secretAccessKey), (s.endpoint, 'my-bucket', 'virtual', 'SECRET/key+x'));
    expect(s.toJson().keys, containsAll(['endpoint_url', 'access_key_id', 'secret_access_key', 'bucket', 'region', 'addressing_style']));
  });

  test('shared sources: the groups they belong to', () {
    final info = SharedSourceInfo.fromJson({'id': 's1', 'name': 'School', 'groups': [{'id': 'g1', 'name': 'A'}, {'id': 'g2', 'name': 'B'}]});
    expect((info.hasGroup('g2'), info.hasGroup('g3')), (true, false));
    expect(info.groups.map((g) => g.$2), ['A', 'B']);
  });

  test('media library: items with icons, names without extensions, delete removes both', () async {
    final source = MemorySource();
    final library = MediaLibrary(source);
    const item = MediaItem(MediaKind.audio, 'Lesson 1.m4a');
    expect((item.key, item.iconKey, item.name, item.mimeType), ('media/audio/Lesson 1.m4a', 'media/audio_icon/Lesson 1.m4a', 'Lesson 1', 'audio/mp4'));
    await source.writeBytes(item.key, Uint8List(4), 'audio/mp4');
    expect((await library.list(MediaKind.audio)).items, isEmpty, reason: 'only items with an icon are listed');
    await library.saveIcon(item, Uint8List(2), 'image/png');
    expect((await library.list(MediaKind.audio)).items.single.name, 'Lesson 1');
    expect(await library.nameTaken(MediaKind.audio, '', 'Lesson 1'), isTrue);
    expect(await library.nameTaken(MediaKind.audio, 'Other', 'Lesson 1'), isFalse);
    expect(await library.nameTaken(MediaKind.video, '', 'Lesson 1'), isFalse);
    expect((await library.info(item))?.size, 4);
    await library.delete(item);
    expect(source.files, isEmpty);
  });

  test('media library: folders, kept by their files or by a marker when empty', () async {
    final source = MemorySource();
    final library = MediaLibrary(source);
    const item = MediaItem(MediaKind.picture, 'Trips/2024/Bergen.jpg');
    expect((item.key, item.iconKey, item.name, item.fileName, item.folder),
      ('media/pictures/Trips/2024/Bergen.jpg', 'media/picture_icon/Trips/2024/Bergen.jpg', 'Bergen', 'Bergen.jpg', 'Trips/2024'));
    await library.saveIcon(item, Uint8List(2), 'image/png');
    await library.saveIcon(const MediaItem(MediaKind.picture, 'Top.jpg'), Uint8List(2), 'image/png');
    await library.createFolder(MediaKind.picture, 'Empty');
    final listing = await library.list(MediaKind.picture);
    expect(listing.items.map((i) => i.path), ['Trips/2024/Bergen.jpg', 'Top.jpg']);
    expect(listing.folders, {'Trips', 'Trips/2024', 'Empty'});
    expect(subfoldersOf(listing.folders, ''), ['Empty', 'Trips']);
    expect(listing.itemsIn('').map((i) => i.name), ['Top']);
    expect(listing.itemsIn('Trips/2024').map((i) => i.name), ['Bergen']);
    expect((listing.isEmpty('Empty'), listing.isEmpty('Trips')), (true, false));
    expect(await library.nameTaken(MediaKind.picture, 'Trips/2024', 'Bergen'), isTrue);
    expect(await library.nameTaken(MediaKind.picture, 'Trips', 'Bergen'), isFalse);
    await library.deleteFolder(MediaKind.picture, 'Empty');
    expect((await library.list(MediaKind.picture)).folders, {'Trips', 'Trips/2024'});
    expect(library.folderFits(MediaKind.picture, 'a' * 2000), isFalse);
  });

  test('an uploaded file goes into Media by its extension', () {
    expect([for (final n in ['a.JPG', 'b.heic', 'c.mov', 'd.mp4', 'e.mp3', 'f.m4a', 'g.WAV', 'h.pdf', 'noext'])
      mediaKindFor(n)], [MediaKind.picture, MediaKind.picture, MediaKind.video, MediaKind.video,
        MediaKind.audio, MediaKind.audio, MediaKind.audio, null, null]);
    expect(extensionFor(mimeTypeFor('x.gif', MediaKind.picture)), '.gif');
  });

  test('folder helpers', () {
    expect((parentFolder('a/b/c.jpg'), parentFolder('c.jpg'), baseName('a/b/c.jpg')), ('a/b', '', 'c.jpg'));
    expect(joinPath('', 'x'), 'x');
    expect(joinPath('a', 'x'), 'a/x');
    expect(foldersOf(['a/b/x.jpg', 'c/.folder', 'y.jpg', '.hidden/z.jpg']), {'a', 'a/b', 'c'});
    expect([validPathPart('ok'), validPathPart('.x'), validPathPart('a/b'), validPathPart(' a'), validPathPart('')], [true, false, false, false, false]);
    expect(folderEmpty('a', {'a', 'a/b'}, const []), isFalse);
    expect(folderEmpty('a/b', {'a', 'a/b'}, const ['a/x.jpg']), isTrue);
  });

  test('the local source keeps files under their keys and lists by prefix', () async {
    final tmp = await Directory.systemTemp.createTemp('local');
    try {
      final local = LocalSource(root: tmp.path);
      await local.writeBytes('media/audio/a.m4a', Uint8List.fromList([1, 2, 3]), 'audio/mp4');
      await local.writeBytes('media/audio_icon/a.m4a', Uint8List.fromList([1]), 'image/png');
      File(p.join(tmp.path, 'media', 'audio', 'b.m4a.partial')).writeAsBytesSync([1]);
      expect((await local.list('media/audio/')).map((f) => (f.key, f.size)), [('media/audio/a.m4a', 3)]);
      expect((await local.info('media/audio/a.m4a'))?.size, 3);
      expect(await local.read('media/audio/a.m4a'), [1, 2, 3]);
      await local.delete('media/audio/a.m4a');
      expect(await local.exists('media/audio/a.m4a'), isFalse);
      await local.delete('media/audio/a.m4a'); // already gone: fine
    } finally { await tmp.delete(recursive: true); }
  });

  test('recordings and attachments refer to files in sources', () {
    final audio = RecordingAudio.fromJson({'status': 'ready', 'created_at': 'x', 'start_ms': [0], 'end_ms': [1000], 'source_key': 'media/audio/a.m4a'});
    expect(audio.sourceKey, 'media/audio/a.m4a');
    expect(RecordingAudio.fromJson(audio.toJson()).sourceKey, 'media/audio/a.m4a');
    expect(audio.withLocalFile('nb.m4a').sourceKey, 'media/audio/a.m4a');

    final a = ChatAttachment.fromJson({'kind': 'audio', 'name': 'a.m4a', 'sourceId': 's1', 'key': 'chat/g/1_a.m4a', 'mimeType': 'audio/mp4'});
    expect((a.inSource, a.url, a.thumbnailUrl), (true, '', null));
    expect(a.toJson(), {'kind': 'audio', 'name': 'a.m4a', 'sourceId': 's1', 'key': 'chat/g/1_a.m4a', 'mimeType': 'audio/mp4'});
  });
}
