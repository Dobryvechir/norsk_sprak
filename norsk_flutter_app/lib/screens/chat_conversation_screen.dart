import 'dart:async';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import '../l10n/l10n.dart';
import '../models/chat.dart';
import '../services/chat_api.dart';
import '../services/document_store.dart';
import '../services/media_library.dart';
import '../services/media_store.dart';
import '../services/sources/sources.dart';
import '../widgets/source_selector.dart';
import 'audio_record_screen.dart';
import 'camera_capture_screen.dart';
import 'chat_members_screen.dart';
import 'chat_widgets.dart';
import 'media_list_screen.dart';
import 'media_view_screen.dart';

/// One chat: its messages (checked for new ones every few seconds) and a field to write. Pictures,
/// audio, video and files are uploaded through our server into the shared source of the chat's group
/// (`chat/<group id>/…`), and the message refers to the file there. Without a shared source for the
/// group, nothing can be attached.
class ChatConversationScreen extends StatefulWidget {
  final ChatApi chat; final ChatConversation conversation; final ChatPerson me;
  const ChatConversationScreen({super.key, required this.chat, required this.conversation, required this.me});
  @override State<ChatConversationScreen> createState() => _ChatConversationScreenState();
}

class _ChatConversationScreenState extends State<ChatConversationScreen> {
  static const pollEvery = Duration(seconds: 4);
  final input = TextEditingController();
  /// Where attachments go: the first shared source of the chat's group (null when it has none).
  SharedSource? target;
  final messages = <ChatMessage>[];
  /// Members by id, for names and photos.
  var people = <String, ChatPerson>{};
  Timer? poll;
  bool loading = true, sending = false, polling = false;
  String? error;

  ChatConversation get conv => widget.conversation;
  ChatApi get chat => widget.chat;

  @override void initState() {
    super.initState();
    loadMembers();
    loadTarget();
    refresh();
    poll = Timer.periodic(pollEvery, (_) => refresh());
  }
  @override void dispose() { poll?.cancel(); input.dispose(); MediaTemp.clearAll(); super.dispose(); }

  Future<void> loadMembers() async {
    try {
      final list = await chat.members(conv.id);
      if (mounted) setState(() => people = {for (final m in list) m.id: m});
    } catch (_) {}
  }

  Future<void> loadTarget() async {
    if (Sources.instance.sharedFor(conv.groupId).isEmpty) await Sources.instance.refresh(chat.api);
    if (mounted) setState(() => target = Sources.instance.sharedFor(conv.groupId).firstOrNull);
  }

  /// Fetches the messages newer than the last one shown.
  Future<void> refresh() async {
    if (polling) return;
    polling = true;
    try {
      final fresh = await chat.messages(conv.id, since: messages.isEmpty ? null : messages.last.createdAt);
      if (!mounted) return;
      final known = {for (final m in messages) m.id};
      setState(() { messages.addAll(fresh.where((m) => !known.contains(m.id))); loading = false; error = null; });
      if (fresh.any((m) => !people.containsKey(m.senderId))) loadMembers();
    } catch (e) {
      if (mounted) setState(() { loading = false; error = '$e'; });
    } finally { polling = false; }
  }

  Future<void> send({List<ChatAttachment> attachments = const []}) async {
    final text = input.text.trim();
    if (text.isEmpty && attachments.isEmpty) return;
    setState(() => sending = true);
    try {
      await chat.send(conv.id, text, attachments);
      input.clear();
      await refresh();
    } catch (e) { if (mounted) showChatError(context, e); }
    finally { if (mounted) setState(() => sending = false); }
  }

  // ----- Attachments -----

