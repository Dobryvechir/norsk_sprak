import 'dart:typed_data';

Never _unsupported() => throw UnsupportedError('Only available in the web app');

Future<List<(String, int)>> listDocuments(String folder) async => _unsupported();
Future<bool> hasDocument(String folder, String name) async => _unsupported();
Future<Uint8List?> readDocument(String folder, String name) async => _unsupported();
Future<void> writeDocument(String folder, String name, Uint8List bytes, String type) async => _unsupported();
Future<void> deleteDocument(String folder, String name) async => _unsupported();

Future<List<(String, int, String)>> listLocalFiles(String prefix) async => _unsupported();
Future<(int, String)?> localFileInfo(String key) async => _unsupported();
Future<Uint8List?> readLocalFile(String key) async => _unsupported();
Future<void> writeLocalFile(String key, Uint8List bytes, String type) async => _unsupported();
Future<void> deleteLocalFile(String key) async => _unsupported();
