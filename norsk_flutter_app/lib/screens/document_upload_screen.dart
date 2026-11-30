import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/document_store.dart';
import '../services/folders.dart';
import '../services/sources/source.dart';
import '../widgets/folder_browser.dart';

enum _Status { ready, unsupported, exists, saving, saved, failed }

class _Picked {
  _Picked(this.file, this.folder) : name = file.name;
  final PlatformFile file;
  final String name;
  final DocFolder? folder;
  _Status status = _Status.ready;
  String? error;
}

/// Saves files chosen on this device in Documents of [store]: pictures (.png, .jpg, .jpeg, .gif) into
/// `document/pictures`, PDFs into `document/pdf` and sheets (.xlsx) into `document/sheets`.
/// Files can be added in several rounds and removed again before saving; a file whose name is
/// already taken is skipped unless "Replace" is on.
class DocumentUploadScreen extends StatefulWidget {
  final DocumentStore store;
  const DocumentUploadScreen({super.key, required this.store});
  @override State<DocumentUploadScreen> createState() => _DocumentUploadScreenState();
}

class _DocumentUploadScreenState extends State<DocumentUploadScreen> {
  DocumentStore get store => widget.store;
  final picked = <_Picked>[];
  bool replace = false, busy = false;
  int done = 0, toSave = 0;
  /// The subfolder the files go into, inside the folder of their kind (`''`: none).
  String folder = '';

  /// Where [p] is saved inside its kind's folder.
  String target(_Picked p) => joinPath(folder, p.name);

  /// Lets the user choose the subfolder: any subfolder of any kind, or a new one.
  Future<void> chooseTarget() async {
    try {
      final folders = <String>{for (final f in DocFolder.values) ...await store.folders(f)};
      if (!mounted) return;
      final chosen = await chooseFolder(context, folders, folder,
        fits: (path) => DocFolder.values.every((f) => DocumentStore.fits(f, '$path/$folderMarker')));
      if (chosen == null || chosen == folder || !mounted) return;
      setState(() => folder = chosen);
      await checkExisting();
    } catch (e) { showMessage(e is SourceException ? e.message : '$e'); }
  }