  /// Uploads with [upload] into the group's shared source as `chat/<group id>/<stamp>_<name>` while a
  /// progress dialog is shown over [context], then sends it. [upload] may instead return the key of a
  /// file already in that source, which is then sent as it is.
  Future<void> shareUpload(BuildContext context, AttachmentKind kind, String name, String mimeType, int? size,
      Future<String?> Function(SharedSource source, String key, ProgressCallback onProgress) upload) async {
    final source = target;
    if (source == null) { showChatError(context, trNow('chatNoSharedSource')); return; }
    final progress = ValueNotifier<double?>(null);
    final navigator = Navigator.of(context);
    unawaited(showDialog<void>(context: context, barrierDismissible: false, builder: (ctx) => PopScope(canPop: false, child: AlertDialog(
      title: Text(ctx.tr('chatUploading')),
      content: ValueListenableBuilder<double?>(valueListenable: progress, builder: (_, v, __) => LinearProgressIndicator(value: v))))));
    ChatAttachment? attachment;
    try {
      final key = 'chat/${conv.groupId}/${stamp()}_$name';
      final existing = await upload(source, key, (sent, total) { if (total > 0) progress.value = sent / total; });
      attachment = ChatAttachment(kind, name, sourceId: source.shared.id, key: existing ?? key, mimeType: mimeType, size: size);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(this.context).showSnackBar(SnackBar(content: Text(MediaLibrary.message(e))));
    } finally { navigator.pop(); }
    if (attachment != null) await send(attachments: [attachment]);
  }

