import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../models/entities.dart';
import '../services/api.dart';
import '../services/sources/sources.dart';
import '../widgets/source_selector.dart';
import 'library_screen.dart';
import 'own_library_screen.dart';

/// Records: the user's sources. Local and private sources hold the user's own recordings
/// ([OwnLibraryScreen]); a shared source holds the recordings of its group ([LibraryScreen]), chosen
/// first when the source is shared with several of the user's groups.
class RecordsScreen extends StatefulWidget {
  final Api api;
  const RecordsScreen({super.key, required this.api});
  @override State<RecordsScreen> createState() => _RecordsScreenState();
}

class _RecordsScreenState extends State<RecordsScreen> {
  bool loading = true;
  /// The user's groups by id (for their roles), when they could be fetched.
  Map<String, StudyGroup> groups = const {};

  @override void initState() { super.initState(); refresh(); }

  Future<void> refresh() async {
    setState(() => loading = true);
    await Sources.instance.refresh(widget.api);
    try { groups = {for (final g in await widget.api.groups()) g.id: g}; } catch (_) {}
    if (mounted) setState(() => loading = false);
  }

  void open(Widget screen) => Navigator.push(context, MaterialPageRoute(builder: (_) => screen));

  /// The user's groups among [source]'s groups (unknown ones get no role).
  List<StudyGroup> groupsOf(SharedSource source) => [
    for (final (id, name) in source.shared.groups) groups[id] ?? StudyGroup(id, name)];

  Future<void> openShared(SharedSource source) async {
    final mine = groupsOf(source);
    if (mine.isEmpty) return;
    final group = mine.length == 1 ? mine.single : await showDialog<StudyGroup>(context: context, builder: (ctx) => SimpleDialog(
      title: Text(ctx.tr('recordsChooseGroup')),
      children: [for (final g in mine) SimpleDialogOption(onPressed: () => Navigator.pop(ctx, g),
        child: Row(children: [const Icon(Icons.groups), const SizedBox(width: 12), Expanded(child: Text(g.name))]))]));
    if (group == null || !mounted) return;
    open(LibraryScreen(api: widget.api, group: group, source: source));
  }

  @override Widget build(BuildContext context) {
    final sources = Sources.instance;
    final shared = [for (final s in sources.shared) if (s.shared.groups.isNotEmpty) s];
    Widget tile(FileSource s, String? subtitle, VoidCallback onTap) => Card(child: ListTile(
      leading: Icon(sourceIcon(s)), title: Text(sourceLabel(context, s)),
      subtitle: subtitle == null ? null : Text(subtitle), trailing: const Icon(Icons.chevron_right), onTap: onTap));
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('menuRecords')), actions: [
        IconButton(tooltip: context.tr('refresh'), onPressed: loading ? null : refresh, icon: const Icon(Icons.refresh))]),
      body: loading ? const Center(child: CircularProgressIndicator())
        : Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560), child: ListView(padding: const EdgeInsets.all(16), children: [
            tile(sources.local, context.tr('recordsLocalTitle'), () => open(OwnLibraryScreen(api: widget.api, source: sources.local))),
            for (final s in sources.private)
              tile(s, context.tr('recordsPrivateInSource'), () => open(OwnLibraryScreen(api: widget.api, source: s))),
            for (final s in shared)
              tile(s, context.tr('sourceSharedGroups', {'groups': [for (final (_, name) in s.shared.groups) name].join(', ')}), () => openShared(s)),
            if (sources.sharedError != null) Padding(padding: const EdgeInsets.all(8), child: Text(
              context.tr('sourcesLoadFailed', {'error': readableError(sources.sharedError!)}),
              style: TextStyle(color: Theme.of(context).colorScheme.error))),
          ]))),
    );
  }
}
