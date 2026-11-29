import 'dart:convert';
import 'dart:io' show File;
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:xml/xml.dart';
import '../../l10n/l10n.dart';
import 'source.dart';

/// How to reach an S3-compatible bucket: the six settings of a source, plus its name.
class S3Settings {
  final String id, name, endpoint, accessKeyId, secretAccessKey, bucket, region;
  /// "path" (`<endpoint>/<bucket>/<key>`) or "virtual" (`<bucket>.<endpoint host>/<key>`).
  final String addressingStyle;
  const S3Settings({required this.id, required this.name, required this.endpoint, required this.accessKeyId,
    required this.secretAccessKey, required this.bucket, this.region = 'auto', this.addressingStyle = 'path'});

  factory S3Settings.fromJson(Map<String, dynamic> j) => S3Settings(id: '${j['id']}', name: '${j['name'] ?? ''}',
    endpoint: '${j['endpoint_url'] ?? ''}', accessKeyId: '${j['access_key_id'] ?? ''}',
    secretAccessKey: '${j['secret_access_key'] ?? ''}', bucket: '${j['bucket'] ?? ''}',
    region: '${j['region'] ?? 'auto'}', addressingStyle: j['addressing_style'] == 'virtual' ? 'virtual' : 'path');

  /// The same names as the server's shared sources use.
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'endpoint_url': endpoint, 'access_key_id': accessKeyId,
    'secret_access_key': secretAccessKey, 'bucket': bucket, 'region': region, 'addressing_style': addressingStyle};

  /// A new random id for a private source.
  static String newId() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }
}

/// One page of a bucket listing.
class S3Page {
  final List<SourceFile> files;
  final String? nextToken;
  const S3Page(this.files, this.nextToken);
}

