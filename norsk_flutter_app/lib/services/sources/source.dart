import 'dart:typed_data';
import 'package:dio/dio.dart' show ProgressCallback;

export 'package:dio/dio.dart' show ProgressCallback;

/// Where Media, Documents and Records keep their files:
/// - [local]: this device;
/// - [private]: the user's own S3-compatible bucket, used straight from the app (see S3Client);
/// - [shared]: a bucket a system admin set up for groups, used through our server, which keeps its keys.
enum SourceType { local, private, shared }

/// A file in a source. [key] is its whole path there, e.g. `media/audio/Lesson 1.m4a`.
class SourceFile {
  final String key;
  /// In bytes, when known.
  final int? size;
  /// When the source says it (lists don't).
  final String? mimeType;
  const SourceFile(this.key, {this.size, this.mimeType});
  /// The last part of [key].
  String get name => key.substring(key.lastIndexOf('/') + 1);
}

/// A failure in a source, with a message for the user.
class SourceException implements Exception {
  final String message;
  const SourceException(this.message);
  @override String toString() => message;
}

/// A place to keep files: every source has the same operations, so Media, Documents and Records work
/// alike on each of them. Keys use `/` between folders; a missing folder is simply empty.
abstract class FileSource {
  /// Unique among the user's sources: `local`, `private:<id>` or `shared:<id>`.
  String get id;
  String get name;
  SourceType get type;
  bool get isLocal => type == SourceType.local;

  /// Every file whose key starts with [prefix] (e.g. `media/audio/`), sorted by key.
  Future<List<SourceFile>> list(String prefix);

  /// The file [key] with its size (and type, when known), or null when there is none.
  Future<SourceFile?> info(String key);

  Future<bool> exists(String key) async => await info(key) != null;

  Future<Uint8List> read(String key, {ProgressCallback? onProgress});

  /// Saves the file [key] into the file at [path] (not on web).
  Future<void> download(String key, String path, {ProgressCallback? onProgress});

  /// Stores [bytes] as [key], replacing a file of that key.
  Future<void> writeBytes(String key, Uint8List bytes, String mimeType, {ProgressCallback? onProgress});

  /// Stores a copy of the file at [path] (not on web) as [key], replacing a file of that key.
  Future<void> writeFile(String key, String path, String mimeType, {ProgressCallback? onProgress});

  /// Deletes [key]; nothing happens when it is already gone.
  Future<void> delete(String key);
}
