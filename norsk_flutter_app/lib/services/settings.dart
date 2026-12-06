import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../l10n/l10n.dart';

/// User preferences kept in local storage (SharedPreferences; localStorage on web).
class AppSettings extends ChangeNotifier {
  AppSettings._();
  static final instance = AppSettings._();

  String uiLanguage = defaultLanguage;
  String audioLanguage = 'nb';
  List<String> textLanguages = const ['nb'];
  /// The pause the players make after each part they repeat (a sentence, its words, its translation).
  Duration repeatPause = Duration.zero;
  /// The pauses that can be chosen, in milliseconds.
  static const repeatPauses = [0, 500, 1000, 1500, 2000, 3000, 4000, 5000, 10000];

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final pause = prefs.getInt('repeat_pause_ms');
    repeatPause = Duration(milliseconds: repeatPauses.contains(pause) ? pause! : 0);
    uiLanguage = _valid(prefs.getString('ui_language')) ?? defaultLanguage;
    audioLanguage = _valid(prefs.getString('audio_language')) ?? 'nb';
    final texts = (prefs.getStringList('text_languages') ?? const []).map(_valid).whereType<String>().toSet().toList();
    textLanguages = texts.isEmpty ? const ['nb'] : texts;
    // Removes what the Google Drive connection of older versions kept.
    for (final key in ['drive_connected', 'drive_email']) { if (prefs.containsKey(key)) await prefs.remove(key); }
    try { await const FlutterSecureStorage().delete(key: 'google_drive_token'); } catch (_) {}
    notifyListeners();
  }

  /// Codes this app used before switching to the ISO ones.
  static const _oldCodes = {'cz': 'cs', 'gr': 'el', 'no': 'nb'};
  static String? _valid(String? code) { code = _oldCodes[code] ?? code; return languageNames.containsKey(code) ? code : null; }

  Future<void> setUiLanguage(String code) async {
    uiLanguage = code; notifyListeners();
    await (await SharedPreferences.getInstance()).setString('ui_language', code);
  }

  Future<void> setAudioLanguage(String code) async {
    audioLanguage = code; notifyListeners();
    await (await SharedPreferences.getInstance()).setString('audio_language', code);
  }

  Future<void> setRepeatPause(Duration pause) async {
    repeatPause = pause; notifyListeners();
    await (await SharedPreferences.getInstance()).setInt('repeat_pause_ms', pause.inMilliseconds);
  }

  /// Adds or removes a text language; the last remaining one can't be removed.
  Future<void> setTextLanguage(String code, bool selected) async {
    if (!selected && textLanguages.length == 1 && textLanguages.contains(code)) return;
    final set = {...textLanguages};
    selected ? set.add(code) : set.remove(code);
    // Keep the order of the language list, not the order of clicking.
    textLanguages = [for (final c in languageNames.keys) if (set.contains(c)) c];
    notifyListeners();
    await (await SharedPreferences.getInstance()).setStringList('text_languages', textLanguages);
  }
}
