import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../l10n/l10n.dart';
import '../models/entities.dart';
import 'recording_texts.dart';
import 'sources/remote_sources.dart' show SharedSourceInfo;
import '../version.dart';

class Api {
  final Dio dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 15), receiveTimeout: const Duration(minutes: 3)));
  final FlutterSecureStorage secure = const FlutterSecureStorage();
  String baseUrl = '';
  String? token;
  AppUser? user;

  String rememberedEmail = '';
  bool rememberName = false, keepLoggedIn = false;
  /// Groups fetched while restoring a saved session, handed to the first MenuScreen.
  List<StudyGroup>? restoredGroups;
  /// Why a saved session could not be restored (shown on the login page).
  Object? restoreError;
  /// True when the saved session was restored without reaching the server (no connection):
  /// [user] is then the user last seen, and only what is saved on this device works.
  bool offline = false;
  static const _cachedUserKey = 'cached_user';

  Future<void> restore() async {
    final prefs = await SharedPreferences.getInstance();
    baseUrl = prefs.getString('server_url') ?? '';
    rememberName = prefs.getBool('remember_name') ?? false;
    keepLoggedIn = prefs.getBool('keep_logged_in') ?? false;
    rememberedEmail = rememberName ? prefs.getString('remembered_email') ?? '' : '';
    token = await secure.read(key: 'access_token');
    if (token == null) return;
    if (baseUrl.isEmpty || tokenExpired(token!)) { await _forgetToken(); return; }
    try {
      final results = await Future.wait([get('/api/me/groups'), get('/api/me')]);
      restoredGroups = [for (final e in results[0].data as List) StudyGroup.fromJson(Map<String, dynamic>.from(e as Map))];
      user = AppUser.fromJson(Map<String, dynamic>.from(results[1].data as Map));
      await _cacheUser(prefs);
    } catch (e) {
      user = null; restoredGroups = null;
      if (e is DioException && (e.response?.statusCode == 401 || e.response?.statusCode == 403)) { await _forgetToken(); return; }
      // No connection: carry on with the user last seen, so the chapters saved on this device can be used.
      final cached = prefs.getString(_cachedUserKey);
      if (e is DioException && e.response == null && cached != null) {
        try { user = AppUser.fromJson(Map<String, dynamic>.from(jsonDecode(cached) as Map)); offline = true; return; } catch (_) {}
      }
      token = null; restoreError = e;
    }
  }

  /// Remembers the signed-in user for an offline start (see [offline]); only with "keep me logged in".
  Future<void> _cacheUser(SharedPreferences prefs) async {
    final u = user;
    if (u == null || !keepLoggedIn) { await prefs.remove(_cachedUserKey); return; }
    await prefs.setString(_cachedUserKey, jsonEncode(u.toJson()));
  }

  Future<void> _forgetToken() async {
    token = null; user = null; offline = false;
    await secure.delete(key: 'access_token');
    await (await SharedPreferences.getInstance()).remove(_cachedUserKey);
  }

  /// True when the JWT's `exp` claim is in the past (or the token can't be read).
  static bool tokenExpired(String jwt) {
    try {
      final payload = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(jwt.split('.')[1])))) as Map;
      final exp = payload['exp'];
      if (exp is! num) return false;
      return DateTime.now().isAfter(DateTime.fromMillisecondsSinceEpoch((exp * 1000).toInt()));
    } catch (_) { return true; }
  }

  String url(String path) => '${baseUrl.replaceAll(RegExp(r'/+$'), '')}$path';
  /// An absolute URL as is; a relative one (e.g. `/static/x.png`) resolved against the server.
  String resolveUrl(String link) => Uri.parse('$baseUrl/').resolve(link).toString();
  Options authOptions({ResponseType? responseType}) => Options(
    headers: {'Authorization': 'Bearer $token'}, responseType: responseType);
  Future<Response<dynamic>> get(String path) => dio.get(url(path), options: authOptions());
  Future<Response<dynamic>> post(String path, {Object? data}) => dio.post(url(path), data: data, options: authOptions());
  Future<Response<dynamic>> patch(String path, Object data) => dio.patch(url(path), data: data, options: authOptions());
  Future<Response<dynamic>> put(String path, Object data) => dio.put(url(path), data: data, options: authOptions());
  Future<Response<dynamic>> delete(String path) => dio.delete(url(path), options: authOptions());

  Future<void> login(String server, String email, String password, {required bool rememberName, required bool keepLoggedIn}) async {
    baseUrl = server.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(baseUrl);
    if (uri == null || !uri.hasAuthority || (uri.scheme != 'https' && uri.scheme != 'http')) {
      throw FormatException(trNow('invalidServerUrl'));
    }
    final r = await dio.post(url('/api/auth/login'), data: {'email': email.trim(), 'password': password});
    final j = Map<String, dynamic>.from(r.data as Map);
    token = '${j['access_token']}';
    user = AppUser.fromJson(Map<String, dynamic>.from(j['user'] as Map));
    this.rememberName = rememberName; this.keepLoggedIn = keepLoggedIn;
    rememberedEmail = rememberName ? email.trim() : '';
    restoreError = null; offline = false;
    if (keepLoggedIn) { await secure.write(key: 'access_token', value: token); }
    else { await secure.delete(key: 'access_token'); }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('server_url', baseUrl);
    await prefs.setBool('remember_name', rememberName);
    await prefs.setBool('keep_logged_in', keepLoggedIn);
    if (rememberName) { await prefs.setString('remembered_email', rememberedEmail); }
    else { await prefs.remove('remembered_email'); }
    await _cacheUser(prefs);
  }

  Future<void> logout() async {
    restoredGroups = null;
    await _forgetToken();
  }

  /// Whether the user may see the Admin menu: system admins and admins of at least one group.
  bool hasAdminRights(List<StudyGroup> groups) => user?.systemAdmin == true || groups.any((g) => g.isAdmin);

  /// Whether to offer "Change to Pro plan": an ordinary user in a privilege-0 ("Basic") group.
  bool canChangeToPro(List<StudyGroup> groups) => user != null && user?.systemAdmin != true && groups.any((g) => g.isBasic);
  /// The web page where this user buys the Pro plan (the link carries a token for this user).
  Future<Uri> upgradeLink() async => Uri.parse('${Map<String, dynamic>.from((await post('/api/me/upgrade-link')).data as Map)['url']}');

  Future<List<StudyGroup>> groups() async => [for (final e in (await get('/api/me/groups')).data as List)
    StudyGroup.fromJson(Map<String, dynamic>.from(e as Map))];
  Future<PagedList<T>> _paged<T>(String path, Map<String, dynamic> query, T Function(Map<String, dynamic>) item) async {
    final r = await dio.get(url(path), options: authOptions(), queryParameters: query);
    return PagedList.fromJson(Map<String, dynamic>.from(r.data as Map), item);
  }
  /// Books the user may see whose name (in any language) contains [query], sorted by name in [language].
  Future<PagedList<Book>> books(String query, int page, int pageSize, String language) =>
    _paged('/api/books', {'q': query, 'page': page, 'page_size': pageSize, 'lang': language}, Book.fromJson);
  /// The book's sections the user may see, searched and sorted like [books].
  Future<PagedList<Section>> sections(String bookId, String query, int page, int pageSize, String language) =>
    _paged('/api/books/$bookId/sections', {'q': query, 'page': page, 'page_size': pageSize, 'lang': language}, Section.fromJson);
  Future<PagedList<Recording>> chapters(String sectionId, int page, int pageSize) =>
    _paged('/api/sections/$sectionId/chapters', {'page': page, 'page_size': pageSize}, Recording.fromJson);
  Future<Recording> chapter(String id) async => Recording.fromJson(Map<String, dynamic>.from((await get('/api/chapters/$id')).data as Map));
  Future<List<Recording>> recordings(String groupId) async => [for (final e in (await get('/api/groups/$groupId/recordings')).data as List)
    Recording.fromJson(Map<String, dynamic>.from(e as Map))];
  Future<Recording> recording(String id) async => Recording.fromJson(Map<String, dynamic>.from((await get('/api/recordings/$id')).data as Map));
  Future<List<Membership>> members(String groupId) async => [for (final e in (await get('/api/groups/$groupId/members')).data as List)
    Membership.fromJson(Map<String, dynamic>.from(e as Map))];
  Future<void> updateMember(String groupId, Membership member, String role, bool enabled, Map<String, dynamic> quota) async {
    await put('/api/groups/$groupId/members/${member.userId}', {'role': role, 'enabled': enabled, 'quota': quota});
  }
  /// Changes sentence [index] in [language]: its text, its timing in that language's audio, or both.
  Future<void> editSentence(String id, String language, int index, {String? text, int? start, int? end}) async {
    await patch('/api/recordings/$id/sentences/$language/$index', {if (text != null) 'text': text, if (start != null) 'start_ms': start, if (end != null) 'end_ms': end});
  }
  Future<void> deleteRecording(String id) async { await delete('/api/recordings/$id'); }
  Future<void> transcribe(String id, String language) async { await post('/api/recordings/$id/transcribe/$language'); }
  Future<AppUser> createUser(String email, String password) async {
    final response = await post('/api/admin/users', data: {'email': email, 'password': password});
    return AppUser.fromJson(Map<String, dynamic>.from(response.data as Map));
  }
  Future<List<SignupCandidate>> signupCandidates() async => [for (final e in (await get('/api/admin/candidates')).data as List)
    SignupCandidate.fromJson(Map<String, dynamic>.from(e as Map))];
  /// Creates the user from the candidate; with [groupId] also adds them to that group as [role].
  Future<AppUser> approveCandidate(String id, {String? groupId, String role = 'viewer'}) async {
    final response = await post('/api/admin/candidates/$id/approve', data: {'groupId': groupId, 'role': role});
    return AppUser.fromJson(Map<String, dynamic>.from(response.data as Map));
  }
  Future<void> rejectCandidate(String id) async { await post('/api/admin/candidates/$id/reject'); }
  /// The notifications for the logged-in user that are valid now and for this app version, most severe first.
  Future<List<AppNotification>> myNotifications() async {
    final r = await dio.get(url('/api/me/notifications'), options: authOptions(), queryParameters: {'version': appVersion});
    return [for (final e in r.data as List) AppNotification.fromJson(Map<String, dynamic>.from(e as Map))];
  }
  /// System admin: every notification, newest first.
  Future<List<AppNotification>> allNotifications() async => [for (final e in (await get('/api/admin/notifications')).data as List)
    AppNotification.fromJson(Map<String, dynamic>.from(e as Map))];
  /// System admin: [fields] as in POST /api/admin/notifications (null = not set).
  Future<void> createNotification(Map<String, dynamic> fields) async { await post('/api/admin/notifications', data: fields); }
  Future<void> deleteNotification(String id) async { await delete('/api/admin/notifications/$id'); }
  Future<void> createGroup(String name) async { await post('/api/admin/groups', data: {'name': name}); }
  Future<void> addMember(String groupId, String userId, String role) async { await put('/api/groups/$groupId/members/$userId', {'role': role, 'enabled': true, 'quota': <String, dynamic>{}}); }
  /// Whether the user may have a recording transcribed by AI in [groupId] now, and what is left.
  Future<AiAllowance> aiAllowance(String groupId) async =>
    AiAllowance.fromJson(Map<String, dynamic>.from((await get('/api/groups/$groupId/ai-allowance')).data as Map));
  /// How many recordings with their own texts the user may still share in [groupId] this month.
  Future<ShareAllowance> shareAllowance(String groupId) async =>
    ShareAllowance.fromJson(Map<String, dynamic>.from((await get('/api/groups/$groupId/share-allowance')).data as Map));
  /// Creates a recording in [groupId] from [media] (a file in one of the group's shared sources)
  /// spoken in [language], and returns its id: with [texts] those are its sentences (shared at
  /// once), else it is queued for AI transcription and translation into [translations]. [words]: the
  /// words audio of languages in the texts file, kept with the recording.
  Future<String> createRecording(String groupId, String name, String language, RecordingMedia media, RecordingTexts? texts,
      {List<String> translations = const [], Map<String, RecordingWords> words = const {}}) async {
    final r = await post('/api/groups/$groupId/recordings', data: {'name': name, 'language': language,
      if (texts == null && translations.isNotEmpty) 'translations': translations, ..._mediaFields(media, texts, words)});
    return '${(r.data as Map)['id']}';
  }
  /// Adds the audio in [language] to an existing recording, or replaces it (see [createRecording]).
  /// [words] are added to the recording's words audio (replacing those of the same languages).
  Future<void> setRecordingAudio(String recordingId, String language, RecordingMedia media, RecordingTexts? texts,
      {Map<String, RecordingWords> words = const {}}) async {
    await put('/api/recordings/$recordingId/audio/$language', _mediaFields(media, texts, words));
  }
  Map<String, dynamic> _mediaFields(RecordingMedia media, RecordingTexts? texts, [Map<String, RecordingWords> words = const {}]) => {
    'source_id': media.sourceId, 'source_key': media.sourceKey, 'media_kind': media.kind, 'mime_type': media.mimeType, 'file_name': media.name,
    if (media.size != null) 'size_bytes': media.size,
    'mode': texts == null ? 'ai' : 'manual', ...?texts?.toJson(),
    if (texts != null && words.isNotEmpty) 'words': {for (final e in words.entries) e.key: e.value.toJson()},
  };
  /// The shared sources of the user's groups (all of them for system admins).
  Future<List<SharedSourceInfo>> mySources() async => [for (final e in (await get('/api/me/sources')).data as List)
    SharedSourceInfo.fromJson(Map<String, dynamic>.from(e as Map))];
  /// System admin: every shared source, without its secret key (`has_secret` says whether one is saved).
  Future<List<Map<String, dynamic>>> adminSources() async => [for (final e in (await get('/api/admin/sources')).data as List)
    Map<String, dynamic>.from(e as Map)];
  /// System admin: creates a shared source, or with [id] changes it (an empty secret keeps the saved one).
  Future<void> saveSource(String? id, Map<String, dynamic> fields) async {
    id == null ? await post('/api/admin/sources', data: fields) : await put('/api/admin/sources/$id', fields);
  }
  Future<void> deleteSource(String id) async { await delete('/api/admin/sources/$id'); }
  /// System admin: null when the bucket can be reached with [fields] (with [id], a missing secret is the
  /// saved one), else why not.
  Future<String?> testSource(String? id, Map<String, dynamic> fields) async {
    final r = Map<String, dynamic>.from((await post('/api/admin/sources/test', data: {...fields, 'id': id})).data as Map);
    return r['ok'] == true ? null : '${r['error'] ?? '?'}';
  }
  String _audioUrl(Recording r, String language) => url('/api/${r.isChapter ? 'chapters' : 'recordings'}/${r.id}/audio/$language');
  /// The audio's own `url` (resolved against the server if relative), or null if it has none
  /// and is served from the server's storage.
  String? externalAudioUrl(Recording r, String language) {
    final link = r.audio[language]?.url;
    return link == null ? null : resolveUrl(link);
  }
  /// Downloads the audio to [path] and returns the response headers (used to learn the file type).
  /// From the audio's `url` when it has one (without the login token, which is only for this
  /// server), else from the server's audio endpoint.
  Future<Headers> downloadAudio(Recording r, String language, String path, void Function(double) onProgress) async {
    final external = externalAudioUrl(r, language);
    final response = await dio.download(external ?? _audioUrl(r, language), path, options: external == null ? authOptions() : null,
      onReceiveProgress: (received, total) { if (total > 0) onProgress(received / total); });
    return response.headers;
  }
  /// The audio's bytes and media type, fetched into memory: for web, where files can't be saved
  /// and the browser's audio element can't send the token.
  /// From the audio's `url` when it has one (without the token, like [downloadAudio]).
  Future<(Uint8List, String?)> audioBytes(Recording r, String language, void Function(double) onProgress) async {
    final external = externalAudioUrl(r, language);
    final response = await dio.get<List<int>>(external ?? _audioUrl(r, language),
      options: external == null ? authOptions(responseType: ResponseType.bytes) : Options(responseType: ResponseType.bytes),
      onReceiveProgress: (received, total) { if (total > 0) onProgress(received / total); });
    return (Uint8List.fromList(response.data!), response.headers.value('content-type')?.split(';').first.trim());
  }
  String _wordsUrl(Recording r, String language) => url('/api/recordings/${r.id}/words/$language');
  /// Downloads the words audio of [language] (see [RecordingWords]) to [path].
  Future<void> downloadWords(Recording r, String language, String path, void Function(double) onProgress) async {
    await dio.download(_wordsUrl(r, language), path, options: authOptions(),
      onReceiveProgress: (received, total) { if (total > 0) onProgress(received / total); });
  }
  /// The words audio of [language] and its media type, fetched into memory (for web).
  Future<(Uint8List, String?)> wordsBytes(Recording r, String language, void Function(double) onProgress) async {
    final response = await dio.get<List<int>>(_wordsUrl(r, language), options: authOptions(responseType: ResponseType.bytes),
      onReceiveProgress: (received, total) { if (total > 0) onProgress(received / total); });
    return (Uint8List.fromList(response.data!), response.headers.value('content-type')?.split(';').first.trim());
  }
}

String readableError(Object error) {
  if (error is DioException) {
    final data = error.response?.data;
    if (data is Map && data['detail'] != null) return '${data['detail']}';
    return trNow('networkError', {'error': error.message ?? error.type.name});
  }
  if (error is FormatException) return error.message;
  return error.toString();
}
