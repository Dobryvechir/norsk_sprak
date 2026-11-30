import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import '../l10n/l10n.dart';
import '../services/media_library.dart';
import '../services/media_store.dart';
import 'media_save_dialog.dart';

/// Media's "Upload": a picture, video or audio file chosen on this device is saved in [library] like a
/// new capture, through the same dialog (folder and name, the file's own name to begin with). Its kind
/// comes from its extension. On iOS the user first chooses between the photo library and Files.
Future<void> uploadMedia(BuildContext context, MediaLibrary library) async {
  final messenger = ScaffoldMessenger.of(context);
  void show(String text) => messenger.showSnackBar(SnackBar(content: Text(text)));
  final allExtensions = [for (final list in uploadExtensions.values) for (final e in list) e.substring(1)];

  var type = FileType.custom;
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    final choice = await showModalBottomSheet<FileType>(context: context, builder: (ctx) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
      ListTile(leading: const Icon(Icons.photo_library), title: Text(ctx.tr('mediaFromPhotos')), onTap: () => Navigator.pop(ctx, FileType.media)),
      ListTile(leading: const Icon(Icons.folder_open), title: Text(ctx.tr('mediaFromFiles')), onTap: () => Navigator.pop(ctx, FileType.custom)),
    ])));
    if (choice == null) return;
    type = choice;
  } else if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    // On Android custom extensions become MIME types that often don't match what the file providers
    // report, so files appear disabled: there any file can be picked, and its extension is checked here.
    type = FileType.any;
  }

  final PlatformFile file;
  try {
    final result = await FilePicker.platform.pickFiles(type: type, withData: kIsWeb,
      allowedExtensions: type == FileType.custom ? allExtensions : null);
    if (result == null || result.files.isEmpty) return;
    file = result.files.single;
  } catch (e) { show('$e'); return; }

  final kind = mediaKindFor(file.name);
  if (kind == null) {
    show(trNow('unsupportedFileType', {'types': allExtensions.join(', ')}));
    await _clearPickerFiles();
    return;
  }
  LocalMedia media;
  try {
    media = await MediaTemp.importFile(kind, file.name, path: kIsWeb ? null : file.path, bytes: file.bytes);
  } catch (_) {
    show(trNow('docCannotRead'));
    return;
  } finally {
    await _clearPickerFiles(); // our own copy is made; the picker's is no longer needed
  }
  if (!context.mounted) { await media.delete(); return; }
  final duration = kind == MediaKind.audio ? await _audioDuration(media) : null;
  if (!context.mounted) { await media.delete(); return; }
  await showMediaSaveDialog(context, library, media, duration: duration, name: p.basenameWithoutExtension(file.name).trim());
}

/// The picker's own copies of the chosen files (on Android and iOS).
Future<void> _clearPickerFiles() async {
  if (kIsWeb || (defaultTargetPlatform != TargetPlatform.android && defaultTargetPlatform != TargetPlatform.iOS)) return;
  try { await FilePicker.platform.clearTemporaryFiles(); } catch (_) {}
}

/// How long [media] (audio) plays, for its icon; null when it can't be told quickly.
Future<Duration?> _audioDuration(LocalMedia media) async {
  final player = AudioPlayer();
  try {
    final path = media.path;
    final load = path != null && !kIsWeb ? player.setFilePath(path) : player.setUrl(media.source);
    return await load.timeout(const Duration(seconds: 5));
  } catch (_) {
    return null;
  } finally {
    await player.dispose();
  }
}
