import 'document_store.dart';

/// A document that is on this device and in the other source with different sizes: left alone by
/// [DocumentSync] and listed for the user.
class SyncConflict {
  final DocFolder folder;
  final String name;
  final int localSize, remoteSize;
  const SyncConflict(this.folder, this.name, this.localSize, this.remoteSize);
}

/// What one synchronization did.
class SyncReport {
  int uploaded = 0, downloaded = 0, unchanged = 0;
  final conflicts = <SyncConflict>[];
  /// `<folder>/<name>: <error>` for each file that failed.
  final errors = <String>[];
}

/// Synchronizes the documents on this device ([local]: `document/pictures`, `document/pdf`,
/// `document/sheets`) with the same folders of another source ([remote]):
/// - only here → copied there; only there → copied here;
/// - on both with the same size → left alone; with different sizes → a [SyncConflict], left alone.
/// Files in subfolders count too (their names are paths), and an empty folder on one side only is
/// created on the other. Only files with the folder's extensions count. Nothing is ever deleted.
class DocumentSync {
  DocumentSync(this.remote, this.local);
  final DocumentStore remote, local;

  /// Runs the synchronization. [onProgress] gets the number of transfers done, their total and the
  /// file being transferred. A failure to list a source at all throws; a failing file is noted in
  /// [SyncReport.errors] and the rest go on.
  Future<SyncReport> run({void Function(int done, int total, String name)? onProgress}) async {
    final report = SyncReport();
    final uploads = <(DocFolder, String)>[];
    final downloads = <(DocFolder, String)>[];
    // First compare everything, so the number of transfers is known before any starts.
    for (final folder in DocFolder.values) {
      final here = {for (final e in await local.list(folder)) e.name: e.size};
      final there = {for (final e in await remote.list(folder)) e.name: e.size};
      for (final MapEntry(key: name, value: size) in here.entries) {
        final other = there[name];
        if (other == null) { uploads.add((folder, name)); }
        else if (other == size) { report.unchanged++; }
        else { report.conflicts.add(SyncConflict(folder, name, size, other)); }
      }
      for (final name in there.keys) { if (!here.containsKey(name)) downloads.add((folder, name)); }
    }
    final total = uploads.length + downloads.length;
    var done = 0;
    void step(String name) => onProgress?.call(done, total, name);
    for (final (folder, name) in uploads) {
      step(name);
      try {
        final path = await local.filePath(folder, name);
        path != null ? await remote.copyFile(folder, name, path) : await remote.write(folder, name, await local.read(folder, name));
        report.uploaded++;
      } catch (e) { report.errors.add('${folder.path}/$name: $e'); }
      done++;
    }
    for (final (folder, name) in downloads) {
      step(name);
      try {
        await local.write(folder, name, await remote.read(folder, name));
        report.downloaded++;
      } catch (e) { report.errors.add('${folder.path}/$name: $e'); }
      done++;
    }
    // Empty folders (the others came with their files): created on the side that lacks them.
    for (final folder in DocFolder.values) {
      try {
        final here = await local.folders(folder), there = await remote.folders(folder);
        for (final (from, to, store) in [(here, there, remote), (there, here, local)]) {
          for (final path in from.difference(to)) {
            if (!from.any((f) => f.startsWith('$path/'))) await store.createFolder(folder, path); // the deepest create the rest
          }
        }
      } catch (e) { report.errors.add('${folder.path}: $e'); }
    }
    onProgress?.call(done, total, '');
    return report;
  }
}
