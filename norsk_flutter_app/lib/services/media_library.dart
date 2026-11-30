import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart' as p;
import '../l10n/l10n.dart';
import 'folders.dart';
import 'media_store.dart';
import 'sources/source.dart';

/// A saved picture, video or audio: the file `media/<kind.folder>/<path>` with its icon at
/// `media/<kind.iconFolder>/<path>`. [path] is the folder (see folders.dart) and the name the user gave
/// plus an extension for its type (e.g. `Trips/Bergen.mp4`), so players recognise it and its type is
/// known in every source.
class MediaItem {
  final MediaKind kind;
  final String path;
  /// In bytes, when known.
  final int? size;
  const MediaItem(this.kind, this.path, {this.size});
  /// The file's own name, without its folder (e.g. `Bergen.mp4`).
  String get fileName => baseName(path);
  /// The folder it is in (`''` for the root).
  String get folder => parentFolder(path);
  /// The name without the folder and the extension added when saving.
  String get name => p.extension(fileName).isEmpty ? fileName : p.basenameWithoutExtension(fileName);
  String get key => 'media/${kind.folder}/$path';
  String get iconKey => 'media/${kind.iconFolder}/$path';
  String get mimeType => mimeTypeFor(fileName, kind);
}

/// The saved media of one kind in a source: every item (in every folder) and every folder.
class MediaListing {
  final List<MediaItem> items;
  final Set<String> folders;
  const MediaListing(this.items, this.folders);
  /// The items directly in [folder].
  List<MediaItem> itemsIn(String folder) => [for (final i in items) if (i.folder == folder) i];
  bool isEmpty(String folder) => folderEmpty(folder, folders, [for (final i in items) i.path]);
}

/// Media in one source (Local, private or shared): every source has the same `media/...` folders.
/// Folders are kept with the icons: an empty one is the marker `media/<kind.iconFolder>/<folder>/.folder`.
class MediaLibrary {
  MediaLibrary(this.source);
  final FileSource source;

  /// The last folder saved into, by source and kind, so the next capture goes there too.
  static final _lastFolder = <String, String>{};
  String lastFolder(MediaKind kind) => _lastFolder['${source.id}/${kind.name}'] ?? '';
  void setLastFolder(MediaKind kind, String folder) => _lastFolder['${source.id}/${kind.name}'] = folder;

  static String _iconPrefix(MediaKind kind) => 'media/${kind.iconFolder}/';

  /// The saved media of [kind] (those with an icon) by name, and the folders.
  Future<MediaListing> list(MediaKind kind) async {
    final prefix = _iconPrefix(kind);
    final paths = [for (final f in await source.list(prefix)) f.key.substring(prefix.length)];
    final items = [for (final path in paths) if (baseName(path) != folderMarker && validPath(path)) MediaItem(kind, path)]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return MediaListing(items, foldersOf(paths));
  }

  /// Whether [folder] of [kind] is short enough for its marker key (the longest key it needs itself).
  bool folderFits(MediaKind kind, String folder) => keyFits(folderMarkerKey(_iconPrefix(kind), folder));

  /// Whether [item]'s keys are short enough for every source (its icon's is the longer one).
  static bool fits(MediaItem item) => keyFits(item.iconKey) && keyFits(item.key);

  /// Creates the empty [folder] of [kind] (its marker).
  Future<void> createFolder(MediaKind kind, String folder) =>
    source.writeBytes(folderMarkerKey(_iconPrefix(kind), folder), Uint8List(0), 'application/octet-stream');

  /// Deletes the empty [folder] of [kind] (its marker; a folder holding files stays while they are there).
  Future<void> deleteFolder(MediaKind kind, String folder) => source.delete(folderMarkerKey(_iconPrefix(kind), folder));

  /// Whether a [kind] named [name] (with any extension) is already saved in [folder], or has a leftover icon there.
  Future<bool> nameTaken(MediaKind kind, String folder, String name) async {
    for (final prefix in ['media/${kind.folder}/', _iconPrefix(kind)]) {
      final inFolder = '$prefix${folder.isEmpty ? '' : '$folder/'}';
      for (final f in await source.list(inFolder)) {
        if (!f.key.substring(inFolder.length).contains('/') && MediaItem(kind, f.name).name == name) return true;
      }
    }
    return false;
  }

  /// The item for a new [media] named [name] in [folder].
  static MediaItem itemFor(LocalMedia media, String folder, String name) =>
    MediaItem(media.kind, joinPath(folder, '$name${extensionFor(media.mimeType)}'));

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
