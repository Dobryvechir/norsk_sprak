import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../models/entities.dart';
import '../services/api.dart';
import '../services/audio_cache.dart';
import '../services/media_library.dart';
import '../services/media_store.dart';
import '../services/offline_chapters.dart';
import '../services/recording_texts.dart';
import '../services/settings.dart';
import '../services/sources/sources.dart';
import '../widgets/source_selector.dart';
import 'media_list_screen.dart';

/// Where a recording's texts and timings come from.
enum TextsSource { manual, ai }

/// Creates a recording in [group], or, when [recording] is given, adds (or replaces) its audio in one
/// more language. Nothing is uploaded: the audio is an audio or video file saved through Media in
/// [source], the group's shared source (by default its first one).
///
/// Without a group, the recording is the user's own (see OwnLibraryScreen), made only from a texts file:
/// for Local it is saved only on this device; for a private source its JSON is saved there as
/// `records/<id>.json` (pointing at the media in the same source) and a copy on this device.
///
/// A new recording starts with that media, then a name and where its texts and timings come from:
/// - a file: LanguageTutor's JSON or ODT export (its link to the audio is ignored), or JSON, SRT or
///   WebVTT. It is then saved only on this device, or shared with the group (within the group's monthly
///   share limit) and saved on this device too;
/// - AI, when the user's role and the group's quotas allow it: the server transcribes the media in the
///   chosen language and translates it into the chosen languages; it is queued, and shared once done.
/// The group's members and our server read a shared source's files through our server.
class RecordingMediaScreen extends StatefulWidget {
  final Api api; final StudyGroup? group; final Recording? recording; final FileSource? source;
  const RecordingMediaScreen({super.key, required this.api, this.group, this.recording, this.source})
    : assert(group != null || source != null), assert(group != null || recording == null);
  @override State<RecordingMediaScreen> createState() => _RecordingMediaScreenState();
}

class _RecordingMediaScreenState extends State<RecordingMediaScreen> {
  final name = TextEditingController();
  /// Where the media is chosen from (null while a group's shared sources are loaded, or when it has none).
  FileSource? mediaSource;
  bool sourceLoaded = false;
  late final store = OfflineChapters(widget.api, recordings: true);
  /// The language spoken in the media.
  late String language;
  /// AI: the languages to translate into.
  late Set<String> translations;
  RecordingMedia? media;
  /// Null until known (or when it couldn't be fetched: the server still decides on saving).
  AiAllowance? allowance;
  bool allowanceLoaded = false;
  ShareAllowance? shareAllowance;
  TextsSource source = TextsSource.manual;
  /// The chosen texts file: its name and content (read again when [language] changes).
  String? textsName;
  Uint8List? textsBytes;
  RecordingTexts? texts;
  String? textsError;
  /// The words audio chosen for each language of the texts file's "words" (see [wordLanguages]).
  final wordsMedia = <String, RecordingMedia>{};
  bool busy = false;
  /// Progress (0–1) of saving the media on this device, else null.
  double? saving;

  bool get isNew => widget.recording == null;
  StudyGroup? get group => widget.group;
  /// The user's own recording (Local or a private source), with no group.
  bool get own => group == null;
  bool get aiAllowed => group != null && group!.mayUseAi && (allowance?.enabled ?? allowanceLoaded);
  /// Unknown (no connection): let the server decide.
  bool get shareAllowed => shareAllowance?.enabled ?? true;

  @override void initState() {
    super.initState();
    // The preferred audio language, unless the recording already has it: then the first one it lacks.
    final existing = widget.recording?.audio.keys.toSet() ?? const <String>{};
    final preferred = AppSettings.instance.audioLanguage;
    language = !existing.contains(preferred) ? preferred
      : languageNames.keys.firstWhere((c) => !existing.contains(c), orElse: () => preferred);
    translations = {...AppSettings.instance.textLanguages}..remove(language);
    if (group?.mayUseAi == true) { _loadAllowance(); } else { allowanceLoaded = true; }
    if (isNew && !own) _loadShareAllowance();
    _loadSource();
  }

  Future<void> _loadSource() async {
    var s = widget.source;
    if (s == null) {
      if (Sources.instance.sharedFor(group!.id).isEmpty) await Sources.instance.refresh(widget.api);
      s = Sources.instance.sharedFor(group!.id).firstOrNull;
    }
    if (mounted) setState(() { mediaSource = s; sourceLoaded = true; });
  }

