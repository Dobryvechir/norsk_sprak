import 'dart:convert';

/// Folders inside Media and Documents. A file's name there is a path: `Trips/2024/Bergen.jpg` is the file
/// `Bergen.jpg` in the folder `Trips/2024`; the root folder is `''`. A folder exists while it holds
/// anything, and also when it was created empty: then it holds only the marker file [folderMarker]
/// (sources have no real folders, so the marker keeps its name).

/// The file that keeps a folder: `<folder>/.folder`. Names starting with a dot are never the user's.
const folderMarker = '.folder';

/// The longest key a source accepts, in UTF-8 bytes (S3, and our server).
const maxKeyBytes = 1024;

/// Whether [key] is short enough for every source.
bool keyFits(String key) => utf8.encode(key).length <= maxKeyBytes;

/// The folder of [path] (`''` for one in the root).
String parentFolder(String path) {
  final i = path.lastIndexOf('/');
  return i < 0 ? '' : path.substring(0, i);
}

/// The last part of [path].
String baseName(String path) => path.substring(path.lastIndexOf('/') + 1);

/// [name] inside [folder].
String joinPath(String folder, String name) => folder.isEmpty ? name : '$folder/$name';

/// Whether [name] can be one part of a path: not empty, no separators, not hidden, no surrounding spaces.
bool validPathPart(String name) =>
  name.isNotEmpty && name.trim() == name && !name.contains('/') && !name.contains(r'\') && !name.startsWith('.');

/// Whether every part of [path] is a valid name.
bool validPath(String path) => path.split('/').every(validPathPart);

/// The marker key of [folder] inside the area [prefix] (which ends with `/`).
String folderMarkerKey(String prefix, String folder) => '$prefix$folder/$folderMarker';

/// Every folder in an area whose files have the [paths] (relative to the area, markers included):
/// the folders of the files, those kept by a marker, and all the folders above them.
Set<String> foldersOf(Iterable<String> paths) {
  final result = <String>{};
  for (final path in paths) {
    if (!validPath(baseName(path) == folderMarker ? parentFolder(path) : path)) continue;
    for (var f = parentFolder(path); f.isNotEmpty && result.add(f); f = parentFolder(f)) {}
  }
  return result;
}

/// The names of the folders directly inside [folder], sorted (case-insensitive).
List<String> subfoldersOf(Set<String> folders, String folder) =>
  [for (final f in folders) if (f.isNotEmpty && parentFolder(f) == folder) baseName(f)]
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

/// Whether [folder] holds no files and no folders.
bool folderEmpty(String folder, Set<String> folders, Iterable<String> filePaths) =>
  !folders.any((f) => parentFolder(f) == folder && f != folder) && !filePaths.any((p) => p.startsWith('$folder/'));
