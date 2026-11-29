import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart' as p;
import '../l10n/l10n.dart';
import 'media_store.dart';
import 'sources/source.dart';

/// A saved picture, video or audio: the file `media/<kind.folder>/<fileName>` with its icon at
/// `media/<kind.iconFolder>/<fileName>`. [fileName] is the name the user gave plus an extension for its
/// type (e.g. `Trip.mp4`), so players recognise it and its type is known in every source.
class MediaItem {
  final MediaKind kind;
  final String fileName;
  /// In bytes, when known.
  final int? size;
  const MediaItem(this.kind, this.fileName, {this.size});
  /// The name without the extension added when saving.
  String get name => p.extension(fileName).isEmpty ? fileName : p.basenameWithoutExtension(fileName);
  String get key => 'media/${kind.folder}/$fileName';
  String get iconKey => 'media/${kind.iconFolder}/$fileName';
  String get mimeType => mimeTypeFor(fileName, kind);
}

/// Media in one source (Local, private or shared): every source has the same `media/...` folders.
class MediaLibrary {
  MediaLibrary(this.source);
  final FileSource source;

  /// The saved media of [kind] (those with an icon), by name.
  Future<List<MediaItem>> list(MediaKind kind) async {
    final prefix = 'media/${kind.iconFolder}/';
    final items = [for (final f in await source.list(prefix)) if (!f.key.substring(prefix.length).contains('/')) MediaItem(kind, f.name)];
    return items..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  /// Whether a [kind] named [name] (with any extension) is already saved, or has a leftover icon.
  Future<bool> nameTaken(MediaKind kind, String name) async {
    for (final prefix in ['media/${kind.folder}/', 'media/${kind.iconFolder}/']) {
      for (final f in await source.list(prefix)) {
        if (MediaItem(kind, f.name).name == name) return true;
      }
    }
    return false;
  }

  /// The item for a new [media] named [name].
  static MediaItem itemFor(LocalMedia media, String name) => MediaItem(media.kind, '$name${extensionFor(media.mimeType)}');

  /// Saves [media] as [item]'s file. Its icon is saved separately ([saveIcon]), so a failed icon needs no new upload.
  Future<void> saveMedia(MediaItem item, LocalMedia media, {ProgressCallback? onProgress}) async {
    final path = media.path;
    path != null && !kIsWeb
      ? await source.writeFile(item.key, path, media.mimeType, onProgress: onProgress)
      : await source.writeBytes(item.key, await media.readBytes(), media.mimeType, onProgress: onProgress);
  }

  Future<void> saveIcon(MediaItem item, Uint8List bytes, String mimeType) => source.writeBytes(item.iconKey, bytes, mimeType);

  Future<Uint8List> icon(MediaItem item) => source.read(item.iconKey);

  /// The media file's size and type, or null when the file is gone (only its icon is left).
  Future<SourceFile?> info(MediaItem item) => source.info(item.key);

  /// Deletes the file and its icon.
  Future<void> delete(MediaItem item) async {
    await source.delete(item.key);
    await source.delete(item.iconKey);
  }

  /// A readable message for [e] (sources throw [SourceException]).
  static String message(Object e) => e is SourceException ? e.message : trNow('sourceError', {'error': '$e'});
}