  @override void dispose() { name.dispose(); super.dispose(); }

  Future<void> _loadAllowance() async {
    AiAllowance? result;
    try { result = await widget.api.aiAllowance(group!.id); } catch (_) {}
    if (!mounted) return;
    setState(() { allowance = result; allowanceLoaded = true; });
  }

  Future<void> _loadShareAllowance() async {
    ShareAllowance? result;
    try { result = await widget.api.shareAllowance(group!.id); } catch (_) {}
    if (mounted) setState(() => shareAllowance = result);
  }

  void showError(Object e) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_message(e))));
  }
  static String _message(Object e) => e is SourceException ? e.message : readableError(e);
  void showMessage(String key, [Map<String, Object?> args = const {}]) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr(key, args))));
  }

  /// Lets the user choose a [kind] file in Media of the media source; null when none was chosen.
  Future<(RecordingMedia, MediaItem)?> _pickMedia(MediaKind kind) async {
    final source = mediaSource;
    if (source == null) return null;
    final item = await Navigator.push<MediaItem>(context, MaterialPageRoute(builder: (_) => MediaListScreen(
      library: MediaLibrary(source), kind: kind, picking: true, pickLabel: 'mediaChoose', pickIcon: Icons.check_circle_outline)));
    if (item == null || !mounted) return null;
    // The server knows a shared source by its own id.
    final sourceId = source is SharedSource ? source.shared.id : source.id;
    return (RecordingMedia(sourceId, item.key, item.fileName, kind == MediaKind.video ? 'video' : 'audio', item.mimeType, item.size), item);
  }

  Future<void> chooseMedia(MediaKind kind) async {
    final picked = await _pickMedia(kind);
    if (picked == null) return;
    setState(() {
      media = picked.$1;
      if (name.text.trim().isEmpty) name.text = picked.$2.name;
    });
  }

  /// The languages whose words audio the texts file has timings for ("words"), each needing its file.
  List<String> get wordLanguages => orderedLanguages(texts?.words.keys ?? const <String>[]);
  bool get wordsReady => wordLanguages.every(wordsMedia.containsKey);

  Future<void> chooseWordsAudio(String language) async {
    final picked = await _pickMedia(MediaKind.audio);
    if (picked != null) setState(() => wordsMedia[language] = picked.$1);
  }

  /// The words audio to save with the recording: each chosen file with its word timings.
  Map<String, RecordingWords> get chosenWords {
    final t = texts;
    if (t == null) return const {};
    return {
      for (final language in wordLanguages) if (wordsMedia[language] case final m?)
        language: RecordingWords(m.sourceId, m.sourceKey, t.words[language]!, fileName: m.name, mimeType: m.mimeType, size: m.size),
    };
  }

  void _readTexts() {
    final fileName = textsName, bytes = textsBytes;
    if (fileName == null || bytes == null) return;
    try {
      texts = parseRecordingTextsBytes(fileName, bytes, language);
      textsError = null;
      // LanguageTutor's files say which language their audio is in.
      final own = texts!.language;
      if (own != null && own != language) { language = own; translations.remove(own); }
    } on RecordingTextsException catch (e) { texts = null; textsError = e.message; }
  }

  void _useTextsFile(String fileName, List<int> bytes) => setState(() {
    textsName = fileName; textsBytes = Uint8List.fromList(bytes);
    source = TextsSource.manual;
    wordsMedia.clear();
    _readTexts();
  });

  Future<void> chooseTextsFile() async {
    // On Android, custom extensions become MIME types that often don't match what providers report,
    // so there any file may be picked and the extension is checked when reading it.
    final android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final result = await FilePicker.platform.pickFiles(withData: true, type: android ? FileType.any : FileType.custom,
      allowedExtensions: android ? null : [for (final e in recordingTextsExtensions) e.substring(1)]);
    final file = result?.files.single;
    if (file == null || file.bytes == null) return;
    _useTextsFile(file.name, file.bytes!);
  }

  bool get hasBasics => !busy && media != null && (!isNew || name.text.trim().isNotEmpty);
  bool get canUseFile => hasBasics && source == TextsSource.manual && texts != null && wordsReady;
  bool get canSendToAi => hasBasics && source == TextsSource.ai && aiAllowed;

  /// The media, fetched from its source for saving on this device.
  Future<Recording> _saveLocally(Recording recording, RecordingMedia chosen) => saveRecordingLocally(store, mediaSource!, recording,
    chosen.sourceKey, chosen.mimeType, chosen.name, (v) { if (mounted) setState(() => saving = v); });

  /// A recording made here from [t] and the chosen media: kept on this device (or in a private source).
  Recording _ownRecording(RecordingTexts t, RecordingMedia chosen, String idPrefix, String source) {
    final now = DateTime.now().toUtc().toIso8601String();
    final user = widget.api.user;
    return Recording('$idPrefix-${DateTime.now().microsecondsSinceEpoch}', group?.id ?? '', name.text.trim(),
      {language: RecordingAudio('ready', now, 0, null, t.startMs, t.filledEnds(_noEndMs(t)), null, null, chosen.sourceKey)},
      t.sentences, null, RecordingInfo(uploaderId: user?.id, author: user?.email.split('@').first, createdAt: now, source: source),
      chosenWords, t.wordTranslations);
  }

  /// "Save only locally": the recording exists only on this device. For a private source, it is also
  /// saved there (`records/<id>.json`), so other devices with that source can download it.
  Future<void> saveOnlyLocally() async {
    final chosen = media, t = texts, source = mediaSource;
    if (!canUseFile || chosen == null || t == null || source == null) return;
    setState(() { busy = true; saving = 0; });
    try {
      final private = own && source.type == SourceType.private;
      final recording = _ownRecording(t, chosen, private ? 'own' : 'local', private ? 'private' : 'local');
      if (private) {
        await source.writeBytes(ownRecordingKey(recording.id), utf8.encode(jsonEncode(recording.toJson())), 'application/json');
      }
      await _saveLocally(recording, chosen);
      showMessage(private ? 'recordingSavedToSource' : 'recordingSavedLocally', {'name': source.name});
      if (mounted) Navigator.pop(context, true);
    } catch (e) { showError(e); }
    finally { if (mounted) setState(() { busy = false; saving = null; }); }
  }

  /// The end of a last sentence without one: an hour after its start (playing stops at the end of the media).
  static int _noEndMs(RecordingTexts t) => t.startMs.last + 3600000;

  /// "Share": shared with the group, and saved on this device too.
  Future<void> share() async {
    final chosen = media, t = texts;
    if (!canUseFile || chosen == null || t == null) return;
    setState(() => busy = true);
    String? id;
    try {
      id = await widget.api.createRecording(group!.id, name.text.trim(), language, chosen, t, words: chosenWords);
      setState(() => saving = 0);
      await _saveLocally(await widget.api.recording(id), chosen);
      showMessage('recordingShared');
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (id == null) { showError(e); }
      else {
        showMessage('sharedNotSavedLocally', {'error': _message(e)});
        if (mounted) Navigator.pop(context, true);
      }
    }
    finally { if (mounted) setState(() { busy = false; saving = null; }); }
  }

  /// AI: queued on the server, which shares it once transcribed and translated.
  Future<void> sendToAi() async {
    final chosen = media;
    if (!canSendToAi || chosen == null) return;
    setState(() => busy = true);
    try {
      await widget.api.createRecording(group!.id, name.text.trim(), language, chosen, null,
        translations: orderedLanguages(translations.where((l) => l != language)));
      showMessage('recordingQueued');
      if (mounted) Navigator.pop(context, true);
    } catch (e) { showError(e); }
    finally { if (mounted) setState(() => busy = false); }
  }

  /// An existing recording: its audio in [language] is added or replaced on the server.
  Future<void> saveLanguage() async {
    final chosen = media, recording = widget.recording;
    final ownTexts = source == TextsSource.manual ? texts : null;
    if (chosen == null || recording == null || !(source == TextsSource.ai ? canSendToAi : canUseFile)) return;
    setState(() => busy = true);
    try {
      await widget.api.setRecordingAudio(recording.id, language, chosen, ownTexts, words: ownTexts == null ? const {} : chosenWords);
      showMessage(ownTexts == null ? 'recordingSavedAi' : 'recordingSaved');
      if (mounted) Navigator.pop(context, true);
    } catch (e) { showError(e); }
    finally { if (mounted) setState(() => busy = false); }
  }

  /// Why AI can't be used, or what is left of the allowance.
  String aiInfo(BuildContext context) {
    if (group?.mayUseAi != true) return context.tr('aiNotForRole');
    final a = allowance;
    if (!allowanceLoaded || a == null) return context.tr('textsAiHint');
    if (!a.enabled) {
      return context.tr(switch (a.reason) { 'disabled' => 'aiDisabled', 'group_minutes' => 'aiGroupQuotaReached', _ => 'aiQuotaReached' });
    }
    return [
      context.tr('textsAiHint'),
      if (a.remainingMinutes != null) context.tr('aiRemainingMinutes', {'minutes': a.remainingMinutes!.toStringAsFixed(0)}),
      if (a.remainingRecordings != null) context.tr('aiRemainingRecordings', {'count': a.remainingRecordings}),
      if (a.maxDurationMinutes != null) context.tr('aiMaxDuration', {'minutes': a.maxDurationMinutes}),
    ].join(' · ');
  }

  /// Why "Share" can't be used, or how many shares are left this month; null when nothing to say.
  String? shareInfo(BuildContext context) {
    final a = shareAllowance;
    if (a == null) return null;
    if (!a.enabled) return context.tr(a.limit == 0 ? 'shareNotAllowed' : 'shareQuotaReached');
    return a.remaining == null ? null : context.tr('shareRemaining', {'count': a.remaining});
  }

  /// For an existing recording: whether its texts in languages the file lacks would stop matching.
  bool get countDiffers {
    final r = widget.recording, t = texts;
    if (r == null || t == null || r.sentenceCount == 0 || r.sentenceCount == t.count) return false;
    return r.sentences.entries.any((e) => !t.sentences.containsKey(e.key) && e.value.any((s) => s.isNotEmpty));
  }

  @override Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final recording = widget.recording;
    final chosen = media;
    Widget heading(String key) => Padding(padding: const EdgeInsets.only(top: 22, bottom: 8),
      child: Text(context.tr(key), style: theme.textTheme.titleMedium));
    return Scaffold(appBar: AppBar(title: Text(context.tr(isNew ? 'newRecording' : 'addAudioLanguage'))),
      body: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 640), child: ListView(padding: const EdgeInsets.all(20), children: [
        if (group != null) Text(context.tr('groupLabel', {'name': group!.name}), style: theme.textTheme.titleMedium),
        if (recording != null) Text(recording.name, style: theme.textTheme.titleLarge),

        heading('recordingMedia'),
        if (!sourceLoaded) const LinearProgressIndicator()
        else if (mediaSource == null) Text(context.tr('chatNoSharedSource'), style: TextStyle(color: theme.colorScheme.error))
        else ...[
          Row(children: [Icon(sourceIcon(mediaSource!), size: 18), const SizedBox(width: 6),
            Expanded(child: Text(sourceLabel(context, mediaSource!), style: theme.textTheme.labelLarge))]),
          const SizedBox(height: 4),
          Text(context.tr(isNew ? 'recordingMediaFirst' : 'recordingMediaHint', {'name': mediaSource!.name}), style: theme.textTheme.bodySmall),
        ],
        const SizedBox(height: 8),
        if (chosen != null) Card(child: ListTile(
          leading: Icon(chosen.kind == 'video' ? Icons.videocam : Icons.mic),
          title: Text(chosen.name), subtitle: Text([context.tr(chosen.kind == 'video' ? 'mediaVideos' : 'mediaAudio'),
            if (chosen.size != null) formatMegabytes(chosen.size!)].join(' · ')))),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(onPressed: busy || mediaSource == null ? null : () => chooseMedia(MediaKind.audio),
            icon: const Icon(Icons.library_music), label: Text(context.tr('chooseMediaAudio'))),
          OutlinedButton.icon(onPressed: busy || mediaSource == null ? null : () => chooseMedia(MediaKind.video),
            icon: const Icon(Icons.video_library), label: Text(context.tr('chooseMediaVideo'))),
        ]),

        if (chosen != null || !isNew) ...[
          if (isNew) ...[
            const SizedBox(height: 22),
            TextField(controller: name, enabled: !busy, onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: context.tr('recordingName'), border: const OutlineInputBorder())),
          ],
          heading('textsSource'),
          if (!own) RadioGroup<TextsSource>(groupValue: source, onChanged: (v) { if (v != null && !busy) setState(() => source = v); },
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              RadioListTile<TextsSource>(value: TextsSource.manual, contentPadding: EdgeInsets.zero, enabled: !busy,
                title: Text(context.tr('textsFromFile')), subtitle: Text(context.tr('textsFromFileHint'))),
              RadioListTile<TextsSource>(value: TextsSource.ai, contentPadding: EdgeInsets.zero, enabled: !busy && aiAllowed,
                title: Text(context.tr('textsAi')), subtitle: Text(aiInfo(context),
                  style: aiAllowed ? null : TextStyle(color: theme.colorScheme.error))),
            ])),
          const SizedBox(height: 8),
          if (source == TextsSource.manual) ..._fileSection(context) else ..._aiSection(context),
          if (recording?.audio.containsKey(language) == true) Padding(padding: const EdgeInsets.only(top: 8),
            child: Text(context.tr('replacesMedia'), style: TextStyle(color: theme.colorScheme.error))),
        ],

        const SizedBox(height: 20),
        if (busy) Padding(padding: const EdgeInsets.only(bottom: 12), child: LinearProgressIndicator(value: saving == 0 ? null : saving)),
        Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.end, children: _actions(context)),
      ]))));
  }

  Widget _languageField(BuildContext context, Iterable<String> codes) {
    final items = orderedLanguages({...codes, language});
    return InputDecorator(decoration: InputDecoration(labelText: context.tr('originalLanguage'), border: const OutlineInputBorder()),
      child: DropdownButtonHideUnderline(child: DropdownButton<String>(value: language, isExpanded: true, isDense: true,
        items: [for (final c in items) DropdownMenuItem(value: c, child: Text(languageNames[c] ?? c))],
        onChanged: busy ? null : (v) { if (v != null) setState(() { language = v; translations.remove(v); _readTexts(); }); })));
  }

  List<Widget> _fileSection(BuildContext context) {
    final theme = Theme.of(context);
    final t = texts, recording = widget.recording;
    // LanguageTutor's files say which languages they have; other files may be in any language.
    final fileLanguages = t?.language != null ? t!.sentences.keys : languageNames.keys;
    return [
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton.icon(onPressed: busy ? null : chooseTextsFile, icon: const Icon(Icons.description), label: Text(context.tr('chooseTextsFile'))),
      ]),
      if (textsName != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(textsName!, style: theme.textTheme.bodyMedium)),
      if (t != null) Text(context.tr('textsSummary', {'count': t.count,
        'languages': [for (final l in t.sentences.keys) languageNames[l] ?? l].join(', ')})),
      if (textsError != null) Padding(padding: const EdgeInsets.only(top: 4),
        child: Text(textsError!, style: TextStyle(color: theme.colorScheme.error))),
      if (t != null && wordLanguages.isNotEmpty) ..._wordsSection(context, t),
      if (countDiffers) Padding(padding: const EdgeInsets.only(top: 4), child: Text(
        context.tr('textsCountDiffers', {'existing': recording!.sentenceCount, 'count': t!.count}),
        style: TextStyle(color: theme.colorScheme.error))),
      if (textsName != null || !isNew) ...[const SizedBox(height: 16), _languageField(context, fileLanguages)],
      if (isNew && !own && shareInfo(context) != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(shareInfo(context)!,
        style: shareAllowed ? theme.textTheme.bodySmall : TextStyle(color: theme.colorScheme.error))),
    ];
  }

  /// The texts file has words: per language its words audio, to be chosen in Media.
  List<Widget> _wordsSection(BuildContext context, RecordingTexts t) {
    final theme = Theme.of(context);
    return [
      Padding(padding: const EdgeInsets.only(top: 16, bottom: 4), child: Text(context.tr('wordsAudio'), style: theme.textTheme.titleSmall)),
      Text(context.tr('wordsAudioHint'), style: theme.textTheme.bodySmall),
      const SizedBox(height: 4),
      for (final language in wordLanguages) Card(child: ListTile(
        leading: Icon(Icons.record_voice_over, color: wordsMedia.containsKey(language) ? theme.colorScheme.primary : theme.colorScheme.error),
        title: Text(context.tr('wordsAudioFor', {'language': languageNames[language] ?? language})),
        subtitle: Text([
          wordsMedia[language]?.name ?? context.tr('wordsAudioMissing'),
          context.tr('wordsCount', {'count': t.words[language]!.length}),
        ].join(' · '), style: wordsMedia.containsKey(language) ? null : TextStyle(color: theme.colorScheme.error)),
        trailing: OutlinedButton.icon(onPressed: busy || mediaSource == null ? null : () => chooseWordsAudio(language),
          icon: const Icon(Icons.library_music), label: Text(context.tr('chooseMediaAudio'))),
      )),
    ];
  }

  List<Widget> _aiSection(BuildContext context) => [
    _languageField(context, languageNames.keys),
    if (isNew) ...[
      Padding(padding: const EdgeInsets.only(top: 16, bottom: 8), child: Text(context.tr('translateInto'), style: Theme.of(context).textTheme.titleSmall)),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final c in languageNames.keys) if (c != language) FilterChip(label: Text(languageNames[c]!), selected: translations.contains(c),
          onSelected: busy ? null : (on) => setState(() => on ? translations.add(c) : translations.remove(c))),
      ]),
    ],
  ];

  List<Widget> _actions(BuildContext context) {
    final cancel = TextButton(onPressed: busy ? null : () => Navigator.pop(context), child: Text(context.tr('cancel')));
    if (!isNew) {
      return [cancel, FilledButton.icon(onPressed: (source == TextsSource.ai ? canSendToAi : canUseFile) ? saveLanguage : null,
        icon: const Icon(Icons.save), label: Text(context.tr('saveRecording')))];
    }
    if (own) {
      return [cancel, FilledButton.icon(onPressed: canUseFile ? saveOnlyLocally : null, icon: const Icon(Icons.save), label: Text(context.tr('saveRecording')))];
    }
    if (source == TextsSource.ai) {
      return [cancel, FilledButton.icon(onPressed: canSendToAi ? sendToAi : null, icon: const Icon(Icons.auto_awesome), label: Text(context.tr('sendToAi')))];
    }
    return [
      cancel,
      OutlinedButton.icon(onPressed: canUseFile ? saveOnlyLocally : null, icon: const Icon(Icons.phone_android), label: Text(context.tr('saveOnlyLocally'))),
      FilledButton.icon(onPressed: canUseFile && shareAllowed ? share : null, icon: const Icon(Icons.cloud_upload), label: Text(context.tr('share'))),
    ];
  }
}

