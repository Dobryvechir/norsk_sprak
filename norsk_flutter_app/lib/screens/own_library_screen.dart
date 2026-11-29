import 'dart:convert';
import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../models/entities.dart';
import '../services/api.dart';
import '../services/offline_chapters.dart';
import '../services/settings.dart';
import '../services/sources/sources.dart';
import '../widgets/source_selector.dart';
import 'chapter_player_screen.dart';
import 'library_screen.dart' show RecordingCard;
import 'recording_media_screen.dart';

/// The user's own recordings (no group, no AI) in [source]:
/// - Local: the recordings saved only on this device;
/// - a private source: the recordings kept there (`records/<id>.json`, with their media in the same
///   source), each of which can be downloaded to this device, played once downloaded, and deleted.
class OwnLibraryScreen extends StatefulWidget {
  final Api api; final FileSource source;
  const OwnLibraryScreen({super.key, required this.api, required this.source});
  @override State<OwnLibraryScreen> createState() => _OwnLibraryScreenState();
}

class _OwnLibraryScreenState extends State<OwnLibraryScreen> {
  late final store = OfflineChapters(widget.api, recordings: true);
  FileSource get source => widget.source;
  bool get isLocal => source.isLocal;
  /// Saved on this device, by id.
  Map<String, Recording> saved = const {};
  /// In the private source (null for Local, or while loading).
  List<Recording>? remote;
  Object? error;
  bool loading = true;
  final downloading = <String, double>{};

  @override void initState() { super.initState(); refresh(); }

  Future<void> refresh() async {
    setState(() { loading = true; error = null; });
    try {
      final all = await store.all(AppSettings.instance.uiLanguage);
      saved = {for (final s in all) if (s.chapter.groupId.isEmpty) s.chapter.id: s.chapter};
      if (!isLocal) {
        final items = <Recording>[];
        for (final f in await source.list('records/')) {
          if (!f.key.endsWith('.json')) continue;
          try {
            items.add(Recording.fromJson(Map<String, dynamic>.from(jsonDecode(utf8.decode(await source.read(f.key))) as Map)));
          } catch (_) {} // not one of ours
        }
        remote = items..sort((a, b) => naturalCompare(a.name, b.name));
      }
    } catch (e) { error = e; }
    if (mounted) setState(() => loading = false);
  }

  void showError(Object e) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e is SourceException ? e.message : readableError(e))));
  }

  Future<bool> confirm(String title, String question) async => await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
    title: Text(ctx.tr(title)), content: Text(ctx.tr(question, {'name': source.name})), actions: [
      TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.tr('cancel'))),
      FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.tr('delete')))])) == true;

  Future<void> create() async {
    final changed = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => RecordingMediaScreen(api: widget.api, source: source)));
    if (changed == true) await refresh();
  }

  /// Saves [r] (from the private source) on this device, with its media.
  Future<void> download(Recording r) async {
    setState(() => downloading[r.id] = 0);
    try {
      final entry = r.audio.entries.firstWhere((e) => e.value.sourceKey != null,
        orElse: () => throw StateError(trNow('mediaNotFound', {'name': r.name})));
      final key = entry.value.sourceKey!;
      final file = await source.info(key);
      if (file == null) throw StateError(trNow('mediaNotFound', {'name': key.split('/').last}));
      await saveRecordingLocally(store, source, r.withAudio({entry.key: entry.value}), key, file.mimeType, key.split('/').last,
        (v) { if (mounted) setState(() => downloading[r.id] = v); });
      await refresh();
    } catch (e) { showError(e is StateError ? e.message : e); }
    finally { if (mounted) setState(() => downloading.remove(r.id)); }
  }

  Future<void> removeLocal(Recording r) async {
    if (!await confirm('removeLocal', 'removeLocalQuestion')) return;
    try { await store.remove(r.id); await refresh(); } catch (e) { showError(e); }
  }

  /// Deletes the recording from the private source (its media stays in Media).
  Future<void> removeFromSource(Recording r) async {
    if (!await confirm('removeFromSource', 'removeFromSourceQuestion')) return;
    try { await source.delete(ownRecordingKey(r.id)); await refresh(); } catch (e) { showError(e); }
  }

  void play(Recording r) => Navigator.push(context, MaterialPageRoute(builder: (_) => ChapterPlayerScreen(api: widget.api, chapter: r, store: store)));

  Widget playButton(Recording r) => FilledButton.icon(onPressed: r.audio.values.any((a) => a.startMs.isNotEmpty) ? () => play(r) : null,
    icon: const Icon(Icons.play_arrow), label: Text(context.tr('play')));

  Widget progressOr(Recording r, Widget button) {
    final progress = downloading[r.id];
    if (progress == null) return button;
    return FilledButton.tonalIcon(onPressed: null, label: Text('${(progress * 100).round()}%'), icon: SizedBox.square(dimension: 18,
      child: CircularProgressIndicator(strokeWidth: 2, value: progress == 0 ? null : progress)));
  }

  @override Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final List<Widget> cards;
    if (isLocal) {
      final items = saved.values.where((r) => r.info.source != 'private').toList()..sort((a, b) => naturalCompare(a.name, b.name));
      cards = [for (final r in items) RecordingCard(recording: r, actions: [
        IconButton(tooltip: context.tr('removeLocal'), onPressed: () => removeLocal(r), icon: const Icon(Icons.delete_outline)),
        playButton(r),
      ])];
    } else {
      cards = [for (final r in remote ?? const <Recording>[]) RecordingCard(recording: r,
        badge: saved.containsKey(r.id) ? 'recordsOnDevice' : null, actions: [
          IconButton(tooltip: context.tr('removeFromSource'), onPressed: () => removeFromSource(r), icon: const Icon(Icons.delete_outline)),
          if (saved.containsKey(r.id)) ...[
            IconButton(tooltip: context.tr('removeLocal'), onPressed: () => removeLocal(saved[r.id]!), icon: const Icon(Icons.phone_android)),
            playButton(saved[r.id]!),
          ] else progressOr(r, FilledButton.tonalIcon(onPressed: () => download(r), icon: const Icon(Icons.download), label: Text(context.tr('download')))),
        ])];
    }
    return Scaffold(
      appBar: AppBar(title: Text(sourceLabel(context, source)), actions: [
        IconButton(tooltip: context.tr('refresh'), onPressed: loading ? null : refresh, icon: const Icon(Icons.refresh))]),
      floatingActionButton: FloatingActionButton.extended(onPressed: create, icon: const Icon(Icons.add), label: Text(context.tr('newRecording'))),
      body: loading ? const Center(child: CircularProgressIndicator())
        : RefreshIndicator(onRefresh: refresh, child: ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 88), children: [
            if (error != null) Padding(padding: const EdgeInsets.all(8),
              child: Text(error is SourceException ? (error as SourceException).message : readableError(error!), style: TextStyle(color: theme.colorScheme.error)))
            else if (cards.isEmpty) Padding(padding: const EdgeInsets.all(8), child: Text(context.tr(isLocal ? 'noLocalRecordings' : 'recordsNoneInSource'))),
            ...cards,
          ])),
    );
  }
}
