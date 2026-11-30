import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/document_store.dart';
import '../services/folders.dart';
import '../widgets/folder_browser.dart';
import 'document_view_screen.dart';

/// The documents of one [folder] in [store], in subfolders: the list shows the subfolders and documents
/// of the current subfolder (the root at first); a subfolder opens on a tap, and Back goes up again.
/// Subfolders can be created, and deleted when empty. Pictures are shown as a grid of thumbnails, PDFs
/// and sheets as a list. Each can be viewed (full screen) or deleted.
class DocumentListScreen extends StatefulWidget {
  final DocumentStore store; final DocFolder folder;
  const DocumentListScreen({super.key, required this.store, required this.folder});
  @override State<DocumentListScreen> createState() => _DocumentListScreenState();
}

class _DocumentListScreenState extends State<DocumentListScreen> {
  DocumentStore get store => widget.store;
  late Future<(List<DocEntry>, Set<String>)> future;
  /// The subfolder shown (`''`: the root).
  String current = '';

  DocFolder get folder => widget.folder;

  @override void initState() { super.initState(); load(); }
  void load() => setState(() { future = _load(); });
  Future<(List<DocEntry>, Set<String>)> _load() async => (await store.list(folder), await store.folders(folder));

  void open(String path) => setState(() => current = path);

  String get titleKey => switch (folder) { DocFolder.pictures => 'docPictures', DocFolder.pdf => 'docPdf', DocFolder.sheets => 'docSheets' };

  void showError(Object e) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e is FileSystemException ? e.message : '$e')));
  }

  Future<bool> confirmDelete(String question, String? info) async => await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
    title: Text(question),
    content: info == null ? null : Text(info),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.tr('cancel'))),
      FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.tr('delete'))),
    ])) == true;

  Future<void> delete(DocEntry e) async {
    if (!await confirmDelete(context.tr('mediaDeleteQuestion', {'name': e.fileName}), context.tr('docDeleteInfo')) || !mounted) return;
    try { await store.delete(folder, e.name); } catch (err) { showError(err); }
    load();
  }

  Future<void> newFolder(Set<String> folders) async {
    final path = await askNewFolder(context, current, folders, fits: (path) => DocumentStore.fits(folder, '$path/$folderMarker'));
    if (path == null || !mounted) return;
    try { await store.createFolder(folder, path); } catch (e) { showError(e); }
    load();
  }

  Future<void> deleteFolder(String path) async {
    if (!await confirmDelete(context.tr('folderDeleteQuestion', {'name': baseName(path)}), null) || !mounted) return;
    try { await store.deleteFolder(folder, path); } catch (e) { showError(e); }
    load();
  }

  Future<void> view(List<DocEntry> all, int index) async {
    await Navigator.push(context, MaterialPageRoute(fullscreenDialog: true,
      builder: (_) => DocumentViewScreen(store: store, folder: folder, names: [for (final e in all) e.name], index: index)));
  }

  @override Widget build(BuildContext context) => PopScope(canPop: current.isEmpty,
    onPopInvokedWithResult: (didPop, _) { if (!didPop) open(parentFolder(current)); },
    child: Scaffold(
      appBar: AppBar(title: Text(context.tr(titleKey)), actions: [
        IconButton(tooltip: context.tr('refresh'), onPressed: load, icon: const Icon(Icons.refresh))]),
      body: FutureBuilder<(List<DocEntry>, Set<String>)>(future: future, builder: (ctx, snap) {
        if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        if (snap.hasError) return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('${snap.error}', textAlign: TextAlign.center)));
        final (all, folders) = snap.data!;
        // A subfolder that is gone (deleted elsewhere): the nearest one above it that is still there.
        var shown = current;
        while (shown.isNotEmpty && !folders.contains(shown)) { shown = parentFolder(shown); }
        final subfolders = subfoldersOf(folders, shown);
        final files = [for (final e in all) if (e.folder == shown) e];
        final allPaths = [for (final e in all) e.name];
        final folderTiles = [
          for (final name in subfolders) Builder(builder: (_) {
            final path = joinPath(shown, name);
            return FolderTile(name: name, onOpen: () => open(path),
              onDelete: folderEmpty(path, folders, allPaths) ? () => deleteFolder(path) : null);
          }),
        ];
        final theme = Theme.of(context);
        return Center(child: ConstrainedBox(constraints: BoxConstraints(maxWidth: folder == DocFolder.pictures ? double.infinity : 640),
          child: CustomScrollView(slivers: [
            SliverPadding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              sliver: SliverToBoxAdapter(child: FolderBar(folder: shown, onOpen: open, onNewFolder: () => newFolder(folders)))),
            SliverPadding(padding: const EdgeInsets.symmetric(horizontal: 12), sliver: SliverList.list(children: folderTiles)),
            if (subfolders.isEmpty && files.isEmpty)
              SliverFillRemaining(hasScrollBody: false, child: Center(child: Text(context.tr('mediaEmpty'))))
            else if (folder == DocFolder.pictures)
              SliverPadding(padding: const EdgeInsets.all(12), sliver: SliverGrid.builder(itemCount: files.length,
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 200, mainAxisSpacing: 8, crossAxisSpacing: 8, childAspectRatio: 0.82),
                itemBuilder: (_, i) => _PictureTile(store: store, entry: files[i], onView: () => view(files, i), onDelete: () => delete(files[i]))))
            else
              SliverPadding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 12), sliver: SliverList.builder(itemCount: files.length,
                itemBuilder: (_, i) => Card(child: ListTile(
                  leading: Icon(folder.icon, color: theme.colorScheme.primary),
                  title: Text(files[i].fileName, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text(formatBytes(files[i].size)),
                  onTap: () => view(files, i),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(tooltip: context.tr('view'), onPressed: () => view(files, i), icon: const Icon(Icons.visibility)),
                    IconButton(tooltip: context.tr('delete'), onPressed: () => delete(files[i]),
                      icon: Icon(Icons.delete_outline, color: theme.colorScheme.error)),
                  ]))))),
          ])));
      }),
    ));
}

