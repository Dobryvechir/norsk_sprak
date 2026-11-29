import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../api.dart';
import 'local_source.dart';
import 'remote_sources.dart';
import 's3_client.dart';
import 'source.dart';

export 'local_source.dart';
export 'remote_sources.dart';
export 's3_client.dart' show S3Settings;
export 'source.dart';

/// The sources the signed-in user can use: Local, their private sources (kept with their keys only on
/// this device, per user) and the shared sources of their groups (from the server).
class Sources extends ChangeNotifier {
  Sources._();
  static final instance = Sources._();
  static const _storage = FlutterSecureStorage();

  final local = LocalSource();
  List<S3Settings> privateSettings = const [];
  List<SharedSourceInfo> sharedInfo = const [];
  /// Why the shared sources could not be fetched last time (e.g. no connection), else null.
  Object? sharedError;
  String? _userId;

  String get _privateKey => 'private_sources_${_userId ?? ''}';

  /// Reads the private sources of the signed-in user and fetches the shared ones.
  Future<void> refresh(Api api) async {
    final userId = api.user?.id;
    if (userId != _userId) { _userId = userId; privateSettings = const []; sharedInfo = const []; }
    try {
      final stored = await _storage.read(key: _privateKey);
      privateSettings = stored == null ? const [] : [
        for (final e in jsonDecode(stored) as List) S3Settings.fromJson(Map<String, dynamic>.from(e as Map))];
    } catch (_) { privateSettings = const []; }
    try {
      sharedInfo = await api.mySources();
      sharedError = null;
    } catch (e) { sharedError = e; }
    _api = api;
    notifyListeners();
  }

  Api? _api;

  /// Local first, then the private sources, then the shared ones.
  List<FileSource> get all => [local, ...private, ...shared];
  List<PrivateSource> get private => [for (final s in privateSettings) PrivateSource(s)];
  List<SharedSource> get shared => _api == null ? const [] : [for (final s in sharedInfo) SharedSource(_api!, s)];

  FileSource? byId(String? id) => id == null ? null : all.where((s) => s.id == id).firstOrNull;

  /// The shared sources of group [groupId].
  List<SharedSource> sharedFor(String groupId) => [for (final s in shared) if (s.shared.hasGroup(groupId)) s];

  Future<void> _savePrivate() async {
    await _storage.write(key: _privateKey, value: jsonEncode([for (final s in privateSettings) s.toJson()]));
    notifyListeners();
  }

  /// Adds [settings], or replaces the private source with its id.
  Future<void> putPrivate(S3Settings settings) async {
    final i = privateSettings.indexWhere((s) => s.id == settings.id);
    privateSettings = [...privateSettings];
    i < 0 ? privateSettings.add(settings) : privateSettings[i] = settings;
    await _savePrivate();
  }

  Future<void> removePrivate(String id) async {
    privateSettings = [for (final s in privateSettings) if (s.id != id) s];
    await _savePrivate();
  }

  /// The source last chosen in [area] ("media" or "documents"), else Local.
  Future<FileSource> lastUsed(String area) async {
    final prefs = await SharedPreferences.getInstance();
    return byId(prefs.getString('last_source_${area}_${_userId ?? ''}')) ?? local;
  }

  Future<void> setLastUsed(String area, FileSource source) async =>
    (await SharedPreferences.getInstance()).setString('last_source_${area}_${_userId ?? ''}', source.id);

  /// On logout: nothing of this user stays in memory (their private sources stay saved for them).
  void clear() { _userId = null; _api = null; privateSettings = const []; sharedInfo = const []; notifyListeners(); }
}
