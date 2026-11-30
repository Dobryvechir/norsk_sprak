import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/media_library.dart';
import '../services/folders.dart';
import '../services/media_store.dart';
import '../widgets/folder_browser.dart';

/// Asks for a name and a folder (at first the one saved into last) for newly captured [media], then saves
/// it in [library]'s source: the media as `media/<kind.folder>/<folder>/<name><extension>`, then its icon
/// as `media/<kind.iconFolder>/<same path>`.
/// On an error the dialog stays open with the error shown. When both are saved, or on Cancel, the local
/// copy is deleted. The name starts as [name] when given. Returns true when saved.
Future<bool> showMediaSaveDialog(BuildContext context, MediaLibrary library, LocalMedia media, {Duration? duration, String? name}) async {
  final saved = await showDialog<bool>(context: context, barrierDismissible: false,
    builder: (_) => _MediaSaveDialog(library: library, media: media, duration: duration, name: name));
  await media.delete(); // in case the dialog was closed some other way
  return saved ?? false;
}

class _MediaSaveDialog extends StatefulWidget {
  final MediaLibrary library; final LocalMedia media; final Duration? duration; final String? name;
  const _MediaSaveDialog({required this.library, required this.media, this.duration, this.name});
  @override State<_MediaSaveDialog> createState() => _MediaSaveDialogState();
}

class _MediaSaveDialogState extends State<_MediaSaveDialog> {
  late final name = TextEditingController(text: widget.name);
  late final Future<(Uint8List, String)> icon = makeIcon(widget.media, duration: widget.duration);
  /// Where it is saved (`''`: the root).
  late String folder = widget.library.lastFolder(widget.media.kind);
  bool saving = false;
  double? progress;
  String? error;
  /// The media already saved by an earlier Save whose icon then failed.
  MediaItem? uploaded;

  @override void dispose() { name.dispose(); super.dispose(); }

  String? validate(String text) {
    if (text.isEmpty) return context.tr('mediaNameRequired');
    if (!validPathPart(text)) return context.tr('mediaNameInvalid');
    if (!MediaLibrary.fits(MediaLibrary.itemFor(widget.media, folder, text))) return context.tr('folderTooLong');
    return null;
  }

  Future<void> chooseTarget() async {
    final kind = widget.media.kind;
    try {
      final folders = (await widget.library.list(kind)).folders;
      if (!mounted) return;
      final chosen = await chooseFolder(context, folders, folder, fits: (f) => widget.library.folderFits(kind, f));
      if (chosen != null && mounted) setState(() { folder = chosen; error = null; });
    } catch (e) { if (mounted) setState(() => error = MediaLibrary.message(e)); }
  }

  Future<void> save() async {
    final text = name.text.trim();
    final invalid = validate(text);
    if (invalid != null) { setState(() => error = invalid); return; }
    final library = widget.library;
    setState(() { saving = true; error = null; progress = null; });
    try {
      // Renamed or moved after a half-finished save: start over under the new name.
      final previous = uploaded;
      if (previous != null && (previous.name != text || previous.folder != folder)) { await library.source.delete(previous.key); uploaded = null; }
      var item = uploaded;
      if (item == null) {
        if (await library.nameTaken(widget.media.kind, folder, text)) throw StateError(trNow('mediaNameExists', {'name': text}));
        item = MediaLibrary.itemFor(widget.media, folder, text);
        await library.saveMedia(item, widget.media,
          onProgress: (sent, total) { if (mounted && total > 0) setState(() => progress = sent / total); });
        uploaded = item;
      }
      if (mounted) setState(() => progress = null);
      final (iconBytes, iconType) = await icon;
      await library.saveIcon(item, iconBytes, iconType);
      await widget.media.delete();
      library.setLastFolder(widget.media.kind, folder);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() { saving = false; progress = null; error = e is StateError ? e.message : MediaLibrary.message(e); });
    }
  }

  /// Removes the local copy, and what a half-finished save left in the source.
  Future<void> cancel() async {
    setState(() => saving = true);
    final previous = uploaded;
    if (previous != null) { try { await widget.library.source.delete(previous.key); } catch (_) {} }
    await widget.media.delete();
    if (mounted) Navigator.pop(context, false);
  }

  @override Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(canPop: false, child: AlertDialog(
      title: Text(context.tr('mediaSaveTitle')),
      content: SizedBox(width: 360, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        FutureBuilder<(Uint8List, String)>(future: icon, builder: (_, snap) => SizedBox(height: 120, child: Center(child: snap.hasData
          ? ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.memory(snap.data!.$1, fit: BoxFit.contain))
          : const CircularProgressIndicator()))),
        const SizedBox(height: 16),
        FolderField(folder: folder, onTap: saving ? null : chooseTarget),
        const SizedBox(height: 12),
        TextField(controller: name, autofocus: true, enabled: !saving, textInputAction: TextInputAction.done,
          onSubmitted: (_) => save(),
          decoration: InputDecoration(labelText: context.tr('mediaName'), border: const OutlineInputBorder())),
        if (saving) ...[const SizedBox(height: 16), LinearProgressIndicator(value: progress)],
        if (error != null) Padding(padding: const EdgeInsets.only(top: 12),
          child: Text(error!, style: TextStyle(color: theme.colorScheme.error))),
      ]))),
      actions: [
        TextButton(onPressed: saving ? null : cancel, child: Text(context.tr('cancel'))),
        FilledButton(onPressed: saving ? null : save, child: Text(context.tr('save'))),
      ],
    ));
  }
}
