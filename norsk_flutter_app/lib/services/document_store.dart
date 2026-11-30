import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'document_web.dart' as browser;
import 'folders.dart';
import 'sources/source.dart';

/// The three kinds of documents, each kept in `document/<folder>`: permanently on this device, and in
/// the same folder of any other source (see [SourceDocumentStore]), which can be synchronized with it.
enum DocFolder {
  pictures('pictures', ['.png', '.jpg', '.jpeg', '.gif'], Icons.image),
  pdf('pdf', ['.pdf'], Icons.picture_as_pdf),
  sheets('sheets', ['.xlsx'], Icons.table_chart);

  const DocFolder(this.folder, this.extensions, this.icon);
  final String folder;
  /// Lower case, with the dot.
  final List<String> extensions;
  final IconData icon;

  /// `document/<folder>`: the same path on this device and in every source.
  String get path => 'document/$folder';

  bool accepts(String fileName) => extensions.contains(p.extension(fileName).toLowerCase());

  /// The folder for [fileName] by its extension, or null when it is not a supported document.
  static DocFolder? forFile(String fileName) {
    for (final f in values) { if (f.accepts(fileName)) return f; }
    return null;
  }

  /// Every supported extension, without the dot (for a file picker).
  static List<String> get allExtensions => [for (final f in values) for (final e in f.extensions) e.substring(1)];
}

/// The media type of a document named [fileName].
String documentMimeType(String fileName) => switch (p.extension(fileName).toLowerCase()) {
  '.png' => 'image/png', '.jpg' || '.jpeg' => 'image/jpeg', '.gif' => 'image/gif',
  '.pdf' => 'application/pdf',
  '.xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  _ => 'application/octet-stream',
};


/// A saved document. [name] is its path inside its kind's folder: its folder (see folders.dart) and
/// its file name, e.g. `Lessons/Week 1.pdf`.
class DocEntry {
  final String name;
  final int size;
  const DocEntry(this.name, this.size);
  /// The file name, without its folder.
  String get fileName => baseName(name);
  /// Its folder (`''` for the root).
  String get folder => parentFolder(name);
}

/// Whether [name] can be a document's file name: not empty, no path separators, not hidden.
bool validDocumentName(String name) =>
  name.trim().isNotEmpty && !name.contains('/') && !name.contains(r'\') && !name.startsWith('.');

/// "1.5 MB", "820 KB", "12 B".
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024; var i = 0;
  while (value >= 1024 && i < units.length - 1) { value /= 1024; i++; }
  return '${value.toStringAsFixed(value < 10 ? 1 : 0)} ${units[i]}';
}

/// Where documents are kept. [instance] is this device: files in `<app documents>/document/<folder>`,
/// or on web the browser's IndexedDB (see document_web.dart); [SourceDocumentStore] is another source.
/// Only names with the folder's extensions count as documents (so half-written `.partial` files don't).
/// A document's name is its path inside its kind's folder, so documents can be kept in folders, to any
/// depth; an empty folder is kept as a real folder on this device, else by its marker file (folders.dart).
abstract class DocumentStore {
  static DocumentStore instance = kIsWeb ? _WebDocumentStore() : FileDocumentStore();

  /// The documents of [source]: this device's own store for Local.
  static DocumentStore of(FileSource source) => source.isLocal ? instance : SourceDocumentStore(source);

  /// Whether document [name] of [folder] has a key short enough for every source.
  static bool fits(DocFolder folder, String name) => keyFits('${folder.path}/$name');