  Future<void> pick() async {
    // On Android, FileType.custom turns extensions into MIME types that often don't match what the
    // file providers report, so files appear disabled: there any file can be picked and checked here.
    final android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(allowMultiple: true, withData: kIsWeb,
        type: android ? FileType.any : FileType.custom, allowedExtensions: android ? null : DocFolder.allExtensions);
    } catch (e) { showMessage('$e'); return; }
    if (result == null) return;
    setState(() {
      for (final f in result!.files) {
        picked.removeWhere((p) => p.name == f.name); // the newest choice of a name wins
        final item = _Picked(f, DocFolder.forFile(f.name));
        if (item.folder == null || !validDocumentName(f.name)) item.status = _Status.unsupported;
        picked.add(item);
      }
    });
    await checkExisting();
  }

  /// Marks the files whose name is already taken in their folder.
  Future<void> checkExisting() async {
    for (final p in picked) {
      if (p.folder == null || p.status == _Status.saved || p.status == _Status.unsupported) continue;
      final exists = await store.exists(p.folder!, target(p));
      p.status = exists ? _Status.exists : _Status.ready;
    }
    if (mounted) setState(() {});
  }

  bool willSave(_Picked p) => p.status == _Status.ready || p.status == _Status.failed || (replace && p.status == _Status.exists);

  Future<void> saveAll() async {
    final items = picked.where(willSave).toList();
    if (items.isEmpty) return;
    setState(() { busy = true; done = 0; toSave = items.length; });
    var saved = 0;
    for (final p in items) {
      setState(() { p.status = _Status.saving; p.error = null; });
      try {
        final name = target(p);
        if (!DocumentStore.fits(p.folder!, name)) throw StateError(trNow('folderTooLong'));
        final bytes = p.file.bytes;
        final path = kIsWeb ? null : p.file.path;
        if (path != null) { await store.copyFile(p.folder!, name, path); }
        else if (bytes != null) { await store.write(p.folder!, name, bytes); }
        else { throw StateError(trNow('docCannotRead')); }
        p.status = _Status.saved; saved++;
      } catch (e) {
        p.status = _Status.failed; p.error = e is StateError ? e.message : e is SourceException ? e.message : '$e';
      }
      if (mounted) setState(() => done++);
    }
    if (!mounted) return;
    setState(() => busy = false);
    showMessage(context.tr('docSavedCount', {'count': saved}));
  }

  void showMessage(String text) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text))); }

  @override Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = picked.where(willSave).length;
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('docUpload'))),
      body: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 640), child: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 8), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(context.tr('docUploadHint'), style: theme.textTheme.bodyMedium),
          const SizedBox(height: 12),
          FolderField(folder: folder, onTap: busy ? null : chooseTarget),
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: busy ? null : pick, icon: const Icon(Icons.folder_open), label: Text(context.tr('docChooseFiles'))),
          SwitchListTile(contentPadding: EdgeInsets.zero, value: replace, title: Text(context.tr('docReplace')),
            onChanged: busy ? null : (v) => setState(() => replace = v)),
        ])),
        const Divider(height: 1),
        Expanded(child: picked.isEmpty ? Center(child: Text(context.tr('docNothingChosen'), style: theme.textTheme.bodyMedium))
          : ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: [for (final p in picked) _tile(context, p)])),
        if (picked.isNotEmpty) SafeArea(top: false, child: Padding(padding: const EdgeInsets.all(16), child: Column(children: [
          if (busy) ...[LinearProgressIndicator(value: toSave == 0 ? null : done / toSave), const SizedBox(height: 12)],
          Row(children: [
            TextButton(onPressed: busy ? null : () => setState(picked.clear), child: Text(context.tr('docClearList'))),
            const Spacer(),
            FilledButton.icon(onPressed: busy || count == 0 ? null : saveAll, icon: const Icon(Icons.save),
              label: Text('${context.tr('docSaveAll')} ($count)')),
          ]),
        ]))),
      ]))),
    );
  }


  Widget _tile(BuildContext context, _Picked p) {
    final theme = Theme.of(context);
    final (IconData icon, Color? color, String text) = switch (p.status) {
      _Status.ready => (Icons.schedule, null, context.tr('docReady')),
      _Status.unsupported => (Icons.block, theme.colorScheme.error,
        context.tr('unsupportedFileType', {'types': DocFolder.allExtensions.join(', ')})),
      _Status.exists => (replace ? Icons.sync_problem : Icons.info_outline, theme.colorScheme.tertiary,
        context.tr(replace ? 'docWillReplace' : 'docExists')),
      _Status.saving => (Icons.hourglass_top, null, context.tr('docSaving')),
      _Status.saved => (Icons.check_circle, Colors.green, context.tr('docSaved')),
      _Status.failed => (Icons.error_outline, theme.colorScheme.error, p.error ?? ''),
    };
    final folder = p.folder;
    return ListTile(
      leading: Icon(folder?.icon ?? Icons.insert_drive_file_outlined),
      title: Text(p.name, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text.rich(TextSpan(children: [
        TextSpan(text: '${formatBytes(p.file.size)}${folder == null ? '' : '  →  ${joinPath(folder.path, this.folder)}'}\n'),
        WidgetSpan(alignment: PlaceholderAlignment.middle, child: Icon(icon, size: 16, color: color)),
        TextSpan(text: ' $text', style: TextStyle(color: color)),
      ])),
      isThreeLine: true,
      trailing: IconButton(tooltip: context.tr('docRemove'), onPressed: busy ? null : () => setState(() => picked.remove(p)),
        icon: const Icon(Icons.close)),
    );
  }
}
