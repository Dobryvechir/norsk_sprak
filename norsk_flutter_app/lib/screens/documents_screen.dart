import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/api.dart';
import '../services/document_store.dart';
import '../services/media_store.dart';
import '../services/sources/sources.dart';
import '../widgets/source_selector.dart';
import 'camera_capture_screen.dart';
import 'document_list_screen.dart';
import 'document_save_dialog.dart';
import 'document_sync_screen.dart';
import 'document_upload_screen.dart';
import 'links_screen.dart';

/// Documents: pictures, PDFs and sheets in `document/<folder>` of the chosen source (this device by
/// default, then the source last used), links, and for another source, its synchronization with this device.
class DocumentsScreen extends StatefulWidget {
  final Api api;
  const DocumentsScreen({super.key, required this.api});
  @override State<DocumentsScreen> createState() => _DocumentsScreenState();
}

class _DocumentsScreenState extends State<DocumentsScreen> {
  FileSource? source;

  // The camera's picture is kept in the temporary Media storage until it is saved.
  @override void initState() { super.initState(); MediaTemp.clearAll(); load(); }
  @override void dispose() { MediaTemp.clearAll(); super.dispose(); }

  Future<void> load() async {
    await Sources.instance.refresh(widget.api);
    final last = await Sources.instance.lastUsed('documents');
    if (mounted) setState(() => source = last);
  }

  void choose(FileSource s) { setState(() => source = s); Sources.instance.setLastUsed('documents', s); }

  void open(Widget screen, {bool fullscreen = false}) =>
    Navigator.push(context, MaterialPageRoute(fullscreenDialog: fullscreen, builder: (_) => screen));

  Widget entry(IconData icon, String key, VoidCallback onTap, [Map<String, Object?> args = const {}]) => Card(child: ListTile(
    leading: Icon(icon), title: Text(context.tr(key, args)), trailing: const Icon(Icons.chevron_right), onTap: onTap));

  @override Widget build(BuildContext context) {
    final s = source;
    final store = s == null ? null : DocumentStore.of(s);
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('menuDocuments'))),
      body: store == null ? const Center(child: CircularProgressIndicator())
        : Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 520), child: ListView(padding: const EdgeInsets.all(16), children: [
            SourceSelector(value: s!, onChanged: choose),
            const SizedBox(height: 16),
            entry(DocFolder.pictures.icon, 'docPictures', () => open(DocumentListScreen(store: store, folder: DocFolder.pictures))),
            entry(DocFolder.pdf.icon, 'docPdf', () => open(DocumentListScreen(store: store, folder: DocFolder.pdf))),
            entry(DocFolder.sheets.icon, 'docSheets', () => open(DocumentListScreen(store: store, folder: DocFolder.sheets))),
            const Divider(height: 24),
            entry(Icons.add_a_photo, 'docCameraPicture', () => open(CameraCaptureScreen(kind: MediaKind.picture,
              onCaptured: (context, media, _) => showDocumentSaveDialog(context, store, media)), fullscreen: true)),
            entry(Icons.upload_file, 'docUpload', () => open(DocumentUploadScreen(store: store))),
            entry(Icons.link, 'docLinks', () => open(const LinksScreen())),
            if (!s.isLocal) ...[
              const Divider(height: 24),
              entry(Icons.sync, 'docSyncWith', () => open(DocumentSyncScreen(source: s)), {'name': s.name}),
            ],
          ]))),
    );
  }
}