/// [bytes] as megabytes with one decimal, e.g. "12.3 MB" (at least "0.1 MB").
String formatMegabytes(int bytes) {
  final mb = bytes / (1024 * 1024);
  return '${(mb < 0.1 ? 0.1 : mb).toStringAsFixed(1)} MB';
}

/// Where the user's own recording [id] is kept in a private source.
String ownRecordingKey(String id) => 'records/$id.json';

/// Saves [recording] on this device with its audio: the file [key] of [source] (of type [mimeType], named
/// [name]), and its words audio (each in the same source).
Future<Recording> saveRecordingLocally(OfflineChapters store, FileSource source, Recording recording, String key,
    String? mimeType, String name, void Function(double) onProgress) {
  ProgressCallback report(void Function(double) progress) => (received, total) { if (total > 0) progress(received / total); };
  return store.saveOwn(recording, onProgress,
    native: (language, path, progress) async {
      await source.download(key, path, onProgress: report(progress));
      return AudioCache.extensionFor(mimeType, name);
    },
    web: (language, progress) async => (await source.read(key, onProgress: report(progress)), mimeType ?? 'audio/mpeg'),
    nativeWords: (language, path, progress) async {
      final w = recording.words[language]!;
      await source.download(w.sourceKey, path, onProgress: report(progress));
      return AudioCache.extensionFor(w.mimeType, w.fileName ?? w.sourceKey);
    },
    webWords: (language, progress) async {
      final w = recording.words[language]!;
      return (await source.read(w.sourceKey, onProgress: report(progress)), w.mimeType ?? 'audio/mpeg');
    });
}
