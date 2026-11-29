import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/sources/sources.dart';

IconData sourceIcon(FileSource s) => switch (s.type) {
  SourceType.local => Icons.phone_android, SourceType.private => Icons.lock_outline, SourceType.shared => Icons.cloud_outlined };

/// "Local (this device)", or the source's name with whether it is private or shared.
String sourceLabel(BuildContext context, FileSource s) => switch (s.type) {
  SourceType.local => context.tr('sourceLocal'),
  SourceType.private => '${s.name} (${context.tr('sourcePrivate')})',
  SourceType.shared => '${s.name} (${context.tr('sourceShared')})',
};

/// The choice of source at the top of Media and Documents.
class SourceSelector extends StatelessWidget {
  final FileSource value;
  final ValueChanged<FileSource>? onChanged;
  const SourceSelector({super.key, required this.value, this.onChanged});

  @override Widget build(BuildContext context) => ListenableBuilder(listenable: Sources.instance, builder: (context, _) {
    final all = Sources.instance.all;
    final current = all.any((s) => s.id == value.id) ? value.id : all.first.id;
    return InputDecorator(
      decoration: InputDecoration(labelText: context.tr('sourceLabel'), border: const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4)),
      child: DropdownButtonHideUnderline(child: DropdownButton<String>(value: current, isExpanded: true,
        items: [for (final s in all) DropdownMenuItem(value: s.id, child: Row(children: [
          Icon(sourceIcon(s), size: 20), const SizedBox(width: 10),
          Expanded(child: Text(sourceLabel(context, s), overflow: TextOverflow.ellipsis)),
        ]))],
        onChanged: onChanged == null ? null : (id) { final s = Sources.instance.byId(id); if (s != null) onChanged!(s); })));
  });
}

/// Asks which source to take a file from; null when cancelled.
Future<FileSource?> pickSource(BuildContext context) => showDialog<FileSource>(context: context, builder: (ctx) => SimpleDialog(
  title: Text(ctx.tr('sourceChoose')),
  children: [for (final s in Sources.instance.all) SimpleDialogOption(onPressed: () => Navigator.pop(ctx, s),
    child: Row(children: [Icon(sourceIcon(s)), const SizedBox(width: 12), Expanded(child: Text(sourceLabel(ctx, s)))]))],
));