  /// Every document in [folder] and its subfolders, sorted by name (case-insensitive).
  Future<List<DocEntry>> list(DocFolder folder);
  /// Every subfolder of [folder], at any depth (paths such as `Lessons/Week 1`).
  Future<Set<String>> folders(DocFolder folder);
  /// Creates the empty subfolder [path] of [folder] (and those above it).
  Future<void> createFolder(DocFolder folder, String path);
  /// Deletes the empty subfolder [path] of [folder].
  Future<void> deleteFolder(DocFolder folder, String path);
  Future<bool> exists(DocFolder folder, String name);
  Future<Uint8List> read(DocFolder folder, String name);
  /// The file of a document (it need not exist yet); null where documents are not files (web).
  Future<String?> filePath(DocFolder folder, String name);
  /// Saves [bytes] as [name], replacing a document of that name.
  Future<void> write(DocFolder folder, String name, Uint8List bytes);
  /// Saves a copy of the file at [sourcePath] as [name] (not on web), replacing a document of that name.
  Future<void> copyFile(DocFolder folder, String name, String sourcePath);
  /// Moves the file at [sourcePath] (not on web) to be the document [name], replacing one of that name.
  Future<void> moveFile(DocFolder folder, String name, String sourcePath);
  Future<void> delete(DocFolder folder, String name);

  static List<DocEntry> sorted(List<DocEntry> entries) =>
    entries..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  /// Whether [name] (a path) is a document of [folder]: valid parts and one of its extensions.
  static bool isDocument(DocFolder folder, String name) => validPath(name) && folder.accepts(name);
}

/// Documents as files in `<root>/document/<folder>`; [root] defaults to the app's documents folder.
/// Folders are real folders there.
class FileDocumentStore extends DocumentStore {
  FileDocumentStore({this.root});
  final String? root;

  Future<Directory> _dir(DocFolder folder) async {
    final base = root ?? (await getApplicationDocumentsDirectory()).path;
    final dir = Directory(p.joinAll([base, 'document', folder.folder]));
    await dir.create(recursive: true);
    return dir;
  }

  /// [path] (with `/`) inside [dir].
  static String _inside(Directory dir, String path) => p.joinAll([dir.path, ...path.split('/')]);

  /// [entity]'s path relative to [dir], with `/`.
  static String _relative(Directory dir, FileSystemEntity entity) => p.split(p.relative(entity.path, from: dir.path)).join('/');

  @override Future<String> filePath(DocFolder folder, String name) async => _inside(await _dir(folder), name);

  @override Future<List<DocEntry>> list(DocFolder folder) async {
    final dir = await _dir(folder);
    final result = <DocEntry>[];
    await for (final e in dir.list(recursive: true)) {
      if (e is! File) continue;
      final name = _relative(dir, e);
      if (DocumentStore.isDocument(folder, name)) {
        try { result.add(DocEntry(name, await e.length())); } catch (_) {}
      }
    }
    return DocumentStore.sorted(result);
  }

  @override Future<Set<String>> folders(DocFolder folder) async {
    final dir = await _dir(folder);
    return {
      await for (final e in dir.list(recursive: true))
        if (e is Directory && validPath(_relative(dir, e))) _relative(dir, e)};
  }

  @override Future<void> createFolder(DocFolder folder, String path) async =>
    Directory(_inside(await _dir(folder), path)).create(recursive: true);

  @override Future<void> deleteFolder(DocFolder folder, String path) async {
    final dir = Directory(_inside(await _dir(folder), path));
    if (await dir.exists()) await dir.delete(); // fails unless it is empty
  }

  @override Future<bool> exists(DocFolder folder, String name) async => File(await filePath(folder, name)).exists();

  @override Future<Uint8List> read(DocFolder folder, String name) async => File(await filePath(folder, name)).readAsBytes();

  /// Writes through a `.partial` file, so a broken write never leaves half a document.
  Future<void> _replace(String target, Future<void> Function(File partial) fill) async {
    await File(target).parent.create(recursive: true);
    final partial = File('$target.partial');
    try { await fill(partial); await partial.rename(target); }
    catch (_) { try { await partial.delete(); } catch (_) {} rethrow; }
  }

  @override Future<void> write(DocFolder folder, String name, Uint8List bytes) async =>
    _replace(await filePath(folder, name), (f) => f.writeAsBytes(bytes, flush: true));

  @override Future<void> copyFile(DocFolder folder, String name, String sourcePath) async =>
    _replace(await filePath(folder, name), (f) => File(sourcePath).copy(f.path));

  @override Future<void> moveFile(DocFolder folder, String name, String sourcePath) async {
    final target = await filePath(folder, name);
    try { await File(target).parent.create(recursive: true); await File(sourcePath).rename(target); }
    catch (_) { await copyFile(folder, name, sourcePath); try { await File(sourcePath).delete(); } catch (_) {} } // another drive
  }

