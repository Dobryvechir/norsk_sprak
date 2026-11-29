import 'dart:io' show File;
import 'dart:typed_data';
import 'package:dio/dio.dart';
import '../api.dart';
import 's3_client.dart';
import 'source.dart';

/// The user's own bucket, used straight from this device (never through our server).
class PrivateSource extends FileSource {
  PrivateSource(this.settings, {S3Client? client}) : client = client ?? S3Client(settings);
  final S3Settings settings;
  final S3Client client;

  @override String get id => 'private:${settings.id}';
  @override String get name => settings.name;
  @override SourceType get type => SourceType.private;

  @override Future<List<SourceFile>> list(String prefix) => client.list(prefix);
  @override Future<SourceFile?> info(String key) => client.head(key);
  @override Future<Uint8List> read(String key, {ProgressCallback? onProgress}) => client.get(key, onProgress: onProgress);
  @override Future<void> download(String key, String path, {ProgressCallback? onProgress}) => client.download(key, path, onProgress: onProgress);
  @override Future<void> writeBytes(String key, Uint8List bytes, String mimeType, {ProgressCallback? onProgress}) =>
    client.put(key, bytes, bytes.length, mimeType, onProgress: onProgress);
  @override Future<void> writeFile(String key, String path, String mimeType, {ProgressCallback? onProgress}) =>
    client.putFile(key, path, mimeType, onProgress: onProgress);
  @override Future<void> delete(String key) => client.delete(key);
}

/// A shared source as the server describes it to a member: its name and those of its groups the user is in.
class SharedSourceInfo {
  final String id, name;
  /// (id, name) of each group.
  final List<(String, String)> groups;
  const SharedSourceInfo(this.id, this.name, this.groups);
  factory SharedSourceInfo.fromJson(Map<String, dynamic> j) => SharedSourceInfo('${j['id']}', '${j['name']}',
    [for (final g in (j['groups'] as List?) ?? const []) ('${(g as Map)['id']}', '${g['name']}')]);
  bool hasGroup(String groupId) => groups.any((g) => g.$1 == groupId);
}

/// A bucket set up by a system admin for groups. Its keys stay on our server, which passes every file
/// through (see the server's routes/sources.py).
class SharedSource extends FileSource {
  SharedSource(this.api, this.shared);
  final Api api;
  /// The server's id, name and groups of this source.
  final SharedSourceInfo shared;

  @override String get id => 'shared:${shared.id}';
  @override String get name => shared.name;
  @override SourceType get type => SourceType.shared;

  String get _base => api.url('/api/sources/${Uri.encodeComponent(shared.id)}');

  Future<T> _run<T>(Future<T> Function() call) async {
    try { return await call(); }
    on DioException catch (e) { throw SourceException(readableError(e)); }
  }

  @override Future<List<SourceFile>> list(String prefix) => _run(() async {
    final result = <SourceFile>[];
    String? token;
    do {
      final r = await api.dio.get<Map<String, dynamic>>('$_base/files', options: api.authOptions(),
        queryParameters: {'prefix': prefix, if (token != null) 'token': token});
      final data = r.data!;
      result.addAll([for (final i in data['items'] as List) SourceFile('${(i as Map)['key']}', size: (i['size'] as num?)?.toInt())]);
      token = data['next_token'] as String?;
    } while (token != null);
    return result;
  });

  @override Future<SourceFile?> info(String key) => _run(() async {
    final r = await api.dio.get<Map<String, dynamic>>('$_base/file/info', queryParameters: {'key': key},
      options: api.authOptions().copyWith(validateStatus: (s) => s != null && (s < 300 || s == 404)));
    if (r.statusCode == 404) return null;
    final j = r.data!;
    return SourceFile(key, size: (j['size'] as num?)?.toInt(), mimeType: j['mime_type'] as String?);
  });

  @override Future<Uint8List> read(String key, {ProgressCallback? onProgress}) => _run(() async {
    final r = await api.dio.get<List<int>>('$_base/file', queryParameters: {'key': key}, onReceiveProgress: onProgress,
      options: api.authOptions(responseType: ResponseType.bytes));
    final data = r.data!;
    return data is Uint8List ? data : Uint8List.fromList(data);
  });

  @override Future<void> download(String key, String path, {ProgressCallback? onProgress}) => _run(() async {
    await api.dio.download('$_base/file', path, queryParameters: {'key': key}, onReceiveProgress: onProgress, options: api.authOptions());
  });

  Future<void> _put(String key, Object data, int length, String mimeType, ProgressCallback? onProgress) => _run(() async {
    await api.dio.put<void>('$_base/file', data: data, queryParameters: {'key': key, 'overwrite': 'true'}, onSendProgress: onProgress,
      options: api.authOptions().copyWith(sendTimeout: const Duration(hours: 1),
        headers: {...api.authOptions().headers!, Headers.contentTypeHeader: mimeType, Headers.contentLengthHeader: length}));
  });

  @override Future<void> writeBytes(String key, Uint8List bytes, String mimeType, {ProgressCallback? onProgress}) =>
    _put(key, bytes, bytes.length, mimeType, onProgress);

  @override Future<void> writeFile(String key, String path, String mimeType, {ProgressCallback? onProgress}) async {
    final file = File(path);
    await _put(key, file.openRead(), await file.length(), mimeType, onProgress);
  }

  @override Future<void> delete(String key) => _run(() async {
    await api.dio.delete<void>('$_base/file', queryParameters: {'key': key}, options: api.authOptions());
  });
}
