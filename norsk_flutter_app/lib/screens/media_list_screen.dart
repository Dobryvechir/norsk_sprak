import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/folders.dart';
import '../services/media_library.dart';
import '../services/media_store.dart';
import '../widgets/folder_browser.dart';
import 'media_view_screen.dart';

/// The saved media of one [kind] in a source, in folders: the list shows the folders and items of the
/// current folder (the root at first), 10 per page, with their icons; a folder opens on a tap, and Back
/// goes up again. Folders can be created, and deleted when empty. Each item can be viewed or deleted;
/// with [picking] a tap instead closes the screen with the [MediaItem], for Chat (or, with [pickLabel]
/// and [pickIcon] for the button, for a recording).
class MediaListScreen extends StatefulWidget {
  final MediaLibrary library; final MediaKind kind; final bool picking;
  final String pickLabel; final IconData pickIcon;
  const MediaListScreen({super.key, required this.library, required this.kind, this.picking = false,
    this.pickLabel = 'chatSend', this.pickIcon = Icons.send});
  @override State<MediaListScreen> createState() => _MediaListScreenState();
}

class _MediaListScreenState extends State<MediaListScreen> {
  static const pageSize = 10;
  int page = 0;
  /// The folder shown (`''`: the root); when picking, the folder of the last pick or save.
  late String folder = widget.picking ? widget.library.lastFolder(kind) : '';
  late Future<MediaListing> future;
  /// Icons downloaded so far, by key (kept in memory only).
  final icons = <String, Future<Uint8List>>{};

  MediaKind get kind => widget.kind;

  @override void initState() { super.initState(); load(); }

  void load() => setState(() { future = widget.library.list(kind); });

  void openFolder(String f) => setState(() { folder = f; page = 0; });

  /// The icon's bytes; empty when it can't be read (a placeholder is shown; Refresh tries again).
  Future<Uint8List> icon(MediaItem item) => icons[item.iconKey] ??= widget.library.icon(item).catchError((Object _) => Uint8List(0));

