import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/folders.dart';

/// [folder] for people: "Top level", or its parts joined by " / ".
String folderLabel(BuildContext context, String folder) =>
  folder.isEmpty ? context.tr('folderRoot') : folder.replaceAll('/', ' / ');

/// Where a list is: the root and each folder down to [folder], each tappable to go there, and at the
/// end a "New folder" button when [onNewFolder] is given.
class FolderBar extends StatelessWidget {
  final String folder;
  final ValueChanged<String> onOpen;
  final VoidCallback? onNewFolder;
  const FolderBar({super.key, required this.folder, required this.onOpen, this.onNewFolder});

  @override Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final parts = folder.isEmpty ? const <String>[] : folder.split('/');
    Widget crumb(String label, String path, {IconData? icon}) {
      final current = path == folder;
      return TextButton.icon(onPressed: current ? null : () => onOpen(path),
        style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 6),
          disabledForegroundColor: theme.colorScheme.onSurface),
        icon: Icon(icon ?? Icons.folder_outlined, size: 18),
        label: Text(label, style: current ? const TextStyle(fontWeight: FontWeight.w600) : null));
    }
    return Row(children: [
      Expanded(child: SingleChildScrollView(scrollDirection: Axis.horizontal, reverse: true, child: Row(children: [
        crumb(context.tr('folderRoot'), '', icon: Icons.home_outlined),
        for (var i = 0; i < parts.length; i++) ...[
          Icon(Icons.chevron_right, size: 18, color: theme.colorScheme.outline),
          crumb(parts[i], parts.take(i + 1).join('/')),
        ],
      ]))),
      if (onNewFolder != null) Padding(padding: const EdgeInsets.only(left: 8),
        child: FilledButton.tonalIcon(onPressed: onNewFolder, icon: const Icon(Icons.create_new_folder_outlined), label: Text(context.tr('folderNew')))),
    ]);
  }
}

/// A folder in a list: tap to open it; [onDelete] (for an empty folder) offers to delete it.
class FolderTile extends StatelessWidget {
  final String name;
  final VoidCallback onOpen;
  final VoidCallback? onDelete;
  const FolderTile({super.key, required this.name, required this.onOpen, this.onDelete});
  @override Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(child: ListTile(
      leading: Icon(Icons.folder, color: theme.colorScheme.primary),
      title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
      onTap: onOpen,
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (onDelete != null) IconButton(tooltip: context.tr('delete'), onPressed: onDelete,
          icon: Icon(Icons.delete_outline, color: theme.colorScheme.error)),
        const Icon(Icons.chevron_right),
      ])));
  }
}

/// Asks for the name of a new folder inside [parent]; returns its whole path. A name already in
/// [existing] (paths), or a path for which [fits] is false (too long for the source), is refused.
Future<String?> askNewFolder(BuildContext context, String parent, Set<String> existing, {bool Function(String path)? fits}) =>
  showDialog<String>(context: context, builder: (_) => _NewFolderDialog(parent: parent, existing: existing, fits: fits));

class _NewFolderDialog extends StatefulWidget {
  final String parent; final Set<String> existing; final bool Function(String path)? fits;
  const _NewFolderDialog({required this.parent, required this.existing, this.fits});
  @override State<_NewFolderDialog> createState() => _NewFolderDialogState();
}

class _NewFolderDialogState extends State<_NewFolderDialog> {
  final name = TextEditingController();
  String? error;

  @override void dispose() { name.dispose(); super.dispose(); }

  void create() {
    final text = name.text.trim();
    final path = joinPath(widget.parent, text);
    final problem = text.isEmpty ? context.tr('mediaNameRequired')
      : !validPathPart(text) ? context.tr('folderNameInvalid')
      : widget.existing.any((f) => f.toLowerCase() == path.toLowerCase()) ? context.tr('folderExists', {'name': text})
      : !(widget.fits?.call(path) ?? keyFits(path)) ? context.tr('folderTooLong')
      : null;
    if (problem != null) { setState(() => error = problem); return; }
    Navigator.pop(context, path);
  }

  @override Widget build(BuildContext context) => AlertDialog(
    title: Text(context.tr('folderNew')),
    content: SizedBox(width: 360, child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(context.tr('folderIn', {'folder': folderLabel(context, widget.parent)}), style: Theme.of(context).textTheme.bodySmall),
      const SizedBox(height: 12),
      TextField(controller: name, autofocus: true, textInputAction: TextInputAction.done, onSubmitted: (_) => create(),
        decoration: InputDecoration(labelText: context.tr('folderName'), border: const OutlineInputBorder(), errorText: error, errorMaxLines: 3)),
    ])),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr('cancel'))),
      FilledButton(onPressed: create, child: Text(context.tr('create'))),
    ],
  );
}

/// A form field showing the folder something is saved into; tapping it lets the user choose another.
class FolderField extends StatelessWidget {
  final String folder;
  final VoidCallback? onTap;
  const FolderField({super.key, required this.folder, this.onTap});
  @override Widget build(BuildContext context) => InkWell(onTap: onTap, borderRadius: BorderRadius.circular(4),
    child: InputDecorator(isEmpty: false, decoration: InputDecoration(labelText: context.tr('folderLabel'), enabled: onTap != null,
        border: const OutlineInputBorder(), prefixIcon: const Icon(Icons.folder_outlined), suffixIcon: const Icon(Icons.arrow_drop_down)),
      child: Text(folderLabel(context, folder), maxLines: 2, overflow: TextOverflow.ellipsis)));
}

/// Lets the user choose a folder among [folders] (paths), starting at [initial], and make new ones on
/// the way. A new folder exists only once something is saved in it. Returns the chosen folder.
Future<String?> chooseFolder(BuildContext context, Set<String> folders, String initial, {bool Function(String path)? fits}) =>
  showDialog<String>(context: context, builder: (_) => _ChooseFolderDialog(folders: folders, initial: initial, fits: fits));

class _ChooseFolderDialog extends StatefulWidget {
  final Set<String> folders; final String initial; final bool Function(String path)? fits;
  const _ChooseFolderDialog({required this.folders, required this.initial, this.fits});
  @override State<_ChooseFolderDialog> createState() => _ChooseFolderDialogState();
}

class _ChooseFolderDialogState extends State<_ChooseFolderDialog> {
  late final folders = {...widget.folders};
  late String folder = widget.initial.isEmpty || folders.contains(widget.initial) ? widget.initial : '';

  Future<void> newFolder() async {
    final path = await askNewFolder(context, folder, folders, fits: widget.fits);
    if (path != null && mounted) setState(() { folders.add(path); folder = path; });
  }

  @override Widget build(BuildContext context) {
    final subfolders = subfoldersOf(folders, folder);
    return AlertDialog(
      title: Text(context.tr('folderChoose')),
      contentPadding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      content: SizedBox(width: 420, height: 360, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        FolderBar(folder: folder, onOpen: (f) => setState(() => folder = f), onNewFolder: newFolder),
        const Divider(),
        Expanded(child: subfolders.isEmpty ? const SizedBox.shrink() : ListView(children: [
          for (final name in subfolders) ListTile(dense: true, leading: Icon(Icons.folder, color: Theme.of(context).colorScheme.primary),
            title: Text(name), trailing: const Icon(Icons.chevron_right),
            onTap: () => setState(() => folder = joinPath(folder, name))),
        ])),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr('cancel'))),
        FilledButton(onPressed: () => Navigator.pop(context, folder), child: Text(context.tr('folderUseThis'))),
      ],
    );
  }
}