  @override Future<void> delete(DocFolder folder, String name) async {
    final f = File(await filePath(folder, name));
    if (await f.exists()) await f.delete();
  }
}

class _WebDocumentStore extends DocumentStore {
  @override Future<List<DocEntry>> list(DocFolder folder) async => DocumentStore.sorted([
    for (final (name, size) in await browser.listDocuments(folder.folder)) if (DocumentStore.isDocument(folder, name)) DocEntry(name, size)]);
  @override Future<Set<String>> folders(DocFolder folder) async =>
    foldersOf([for (final (name, _) in await browser.listDocuments(folder.folder)) name]);
  @override Future<void> createFolder(DocFolder folder, String path) =>
    browser.writeDocument(folder.folder, '$path/$folderMarker', Uint8List(0), 'application/octet-stream');
  @override Future<void> deleteFolder(DocFolder folder, String path) => browser.deleteDocument(folder.folder, '$path/$folderMarker');
  @override Future<bool> exists(DocFolder folder, String name) => browser.hasDocument(folder.folder, name);
  @override Future<Uint8List> read(DocFolder folder, String name) async =>
    await browser.readDocument(folder.folder, name) ?? (throw StateError('"$name" is not on this device'));
  @override Future<String?> filePath(DocFolder folder, String name) async => null;
  @override Future<void> write(DocFolder folder, String name, Uint8List bytes) =>
    browser.writeDocument(folder.folder, name, bytes, documentMimeType(name));
  @override Future<void> copyFile(DocFolder folder, String name, String sourcePath) =>
    throw UnsupportedError('No files on web');
  @override Future<void> moveFile(DocFolder folder, String name, String sourcePath) =>
    throw UnsupportedError('No files on web');
  @override Future<void> delete(DocFolder folder, String name) => browser.deleteDocument(folder.folder, name);
}

/// The documents in a private or shared source: the files `document/<folder>/<name>` there. They are
/// not files on this device ([filePath] is null), so they are read and written as bytes, or sent from a file.
class SourceDocumentStore extends DocumentStore {
  SourceDocumentStore(this.source);
  final FileSource source;

  static String _key(DocFolder folder, String name) => '${folder.path}/$name';

  /// The paths of every file in [folder], relative to it (markers included).
  Future<List<(String, int)>> _all(DocFolder folder) async {
    final prefix = '${folder.path}/';
    return [for (final f in await source.list(prefix)) (f.key.substring(prefix.length), f.size ?? 0)];
  }

  @override Future<List<DocEntry>> list(DocFolder folder) async => DocumentStore.sorted([
    for (final (name, size) in await _all(folder)) if (DocumentStore.isDocument(folder, name)) DocEntry(name, size)]);
  @override Future<Set<String>> folders(DocFolder folder) async => foldersOf([for (final (name, _) in await _all(folder)) name]);
  @override Future<void> createFolder(DocFolder folder, String path) =>
    source.writeBytes(_key(folder, '$path/$folderMarker'), Uint8List(0), 'application/octet-stream');
  @override Future<void> deleteFolder(DocFolder folder, String path) => source.delete(_key(folder, '$path/$folderMarker'));
  @override Future<bool> exists(DocFolder folder, String name) => source.exists(_key(folder, name));
  @override Future<Uint8List> read(DocFolder folder, String name) => source.read(_key(folder, name));
  @override Future<String?> filePath(DocFolder folder, String name) async => null;
  @override Future<void> write(DocFolder folder, String name, Uint8List bytes) =>
    source.writeBytes(_key(folder, name), bytes, documentMimeType(name));
  @override Future<void> copyFile(DocFolder folder, String name, String sourcePath) =>
    source.writeFile(_key(folder, name), sourcePath, documentMimeType(name));
  @override Future<void> moveFile(DocFolder folder, String name, String sourcePath) async {
    await copyFile(folder, name, sourcePath);
    try { await File(sourcePath).delete(); } catch (_) {}
  }
  @override Future<void> delete(DocFolder folder, String name) => source.delete(_key(folder, name));
}