  static String stamp() {
    final t = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}${two(t.month)}${two(t.day)}_${two(t.hour)}${two(t.minute)}${two(t.second)}';
  }

  static AttachmentKind kindOf(String mimeType) => mimeType.startsWith('image/') ? AttachmentKind.picture
    : mimeType.startsWith('audio/') ? AttachmentKind.audio : mimeType.startsWith('video/') ? AttachmentKind.video : AttachmentKind.file;

  /// A media type from the file name; unknown ones are sent as plain files.
  static String mimeTypeOfFile(String name) {
    const other = 'application/octet-stream';
    final ext = p.extension(name).toLowerCase();
    if (ext == '.pdf') return 'application/pdf';
    if (ext == '.gif') return 'image/gif';
    for (final kind in MediaKind.values) {
      final type = mimeTypeFor(name, kind);
      if (type != kind.defaultMimeType || extensionFor(type) == ext) return type;
    }
    return other;
  }

  Future<void> uploadFile() async {
    final result = await FilePicker.platform.pickFiles(withData: kIsWeb);
    final f = result?.files.single;
    if (f == null || !mounted) return;
    final type = mimeTypeOfFile(f.name);
    await shareUpload(context, kindOf(type), f.name, type, f.size, (source, key, onProgress) async {
      f.path != null && !kIsWeb
        ? await source.writeFile(key, f.path!, type, onProgress: onProgress)
        : await source.writeBytes(key, f.bytes!, type, onProgress: onProgress);
      return null;
    });
  }

  /// Sends a picture, video or audio just captured: [context] is the capture screen's.
  Future<void> sendCaptured(BuildContext context, LocalMedia media, Duration? _) async {
    final kind = switch (media.kind) { MediaKind.picture => AttachmentKind.picture, MediaKind.video => AttachmentKind.video, MediaKind.audio => AttachmentKind.audio };
    final name = '${media.kind.name}_${stamp()}${extensionFor(media.mimeType)}';
    final size = await media.length();
    if (context.mounted) {
      await shareUpload(context, kind, name, media.mimeType, size, (source, key, onProgress) async {
        final path = media.path;
        path != null && !kIsWeb
          ? await source.writeFile(key, path, media.mimeType, onProgress: onProgress)
          : await source.writeBytes(key, await media.readBytes(), media.mimeType, onProgress: onProgress);
        return null;
      });
    }
    await media.delete();
  }

  void capture(Widget screen) => Navigator.push(context, MaterialPageRoute(fullscreenDialog: true, builder: (_) => screen));

  /// Sends a saved picture, video or audio from any of the user's sources: one in the group's shared
  /// source is sent as it is; one elsewhere is copied there first.
  Future<void> fromMedia(MediaKind kind) async {
    if (target == null) { showChatError(context, trNow('chatNoSharedSource')); return; }
    final from = await pickSource(context);
    if (from == null || !mounted) return;
    final item = await Navigator.push<MediaItem>(context, MaterialPageRoute(builder: (_) => MediaListScreen(
      library: MediaLibrary(from), kind: kind, picking: true)));
    if (item == null || !mounted) return;
    await shareUpload(context, kindOf(item.mimeType), item.fileName, item.mimeType, item.size, (source, key, onProgress) async {
      if (from.id == source.id) return item.key;
      if (kIsWeb) {
        await source.writeBytes(key, await from.read(item.key), item.mimeType, onProgress: onProgress);
      } else {
        // A temporary copy, removed with the others on leaving the chat.
        final path = await MediaTemp.newPath(extensionFor(item.mimeType));
        await from.download(item.key, path);
        await source.writeFile(key, path, item.mimeType, onProgress: onProgress);
      }
      return null;
    });
  }

  Future<void> attach() async {
    if (target == null) { showChatError(context, trNow('chatNoSharedSource')); return; }
    final choice = await showModalBottomSheet<String>(context: context, builder: (ctx) => SafeArea(child: ListView(shrinkWrap: true, children: [
      ListTile(leading: const Icon(Icons.upload_file), title: Text(ctx.tr('docUpload')), onTap: () => Navigator.pop(ctx, 'file')),
      ListTile(leading: const Icon(Icons.photo_camera), title: Text(ctx.tr('mediaNewPicture')), onTap: () => Navigator.pop(ctx, 'picture')),
      ListTile(leading: const Icon(Icons.videocam), title: Text(ctx.tr('mediaNewVideo')), onTap: () => Navigator.pop(ctx, 'video')),
      ListTile(leading: const Icon(Icons.mic), title: Text(ctx.tr('mediaNewAudio')), onTap: () => Navigator.pop(ctx, 'audio')),
      const Divider(),
      ListTile(leading: const Icon(Icons.photo_library), title: Text(ctx.tr('chatFromMedia', {'kind': ctx.tr('mediaPictures')})), onTap: () => Navigator.pop(ctx, 'mediaPicture')),
      ListTile(leading: const Icon(Icons.video_library), title: Text(ctx.tr('chatFromMedia', {'kind': ctx.tr('mediaVideos')})), onTap: () => Navigator.pop(ctx, 'mediaVideo')),
      ListTile(leading: const Icon(Icons.library_music), title: Text(ctx.tr('chatFromMedia', {'kind': ctx.tr('mediaAudio')})), onTap: () => Navigator.pop(ctx, 'mediaAudio')),
    ])));
    switch (choice) {
      case 'file': await uploadFile();
      case 'picture': capture(CameraCaptureScreen(kind: MediaKind.picture, onCaptured: sendCaptured));
      case 'video': capture(CameraCaptureScreen(kind: MediaKind.video, onCaptured: sendCaptured));
      case 'audio': capture(AudioRecordScreen(onCaptured: sendCaptured));
      case 'mediaPicture': await fromMedia(MediaKind.picture);
      case 'mediaVideo': await fromMedia(MediaKind.video);
      case 'mediaAudio': await fromMedia(MediaKind.audio);
    }
  }

  // ----- Subgroup actions -----

  Future<void> leaveOrDelete() async {
    final owner = conv.isOwner;
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(ctx.tr(owner ? 'chatDeleteSubgroupQuestion' : 'chatLeaveQuestion', {'name': conv.name})),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.tr('cancel'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.tr(owner ? 'delete' : 'chatLeave'))),
      ]));
    if (ok != true) return;
    try {
      owner ? await chat.deleteSubgroup(conv.subgroupId) : await chat.leave(conv.subgroupId);
      if (mounted) Navigator.pop(context);
    } catch (e) { if (mounted) showChatError(context, e); }
  }

  Future<void> openMembers() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => ChatMembersScreen(chat: chat, conversation: conv, me: widget.me)));
    loadMembers();
  }

  @override Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shown = messages.reversed.toList();
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(conv.name, overflow: TextOverflow.ellipsis),
          Text([conv.isGroup ? context.tr('chatGroupChat') : conv.groupName, if (conv.family) context.tr('chatFamily')].join(' · '),
            style: theme.textTheme.bodySmall, overflow: TextOverflow.ellipsis),
        ]),
        actions: [
          IconButton(tooltip: context.tr('chatMembers'), onPressed: openMembers, icon: Icon(conv.family ? Icons.family_restroom : Icons.people)),
          if (conv.isSubgroup) PopupMenuButton<String>(onSelected: (_) => leaveOrDelete(), itemBuilder: (ctx) => [
            PopupMenuItem(value: 'x', child: Text(ctx.tr(conv.isOwner ? 'chatDeleteSubgroup' : 'chatLeave'))),
          ]),
        ]),
      body: SafeArea(child: Column(children: [
        if (error != null && messages.isEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(error!, style: TextStyle(color: theme.colorScheme.error))),
        Expanded(child: loading ? const Center(child: CircularProgressIndicator())
          : messages.isEmpty ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(context.tr('chatNoMessages'), textAlign: TextAlign.center)))
          : ListView.builder(reverse: true, padding: const EdgeInsets.all(8), itemCount: shown.length, itemBuilder: (_, i) {
              final m = shown[i];
              final next = i + 1 < shown.length ? shown[i + 1] : null; // the one before it in time
              return _Bubble(chat: chat, message: m, mine: m.senderId == widget.me.id,
                sender: people[m.senderId] ?? ChatPerson(m.senderId, '…'), showSender: next?.senderId != m.senderId);
            })),
        const Divider(height: 1),
        Padding(padding: const EdgeInsets.fromLTRB(4, 4, 4, 4), child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          IconButton(tooltip: context.tr('chatAttach'), onPressed: sending ? null : attach,
            icon: const Icon(Icons.attach_file)),
          Expanded(child: TextField(controller: input, minLines: 1, maxLines: 5, maxLength: 4000, textInputAction: TextInputAction.newline,
            decoration: InputDecoration(hintText: context.tr('chatWrite'), counterText: '', border: const OutlineInputBorder(), isDense: true))),
          IconButton(tooltip: context.tr('chatSend'), onPressed: sending ? null : () => send(),
            icon: sending ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send)),
        ])),
      ])),
    );
  }
}

