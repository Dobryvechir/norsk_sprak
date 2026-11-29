import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';
import 'package:web/web.dart' as web;

// Two databases, each with one object store "files" whose values are Blobs (with their media type):
//   "norsk_documents"  key "<folder>/<name>"   Documents kept on this device
//   "norsk_files"      key: the file's key      the Local source's other files (Media), e.g. "media/audio/x.m4a"

class _Db {
  _Db(this.name);
  final String name;
  static const _files = 'files';
  Future<web.IDBDatabase>? _db;

  /// The open database; a failed open is tried again on the next call.
  Future<web.IDBDatabase> _open() => _db ??= _connect().catchError((Object e) { _db = null; throw e; });

  Future<web.IDBDatabase> _connect() {
    final done = Completer<web.IDBDatabase>();
    final request = web.window.indexedDB.open(name, 1);
    request.onupgradeneeded = ((web.Event _) {
      final db = request.result as web.IDBDatabase;
      if (!db.objectStoreNames.contains(_files)) db.createObjectStore(_files);
    }).toJS;
    request.onsuccess = ((web.Event _) => done.complete(request.result as web.IDBDatabase)).toJS;
    request.onerror = ((web.Event _) => done.completeError(_error(request.error, 'Could not open the storage'))).toJS;
    request.onblocked = ((web.Event _) => done.completeError(StateError('The storage is in use by another tab'))).toJS;
    return done.future;
  }

  static Object _error(web.DOMException? e, String fallback) => StateError(e == null ? fallback : '${e.name}: ${e.message}');

  static Future<JSAny?> _result(web.IDBRequest request) {
    final done = Completer<JSAny?>();
    request.onsuccess = ((web.Event _) => done.complete(request.result)).toJS;
    request.onerror = ((web.Event _) => done.completeError(_error(request.error, 'Storage request failed'))).toJS;
    return done.future;
  }

  Future<web.IDBObjectStore> _reader() async => (await _open()).transaction(_files.toJS, 'readonly').objectStore(_files);

  /// Runs [work] in a read-write transaction and waits until it is committed.
  Future<void> _write(void Function(web.IDBObjectStore store) work) async {
    final tx = (await _open()).transaction(_files.toJS, 'readwrite');
    final done = Completer<void>();
    tx.oncomplete = ((web.Event _) => done.complete()).toJS;
    tx.onerror = ((web.Event _) { if (!done.isCompleted) done.completeError(_error(tx.error, 'Could not save the file')); }).toJS;
    tx.onabort = ((web.Event _) { if (!done.isCompleted) done.completeError(_error(tx.error, 'Saving the file was aborted (is the storage full?)')); }).toJS;
    work(tx.objectStore(_files));
    return done.future;
  }

  /// (key, size, media type) of every file whose key starts with [prefix].
  Future<List<(String, int, String)>> list(String prefix) async {
    final range = web.IDBKeyRange.bound(prefix.toJS, '$prefix￿'.toJS);
    final store = await _reader();
    // Both requests belong to the same transaction, so they see the same files in the same (key) order.
    final keysRequest = store.getAllKeys(range), valuesRequest = store.getAll(range);
    final keys = (await _result(keysRequest) as JSArray<JSString>).toDart;
    final values = (await _result(valuesRequest) as JSArray<web.Blob>).toDart;
    return [for (var i = 0; i < keys.length; i++) (keys[i].toDart, values[i].size, values[i].type)];
  }

  Future<web.Blob?> blob(String key) async => await _result((await _reader()).get(key.toJS)) as web.Blob?;

  Future<bool> has(String key) async => (await _result((await _reader()).count(key.toJS)) as JSNumber).toDartInt > 0;

  Future<Uint8List?> read(String key) async {
    final b = await blob(key);
    return b == null ? null : (await b.arrayBuffer().toDart).toDart.asUint8List();
  }

  Future<void> write(String key, Uint8List bytes, String type) async {
    final blob = web.Blob(<JSAny>[bytes.toJS].toJS, web.BlobPropertyBag(type: type));
    await _write((s) => s.put(blob, key.toJS));
    // Ask the browser not to delete the files when space runs low (it may say no).
    try {
      final storage = web.window.navigator.storage;
      if (!(await storage.persisted().toDart).toDart) await storage.persist().toDart;
    } catch (_) {}
  }

  Future<void> delete(String key) => _write((s) => s.delete(key.toJS));
}

final _documents = _Db('norsk_documents'), _localFiles = _Db('norsk_files');

/// The names and sizes of every document in [folder].
Future<List<(String, int)>> listDocuments(String folder) async =>
  [for (final (key, size, _) in await _documents.list('$folder/')) (key.substring(folder.length + 1), size)];
Future<bool> hasDocument(String folder, String name) => _documents.has('$folder/$name');
Future<Uint8List?> readDocument(String folder, String name) => _documents.read('$folder/$name');
Future<void> writeDocument(String folder, String name, Uint8List bytes, String type) => _documents.write('$folder/$name', bytes, type);
Future<void> deleteDocument(String folder, String name) => _documents.delete('$folder/$name');

/// (key, size, media type) of the Local source's files whose key starts with [prefix].
Future<List<(String, int, String)>> listLocalFiles(String prefix) => _localFiles.list(prefix);
Future<(int, String)?> localFileInfo(String key) async {
  final b = await _localFiles.blob(key);
  return b == null ? null : (b.size, b.type);
}
Future<Uint8List?> readLocalFile(String key) => _localFiles.read(key);
Future<void> writeLocalFile(String key, Uint8List bytes, String type) => _localFiles.write(key, bytes, type);
Future<void> deleteLocalFile(String key) => _localFiles.delete(key);
