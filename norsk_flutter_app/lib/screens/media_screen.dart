import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/api.dart';
import '../services/media_library.dart';
import '../services/media_store.dart';
import '../services/sources/sources.dart';
import '../widgets/source_selector.dart';
import 'audio_record_screen.dart';
import 'camera_capture_screen.dart';
import 'media_list_screen.dart';
import 'media_upload.dart';

/// Media: pictures, videos and audio recorded here and kept in the chosen source (this device, a private
/// bucket used directly, or a shared one through our server). The source last used is chosen again.
/// Every temporary local file is removed on leaving.
class MediaScreen extends StatefulWidget {
  final Api api;
  const MediaScreen({super.key, required this.api});
  @override State<MediaScreen> createState() => _MediaScreenState();
}

class _MediaScreenState extends State<MediaScreen> {
  FileSource? source;

  @override void initState() { super.initState(); MediaTemp.clearAll(); load(); } // leftovers of an interrupted visit
  @override void dispose() { MediaTemp.clearAll(); super.dispose(); }

  Future<void> load() async {
    await Sources.instance.refresh(widget.api);
    final last = await Sources.instance.lastUsed('media');
    if (mounted) setState(() => source = last);
  }

  void choose(FileSource s) { setState(() => source = s); Sources.instance.setLastUsed('media', s); }

  void open(Widget screen, {bool fullscreen = false}) =>
    Navigator.push(context, MaterialPageRoute(fullscreenDialog: fullscreen, builder: (_) => screen));

  Widget entry(IconData icon, String key, VoidCallback onTap) => Card(child: ListTile(
    leading: Icon(icon), title: Text(context.tr(key)), trailing: const Icon(Icons.chevron_right), onTap: onTap));

  @override Widget build(BuildContext context) {
    final s = source;
    final library = s == null ? null : MediaLibrary(s);
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('menuMedia'))),
      body: library == null ? const Center(child: CircularProgressIndicator())
        : Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 520), child: ListView(padding: const EdgeInsets.all(16), children: [
            SourceSelector(value: s!, onChanged: choose),
            const SizedBox(height: 16),
            entry(Icons.add_a_photo, 'mediaNewPicture', () => open(CameraCaptureScreen(library: library, kind: MediaKind.picture), fullscreen: true)),
            entry(Icons.videocam, 'mediaNewVideo', () => open(CameraCaptureScreen(library: library, kind: MediaKind.video), fullscreen: true)),
            entry(Icons.mic, 'mediaNewAudio', () => open(AudioRecordScreen(library: library), fullscreen: true)),
            entry(Icons.upload_file, 'mediaUpload', () => uploadMedia(context, library)),
            const Divider(height: 24),
            entry(Icons.photo_library, 'mediaPictures', () => open(MediaListScreen(library: library, kind: MediaKind.picture))),
            entry(Icons.video_library, 'mediaVideos', () => open(MediaListScreen(library: library, kind: MediaKind.video))),
            entry(Icons.library_music, 'mediaAudio', () => open(MediaListScreen(library: library, kind: MediaKind.audio))),
          ]))),
    );
  }
}
