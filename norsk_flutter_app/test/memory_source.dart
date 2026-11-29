import 'dart:io';
import 'dart:typed_data';
import 'package:norsk_audio_groups/services/sources/source.dart';

/// A source kept in memory, standing in for a private or shared bucket.
class MemorySource extends FileSource {
  MemorySource({this.id = 'private:mem', this.name = 'Memory', this.type = SourceType.private});
  @override final String id, name;
  @override final SourceType type;
  final files = <String, (Uint8List, String)>{};
  /// Makes every call fail, like a bucket that can't be reached.
  bool broken = false;

  void _check() { if (broken) throw const SourceException('unreachable'); }

  @override Future<List<SourceFile>> list(String prefix) async {
    _check();
    return [for (final e in files.entries) if (e.key.startsWith(prefix)) SourceFile(e.key, size: e.value.$1.length)]
      ..sort((a, b) => a.key.compareTo(b.key));
  }
  @override Future<SourceFile?> info(String key) async {
    _check();
    final f = files[key];
    return f == null ? null : SourceFile(key, size: f.$1.length, mimeType: f.$2);
  }
  @override Future<Uint8List> read(String key, {ProgressCallback? onProgress}) async {
    _check();
    final f = files[key];
    if (f == null) throw SourceException('missing $key');
    return f.$1;
  }
  @override Future<void> download(String key, String path, {ProgressCallback? onProgress}) async => File(path).writeAsBytesSync(await read(key));
  @override Future<void> writeBytes(String key, Uint8List bytes, String mimeType, {ProgressCallback? onProgress}) async {
    _check();
    files[key] = (bytes, mimeType);
  }
  @override Future<void> writeFile(String key, String path, String mimeType, {ProgressCallback? onProgress}) =>
    writeBytes(key, File(path).readAsBytesSync(), mimeType);
  @override Future<void> delete(String key) async { _check(); files.remove(key); }
}
