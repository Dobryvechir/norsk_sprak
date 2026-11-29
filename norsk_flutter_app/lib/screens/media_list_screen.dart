import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/media_library.dart';
import '../services/media_store.dart';
import 'media_view_screen.dart';

/// The saved media of one [kind] in a source, 10 per page, with their icons. Each item can be viewed or
/// deleted; with [picking] a tap instead closes the screen with the [MediaItem], for Chat (or, with
/// [pickLabel] and [pickIcon] for the button, for a recording).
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
  late Future<List<MediaItem>> future;
  /// Icons downloaded so far, by key (kept in memory only).
  final icons = <String, Future<Uint8List>>{};

  MediaKind get kind => widget.kind;

  @override void initState() { super.initState(); load(); }

  void load() => setState(() { future = widget.library.list(kind); });

  /// The icon's bytes; empty when it can't be read (a placeholder is shown; Refresh tries again).
  Future<Uint8List> icon(MediaItem item) => icons[item.iconKey] ??= widget.library.icon(item).catchError((Object _) => Uint8List(0));

  Future<void> delete(MediaItem item) async {
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(ctx.tr('mediaDeleteQuestion', {'name': item.name})),
      content: Text(ctx.tr('mediaDeleteInfo')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.tr('cancel'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.tr('delete'))),
      ]));
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await widget.library.delete(item);
      await MediaTemp.forgetViewed(widget.library.source.id, item.key);
      icons.remove(item.iconKey);
      load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(MediaLibrary.message(e))));
    }
  }

  void view(MediaItem item) => Navigator.push(context, MaterialPageRoute(fullscreenDialog: true,
    builder: (_) => MediaViewScreen(source: widget.library.source, kind: kind, fileKey: item.key, name: item.name)));

  /// Picking: the item, with its size, once its file is known to be there.
  Future<void> pick(MediaItem item) async {
    final messenger = ScaffoldMessenger.of(context), navigator = Navigator.of(context);
    try {
      final file = await widget.library.info(item);
      if (file == null) throw StateError(trNow('mediaNotFound', {'name': item.name}));
      navigator.pop(MediaItem(item.kind, item.fileName, size: file.size));
    } catch (e) { messenger.showSnackBar(SnackBar(content: Text(e is StateError ? e.message : MediaLibrary.message(e)))); }
  }

  String get titleKey => switch (kind) { MediaKind.picture => 'mediaPictures', MediaKind.video => 'mediaVideos', MediaKind.audio => 'mediaAudio' };

  @override Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.tr(titleKey)), actions: [
      IconButton(tooltip: context.tr('refresh'), onPressed: () { icons.clear(); load(); }, icon: const Icon(Icons.refresh))]),
    body: FutureBuilder<List<MediaItem>>(future: future, builder: (ctx, snap) {
      if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
      if (snap.hasError) {
        return Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(MediaLibrary.message(snap.error!), textAlign: TextAlign.center),
          const SizedBox(height: 16),
          FilledButton.icon(onPressed: load, icon: const Icon(Icons.refresh), label: Text(context.tr('refresh'))),
        ])));
      }
      final all = snap.data!;
      final pages = (all.length + pageSize - 1) ~/ pageSize;
      final current = page.clamp(0, pages == 0 ? 0 : pages - 1);
      final items = all.skip(current * pageSize).take(pageSize).toList();
      return Column(children: [
        Expanded(child: items.isEmpty ? Center(child: Text(context.tr('mediaEmpty'))) : Center(child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640), child: ListView.builder(padding: const EdgeInsets.all(12), itemCount: items.length,
            itemBuilder: (_, i) => _MediaTile(item: items[i], icon: icon(items[i]),
              picking: widget.picking, pickLabel: widget.pickLabel, pickIcon: widget.pickIcon,
              onView: () => widget.picking ? pick(items[i]) : view(items[i]), onDelete: () => delete(items[i])))))),
        if (pages > 1) SafeArea(top: false, child: Padding(padding: const EdgeInsets.only(bottom: 8),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton(tooltip: context.tr('previousPage'), onPressed: current > 0 ? () => setState(() => page = current - 1) : null, icon: const Icon(Icons.chevron_left)),
            Text(context.tr('pageNumber', {'page': current + 1})),
            IconButton(tooltip: context.tr('nextPage'), onPressed: current + 1 < pages ? () => setState(() => page = current + 1) : null, icon: const Icon(Icons.chevron_right)),
          ]))),
      ]);
    }),
  );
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