  void showError(Object e) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e is StateError ? e.message : MediaLibrary.message(e))));
  }

  Future<bool> confirmDelete(String question, String? info) async => await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
    title: Text(question),
    content: info == null ? null : Text(info),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.tr('cancel'))),
      FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.tr('delete'))),
    ])) == true;

  Future<void> delete(MediaItem item) async {
    if (!await confirmDelete(context.tr('mediaDeleteQuestion', {'name': item.name}), context.tr('mediaDeleteInfo')) || !mounted) return;
    try {
      await widget.library.delete(item);
      await MediaTemp.forgetViewed(widget.library.source.id, item.key);
      icons.remove(item.iconKey);
      load();
    } catch (e) { showError(e); }
  }

  Future<void> newFolder(MediaListing listing, String parent) async {
    final path = await askNewFolder(context, parent, listing.folders, fits: (path) => widget.library.folderFits(kind, path));
    if (path == null || !mounted) return;
    try {
      await widget.library.createFolder(kind, path);
      load();
    } catch (e) { showError(e); }
  }

  Future<void> deleteFolder(String path) async {
    if (!await confirmDelete(context.tr('folderDeleteQuestion', {'name': baseName(path)}), null) || !mounted) return;
    try {
      await widget.library.deleteFolder(kind, path);
      load();
    } catch (e) { showError(e); }
  }

  void view(MediaItem item) => Navigator.push(context, MaterialPageRoute(fullscreenDialog: true,
    builder: (_) => MediaViewScreen(source: widget.library.source, kind: kind, fileKey: item.key, name: item.name)));

  /// Picking: the item, with its size, once its file is known to be there.
  Future<void> pick(MediaItem item) async {
    final messenger = ScaffoldMessenger.of(context), navigator = Navigator.of(context);
    try {
      final file = await widget.library.info(item);
      if (file == null) throw StateError(trNow('mediaNotFound', {'name': item.name}));
      widget.library.setLastFolder(kind, item.folder);
      navigator.pop(MediaItem(item.kind, item.path, size: file.size));
    } catch (e) { messenger.showSnackBar(SnackBar(content: Text(e is StateError ? e.message : MediaLibrary.message(e)))); }
  }

  String get titleKey => switch (kind) { MediaKind.picture => 'mediaPictures', MediaKind.video => 'mediaVideos', MediaKind.audio => 'mediaAudio' };

  @override Widget build(BuildContext context) => PopScope(canPop: folder.isEmpty,
    onPopInvokedWithResult: (didPop, _) { if (!didPop) openFolder(parentFolder(folder)); },
    child: Scaffold(
      appBar: AppBar(title: Text(context.tr(titleKey)), actions: [
        IconButton(tooltip: context.tr('refresh'), onPressed: () { icons.clear(); load(); }, icon: const Icon(Icons.refresh))]),
      body: FutureBuilder<MediaListing>(future: future, builder: (ctx, snap) {
        if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        if (snap.hasError) {
          return Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(MediaLibrary.message(snap.error!), textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton.icon(onPressed: load, icon: const Icon(Icons.refresh), label: Text(context.tr('refresh'))),
          ])));
        }
        final listing = snap.data!;
        // A folder that is gone (deleted elsewhere): the nearest one above it that is still there.
        var current = folder;
        while (current.isNotEmpty && !listing.folders.contains(current)) { current = parentFolder(current); }
        final entries = <Object>[...subfoldersOf(listing.folders, current), ...listing.itemsIn(current)];
        final pages = (entries.length + pageSize - 1) ~/ pageSize;
        final shown = page.clamp(0, pages == 0 ? 0 : pages - 1);
        final pageEntries = entries.skip(shown * pageSize).take(pageSize).toList();
        Widget tile(Object e) {
          if (e is String) {
            final path = joinPath(current, e);
            return FolderTile(name: e, onOpen: () => openFolder(path),
              onDelete: widget.picking || !listing.isEmpty(path) ? null : () => deleteFolder(path));
          }
          final item = e as MediaItem;
          return _MediaTile(item: item, icon: icon(item),
            picking: widget.picking, pickLabel: widget.pickLabel, pickIcon: widget.pickIcon,
            onView: () => widget.picking ? pick(item) : view(item), onDelete: () => delete(item));
        }
        return Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 640), child: Column(children: [
          Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: FolderBar(folder: current, onOpen: openFolder, onNewFolder: () => newFolder(listing, current))),
          Expanded(child: entries.isEmpty ? Center(child: Text(context.tr('mediaEmpty')))
            : ListView.builder(padding: const EdgeInsets.all(12), itemCount: pageEntries.length, itemBuilder: (_, i) => tile(pageEntries[i]))),
          if (pages > 1) SafeArea(top: false, child: Padding(padding: const EdgeInsets.only(bottom: 8),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              IconButton(tooltip: context.tr('previousPage'), onPressed: shown > 0 ? () => setState(() => page = shown - 1) : null, icon: const Icon(Icons.chevron_left)),
              Text(context.tr('pageNumber', {'page': shown + 1})),
              IconButton(tooltip: context.tr('nextPage'), onPressed: shown + 1 < pages ? () => setState(() => page = shown + 1) : null, icon: const Icon(Icons.chevron_right)),
            ]))),
        ])));
      }),
    ));
}

class _MediaTile extends StatelessWidget {
  final MediaItem item; final Future<Uint8List> icon; final bool picking;
  final String pickLabel; final IconData pickIcon;
  final VoidCallback onView, onDelete;
  const _MediaTile({required this.item, required this.icon, required this.onView, required this.onDelete,
    this.picking = false, this.pickLabel = 'chatSend', this.pickIcon = Icons.send});
  @override Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final kind = item.kind;
    final placeholder = ColoredBox(color: theme.colorScheme.primaryContainer, child: Icon(kind.icon, color: theme.colorScheme.onPrimaryContainer));
    return Card(clipBehavior: Clip.antiAlias, child: InkWell(onTap: onView, child: Padding(padding: const EdgeInsets.all(8), child: Row(children: [
      ClipRRect(borderRadius: BorderRadius.circular(6), child: SizedBox(width: 72, height: 72, child: FutureBuilder<Uint8List>(future: icon,
        builder: (_, snap) => !snap.hasData ? const Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
          : snap.data!.isEmpty ? placeholder
          : Image.memory(snap.data!, fit: BoxFit.cover, errorBuilder: (_, __, ___) => placeholder)))),
      const SizedBox(width: 12),
      Expanded(child: Text(item.name, style: theme.textTheme.titleMedium, maxLines: 2, overflow: TextOverflow.ellipsis)),
      if (picking) IconButton(tooltip: context.tr(pickLabel), onPressed: onView, icon: Icon(pickIcon))
      else ...[
        IconButton(tooltip: context.tr(kind == MediaKind.audio ? 'listen' : 'view'), onPressed: onView,
          icon: Icon(kind == MediaKind.picture ? Icons.visibility : Icons.play_circle_outline)),
        IconButton(tooltip: context.tr('delete'), onPressed: onDelete, icon: Icon(Icons.delete_outline, color: theme.colorScheme.error)),
      ],
    ]))));
  }
}