class _Bubble extends StatelessWidget {
  final ChatApi chat; final ChatMessage message; final ChatPerson sender; final bool mine, showSender;
  const _Bubble({required this.chat, required this.message, required this.sender, required this.mine, required this.showSender});

  @override Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bubble = Container(
      constraints: const BoxConstraints(maxWidth: 420),
      margin: const EdgeInsets.symmetric(vertical: 2),
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      decoration: BoxDecoration(color: mine ? theme.colorScheme.primaryContainer : theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        if (!mine && showSender) Text(sender.displayName, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.primary)),
        for (final a in message.attachments) Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: _AttachmentView(attachment: a)),
        if (message.text.isNotEmpty) SelectableText(message.text),
        Align(alignment: Alignment.bottomRight, child: Text(chatTime(message.time), style: theme.textTheme.labelSmall)),
      ]));
    return Row(mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start, crossAxisAlignment: CrossAxisAlignment.end, children: [
      if (!mine) SizedBox(width: 40, child: showSender ? ChatAvatar(chat: chat, person: sender, radius: 16) : null),
      Flexible(child: bubble),
    ]);
  }
}

/// An attachment: a file in a shared source of the chat's group, read through our server. Pictures show
/// a preview; a tap shows pictures, audio and video full screen, and saves documents (pictures, PDFs,
/// sheets) into Documents on this device. Messages from older versions link to Google Drive instead.
class _AttachmentView extends StatelessWidget {
  final ChatAttachment attachment;
  const _AttachmentView({required this.attachment});

  /// Previews already fetched, by `<source id>/<key>` (kept while the app runs).
  static final _previews = <String, Future<Uint8List>>{};