/// A minimal S3 client (ListObjectsV2, HEAD, GET, PUT, DELETE) with AWS Signature Version 4, for
/// Cloudflare R2, Backblaze B2, AWS S3, MinIO and other S3-compatible services. The payload is sent as
/// UNSIGNED-PAYLOAD, so large files are streamed without hashing them first.
///
/// In the web app the browser calls the bucket itself: its CORS settings must allow this site's origin,
/// the methods GET, PUT, HEAD and DELETE and the headers `authorization`, `content-type`, `range`,
/// `x-amz-content-sha256` and `x-amz-date`.
class S3Client {
  S3Client(this.settings, {Dio? dio, DateTime Function()? now})
    : _dio = dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 20), receiveTimeout: const Duration(minutes: 10))),
      _now = now ?? DateTime.now;
  final S3Settings settings;
  final Dio _dio;
  final DateTime Function() _now;

  static const _unsigned = 'UNSIGNED-PAYLOAD';

  /// [text] percent-encoded as SigV4 wants: everything but `A-Z a-z 0-9 - . _ ~` (and `/` with [keepSlash]).
  static String encode(String text, {bool keepSlash = false}) {
    final out = StringBuffer();
    for (final byte in utf8.encode(text)) {
      final c = String.fromCharCode(byte);
      final unreserved = (byte >= 0x41 && byte <= 0x5a) || (byte >= 0x61 && byte <= 0x7a) || (byte >= 0x30 && byte <= 0x39)
        || c == '-' || c == '.' || c == '_' || c == '~' || (keepSlash && c == '/');
      out.write(unreserved ? c : '%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
    }
    return out.toString();
  }

  static String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  static List<int> _hmac(List<int> key, String data) => Hmac(sha256, key).convert(utf8.encode(data)).bytes;

  String get _region => settings.region.trim().isEmpty ? 'us-east-1' : settings.region.trim();

  /// The request's URL and signed headers. The URL is built here (not by [Uri]) so that it is encoded
  /// exactly as it is signed.
  (String, Map<String, String>) sign(String method, String key, {Map<String, String> query = const {}}) {
    final endpoint = Uri.parse(settings.endpoint.trim());
    final virtual = settings.addressingStyle == 'virtual';
    final host = virtual ? '${settings.bucket}.${endpoint.host}' : endpoint.host;
    final hostHeader = endpoint.hasPort && endpoint.port != (endpoint.scheme == 'https' ? 443 : 80) ? '$host:${endpoint.port}' : host;
    final base = endpoint.path.replaceAll(RegExp(r'/+$'), '');
    final path = '$base${virtual ? '' : '/${encode(settings.bucket)}'}/${encode(key, keepSlash: true)}';
    final canonicalQuery = (query.entries.map((e) => '${encode(e.key)}=${encode(e.value)}').toList()..sort()).join('&');

    final t = _now().toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    final date = '${t.year}${two(t.month)}${two(t.day)}';
    final amzDate = '${date}T${two(t.hour)}${two(t.minute)}${two(t.second)}Z';
    final scope = '$date/$_region/s3/aws4_request';
    const signedHeaders = 'host;x-amz-content-sha256;x-amz-date';
    final canonicalRequest = [method, path, canonicalQuery,
      'host:$hostHeader\nx-amz-content-sha256:$_unsigned\nx-amz-date:$amzDate\n', signedHeaders, _unsigned].join('\n');
    final stringToSign = ['AWS4-HMAC-SHA256', amzDate, scope, _hex(sha256.convert(utf8.encode(canonicalRequest)).bytes)].join('\n');
    var signingKey = _hmac(utf8.encode('AWS4${settings.secretAccessKey}'), date);
    for (final part in [_region, 's3', 'aws4_request']) { signingKey = _hmac(signingKey, part); }
    final signature = _hex(_hmac(signingKey, stringToSign));

    final url = '${endpoint.scheme}://$hostHeader$path${canonicalQuery.isEmpty ? '' : '?$canonicalQuery'}';
    // The browser and dart:io set Host from the URL themselves (browsers refuse to let it be set).
    return (url, {
      'x-amz-content-sha256': _unsigned,
      'x-amz-date': amzDate,
      'authorization': 'AWS4-HMAC-SHA256 Credential=${settings.accessKeyId}/$scope, SignedHeaders=$signedHeaders, Signature=$signature',
    });
  }

  Future<T> _run<T>(Future<T> Function() call) async {
    try { return await call(); }
    on DioException catch (e) { throw SourceException(_message(e)); }
  }

  static String _message(DioException e) {
    var data = e.response?.data;
    if (data is List<int>) { try { data = utf8.decode(data); } catch (_) {} }
    if (data is String && data.contains('<Error>')) {
      try {
        final error = XmlDocument.parse(data).findAllElements('Error').first;
        final code = error.getElement('Code')?.innerText ?? '';
        final message = error.getElement('Message')?.innerText ?? '';
        return trNow('sourceError', {'error': [code, message].where((s) => s.isNotEmpty).join(': ')});
      } catch (_) {}
    }
    final status = e.response?.statusCode;
    if (status != null) return trNow('sourceError', {'error': 'HTTP $status'});
    return trNow('networkError', {'error': e.message ?? e.type.name});
  }

  /// One page of up to [maxKeys] files whose key starts with [prefix].
  Future<S3Page> listPage(String prefix, {String? token, int maxKeys = 1000}) => _run(() async {
    final query = {'list-type': '2', 'prefix': prefix, 'max-keys': '$maxKeys', if (token != null) 'continuation-token': token};
    final (url, headers) = sign('GET', '', query: query);
    final r = await _dio.get<String>(url, options: Options(headers: headers, responseType: ResponseType.plain));
    final doc = XmlDocument.parse(r.data ?? '');
    final files = [
      for (final c in doc.findAllElements('Contents'))
        if (!(c.getElement('Key')?.innerText ?? '/').endsWith('/'))
          SourceFile(c.getElement('Key')!.innerText, size: int.tryParse(c.getElement('Size')?.innerText ?? '')),
    ];
    final truncated = doc.findAllElements('IsTruncated').firstOrNull?.innerText == 'true';
    return S3Page(files, truncated ? doc.findAllElements('NextContinuationToken').firstOrNull?.innerText : null);
  });

  /// Every file whose key starts with [prefix], sorted by key.
  Future<List<SourceFile>> list(String prefix) async {
    final result = <SourceFile>[];
    String? token;
    do {
      final page = await listPage(prefix, token: token);
      result.addAll(page.files);
      token = page.nextToken;
    } while (token != null);
    return result..sort((a, b) => a.key.compareTo(b.key));
  }

  Future<SourceFile?> head(String key) => _run(() async {
    final (url, headers) = sign('HEAD', key);
    final r = await _dio.head<void>(url, options: Options(headers: headers, validateStatus: (s) => s != null && (s < 300 || s == 404)));
    if (r.statusCode == 404) return null;
    return SourceFile(key, size: int.tryParse(r.headers.value('content-length') ?? ''), mimeType: r.headers.value('content-type'));
  });

  Future<Uint8List> get(String key, {ProgressCallback? onProgress}) => _run(() async {
    final (url, headers) = sign('GET', key);
    final r = await _dio.get<List<int>>(url, onReceiveProgress: onProgress, options: Options(headers: headers, responseType: ResponseType.bytes));
    final data = r.data!;
    return data is Uint8List ? data : Uint8List.fromList(data);
  });

  Future<void> download(String key, String path, {ProgressCallback? onProgress}) => _run(() async {
    final (url, headers) = sign('GET', key);
    await _dio.download(url, path, onReceiveProgress: onProgress, options: Options(headers: headers));
  });

  /// Stores [data] (bytes, or a function giving the file's content stream anew for each try) of [length] bytes.
  Future<void> put(String key, Object data, int length, String mimeType, {ProgressCallback? onProgress}) => _run(() async {
    final (url, headers) = sign('PUT', key);
    await _dio.put<void>(url, data: data is Stream<List<int>> Function() ? data() : data, onSendProgress: onProgress,
      options: Options(headers: {...headers, Headers.contentTypeHeader: mimeType, Headers.contentLengthHeader: length}));
  });

  Future<void> putFile(String key, String path, String mimeType, {ProgressCallback? onProgress}) async {
    final file = File(path);
    await put(key, () => file.openRead(), await file.length(), mimeType, onProgress: onProgress);
  }

  Future<void> delete(String key) => _run(() async {
    final (url, headers) = sign('DELETE', key);
    await _dio.delete<void>(url, options: Options(headers: headers, validateStatus: (s) => s != null && (s < 300 || s == 404)));
  });
}
