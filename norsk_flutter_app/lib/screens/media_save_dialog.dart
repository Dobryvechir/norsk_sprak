import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/media_library.dart';
import '../services/media_store.dart';

/// Asks for a name for newly captured [media], then saves it in [library]'s source: the media as
/// `media/<kind.folder>/<name><extension>`, then its icon as `media/<kind.iconFolder>/<same file name>`.
/// On an error the dialog stays open with the error shown. When both are saved, or on Cancel, the local
/// copy is deleted. Returns true when saved.
Future<bool> showMediaSaveDialog(BuildContext context, MediaLibrary library, LocalMedia media, {Duration? duration}) async {
  final saved = await showDialog<bool>(context: context, barrierDismissible: false,
    builder: (_) => _MediaSaveDialog(library: library, media: media, duration: duration));
  await media.delete(); // in case the dialog was closed some other way
  return saved ?? false;
}

class _MediaSaveDialog extends StatefulWidget {
  final MediaLibrary library; final LocalMedia media; final Duration? duration;
  const _MediaSaveDialog({required this.library, required this.media, this.duration});
  @override State<_MediaSaveDialog> createState() => _MediaSaveDialogState();
}

class _MediaSaveDialogState extends State<_MediaSaveDialog> {
  final name = TextEditingController();
  late final Future<(Uint8List, String)> icon = makeIcon(widget.media, duration: widget.duration);
  bool saving = false;
  double? progress;
  String? error;
  /// The media already saved by an earlier Save whose icon then failed.
  MediaItem? uploaded;

  @override void dispose() { name.dispose(); super.dispose(); }

  String? validate(String text) {
    if (text.isEmpty) return context.tr('mediaNameRequired');
    if (text.contains('/') || text.contains(r'\') || text.startsWith('.')) return context.tr('mediaNameInvalid');
    return null;
  }

  Future<void> save() async {
    final text = name.text.trim();
    final invalid = validate(text);
    if (invalid != null) { setState(() => error = invalid); return; }
    final library = widget.library;
    setState(() { saving = true; error = null; progress = null; });
    try {
      // Renamed after a half-finished save: start over under the new name.
      final previous = uploaded;
      if (previous != null && previous.name != text) { await library.source.delete(previous.key); uploaded = null; }
      var item = uploaded;
      if (item == null) {
        if (await library.nameTaken(widget.media.kind, text)) throw StateError(trNow('mediaNameExists', {'name': text}));
        item = MediaLibrary.itemFor(widget.media, text);
        await library.saveMedia(item, widget.media,
          onProgress: (sent, total) { if (mounted && total > 0) setState(() => progress = sent / total); });
        uploaded = item;
      }
      if (mounted) setState(() => progress = null);
      final (iconBytes, iconType) = await icon;
      await library.saveIcon(item, iconBytes, iconType);
      await widget.media.delete();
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