  SharedSource? get source => Sources.instance.shared.where((s) => s.shared.id == attachment.sourceId).firstOrNull;

  MediaKind? get mediaKind => switch (attachment.kind) {
    AttachmentKind.picture => MediaKind.picture, AttachmentKind.audio => MediaKind.audio,
    AttachmentKind.video => MediaKind.video, AttachmentKind.file => null };

  Future<void> open(BuildContext context) async {
    if (!attachment.inSource) {
      var ok = false;
      try { ok = await launchUrl(Uri.parse(attachment.url), mode: LaunchMode.externalApplication); } catch (_) {}
      if (!ok && context.mounted) showChatError(context, trNow('linkOpenFailed', {'url': attachment.url}));
      return;
    }
    final s = source, kind = mediaKind;
    if (s == null) { showChatError(context, trNow('chatCannotOpen')); return; }
    if (kind != null) {
      await Navigator.push(context, MaterialPageRoute(fullscreenDialog: true, builder: (_) => MediaViewScreen(source: s, kind: kind,
        fileKey: attachment.key, name: attachment.name, mimeType: attachment.mimeType.isEmpty ? null : attachment.mimeType)));
      return;
    }
    final folder = DocFolder.forFile(attachment.name);
    if (folder == null || !validDocumentName(attachment.name)) { showChatError(context, trNow('chatCannotOpen')); return; }
    final messenger = ScaffoldMessenger.of(context);
    try {
      final store = DocumentStore.instance;
      var name = attachment.name;
      if (await store.exists(folder, name)) {
        final ext = p.extension(name);
        name = '${p.basenameWithoutExtension(name)} (${_ChatConversationScreenState.stamp()})$ext';
      }
      await store.write(folder, name, await s.read(attachment.key));
      messenger.showSnackBar(SnackBar(content: Text(trNow('chatSavedToDocuments', {'name': name}))));
    } catch (e) { messenger.showSnackBar(SnackBar(content: Text(MediaLibrary.message(e)))); }
  }

  Widget? preview() {
    if (attachment.kind != AttachmentKind.picture) return null;
    Widget frame(Widget child) => ClipRRect(borderRadius: BorderRadius.circular(8),
      child: ConstrainedBox(constraints: const BoxConstraints(maxHeight: 260), child: child));
    const loading = SizedBox(width: 120, height: 80, child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
    if (attachment.inSource) {
      final s = source;
      if (s == null) return null;
      final bytes = _previews['${s.id}/${attachment.key}'] ??= s.read(attachment.key);
      return FutureBuilder<Uint8List>(future: bytes, builder: (_, snap) => snap.hasError ? const SizedBox.shrink()
        : !snap.hasData ? loading
        : frame(Image.memory(snap.data!, fit: BoxFit.contain, errorBuilder: (_, __, ___) => const SizedBox.shrink())));
    }
    final thumb = attachment.thumbnailUrl;
    if (thumb == null) return null;
    return frame(Image.network(thumb, fit: BoxFit.contain, webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
      loadingBuilder: (_, child, progress) => progress == null ? child : loading));
  }

  @override Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final icon = switch (attachment.kind) {
      AttachmentKind.picture => Icons.image, AttachmentKind.audio => Icons.audiotrack,
      AttachmentKind.video => Icons.movie, AttachmentKind.file => Icons.insert_drive_file };
    final tile = Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, color: theme.colorScheme.primary), const SizedBox(width: 8),
      Flexible(child: Text(attachment.name, style: const TextStyle(decoration: TextDecoration.underline), overflow: TextOverflow.ellipsis)),
      const SizedBox(width: 4), Icon(attachment.inSource ? (mediaKind == null ? Icons.download : Icons.open_in_full) : Icons.open_in_new, size: 16),
    ]);
    final picture = preview();
    return InkWell(onTap: () => open(context), child: picture != null
      ? Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [picture, const SizedBox(height: 4), tile])
      : tile);
  }
}