class _PictureTile extends StatelessWidget {
  final DocumentStore store; final DocEntry entry; final VoidCallback onView, onDelete;
  const _PictureTile({required this.store, required this.entry, required this.onView, required this.onDelete});

  @override Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final placeholder = ColoredBox(color: theme.colorScheme.primaryContainer,
      child: Icon(Icons.broken_image_outlined, color: theme.colorScheme.onPrimaryContainer));
    final Widget image = kIsWeb || store is SourceDocumentStore
      ? FutureBuilder<Uint8List>(future: store.read(DocFolder.pictures, entry.name), builder: (_, snap) => snap.hasError ? placeholder
          : !snap.hasData ? const Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
          : Image.memory(snap.data!, fit: BoxFit.cover, cacheWidth: 400, errorBuilder: (_, __, ___) => placeholder))
      : FutureBuilder<String?>(future: store.filePath(DocFolder.pictures, entry.name), builder: (_, snap) => !snap.hasData ? const SizedBox.shrink()
          : Image.file(File(snap.data!), fit: BoxFit.cover, cacheWidth: 400, errorBuilder: (_, __, ___) => placeholder));
    return Card(clipBehavior: Clip.antiAlias, margin: EdgeInsets.zero, child: InkWell(onTap: onView, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(child: image),
      Padding(padding: const EdgeInsets.only(left: 8), child: Row(children: [
        Expanded(child: Text(entry.fileName, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall)),
        IconButton(tooltip: context.tr('delete'), visualDensity: VisualDensity.compact, onPressed: onDelete,
          icon: Icon(Icons.delete_outline, color: theme.colorScheme.error)),
      ])),
    ])));
  }
}
