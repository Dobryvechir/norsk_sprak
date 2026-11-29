import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../document_web.dart' as browser;
import 'source.dart';

/// This device: files in the app's documents folder under their key (e.g. `<documents>/media/audio/x.m4a`),
/// or on web in the browser's IndexedDB. Documents themselves stay in DocumentStore (`document/<folder>`).
class LocalSource extends FileSource {
  LocalSource({this.root, this.name = 'Local'});
  /// Where the files are; defaults to the app's documents folder.
  final String? root;
  @override final String name;
  @override String get id => 'local';
  @override SourceType get type => SourceType.local;

  Future<String> _base() async => root ?? (await getApplicationDocumentsDirectory()).path;
  Future<File> _file(String key) async => File(p.joinAll([await _base(), ...key.split('/')]));

  @override Future<List<SourceFile>> list(String prefix) async {
    if (kIsWeb) {
      return [for (final (key, size, type) in await browser.listLocalFiles(prefix))
        SourceFile(key, size: size, mimeType: type.isEmpty ? null : type)];
    }
    final base = await _base();
    final slash = prefix.lastIndexOf('/');
    final dir = Directory(p.joinAll([base, ...prefix.substring(0, slash + 1).split('/').where((s) => s.isNotEmpty)]));
    if (!await dir.exists()) return const [];
    final result = <SourceFile>[];
    await for (final e in dir.list(recursive: true)) {
      if (e is! File || e.path.endsWith('.partial')) continue;
      final key = p.split(p.relative(e.path, from: base)).join('/');
      if (!key.startsWith(prefix)) continue;
      try { result.add(SourceFile(key, size: await e.length())); } catch (_) {}
    }
    return result..sort((a, b) => a.key.compareTo(b.key));
  }

  @override Future<SourceFile?> info(String key) async {
    if (kIsWeb) {
      final info = await browser.localFileInfo(key);
      return info == null ? null : SourceFile(key, size: info.$1, mimeType: info.$2.isEmpty ? null : info.$2);
    }
    final f = await _file(key);
    return await f.exists() ? SourceFile(key, size: await f.length()) : null;
  }

  @override Future<Uint8List> read(String key, {ProgressCallback? onProgress}) async {
    final bytes = kIsWeb ? await browser.readLocalFile(key) : await (await _file(key)).readAsBytes();
    if (bytes == null) throw SourceException('"$key" is not on this device');
    onProgress?.call(bytes.length, bytes.length);
    return bytes;
  }

  @override Future<void> download(String key, String path, {ProgressCallback? onProgress}) async {
    final f = await _file(key);
    await f.copy(path);
    final size = await f.length();
    onProgress?.call(size, size);
  }

  /// Writes through a `.partial` file, so a broken write never leaves half a file.
  Future<void> _replace(String key, Future<void> Function(File partial) fill) async {
    final target = await _file(key);
    await target.parent.create(recursive: true);
    final partial = File('${target.path}.partial');
    try { await fill(partial); await partial.rename(target.path); }
    catch (_) { try { await partial.delete(); } catch (_) {} rethrow; }
  }

  @override Future<void> writeBytes(String key, Uint8List bytes, String mimeType, {ProgressCallback? onProgress}) async {
    if (kIsWeb) { await browser.writeLocalFile(key, bytes, mimeType); }
    else { await _replace(key, (f) => f.writeAsBytes(bytes, flush: true)); }
    onProgress?.call(bytes.length, bytes.length);
  }

  @override Future<void> writeFile(String key, String path, String mimeType, {ProgressCallback? onProgress}) async {
    await _replace(key, (f) => File(path).copy(f.path));
    final size = await File(path).length();
    onProgress?.call(size, size);
  }

  @override Future<void> delete(String key) async {
    if (kIsWeb) { await browser.deleteLocalFile(key); return; }
    final f = await _file(key);
    if (await f.exists()) await f.delete();
  }
}
