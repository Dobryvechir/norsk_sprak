import 'package:just_audio/just_audio.dart';
import '../models/entities.dart';
import 'dictionaries.dart';
import 'settings.dart';
import 'word_dictionary.dart';

/// One language's words audio, opened for playing single words: the file of a [RecordingWords] and
/// where each word is in it.
class WordAudio {
  WordAudio(Map<String, (int, int)> timings) : _timings = {for (final e in timings.entries) _key(e.key): e.value};
  final AudioPlayer player = AudioPlayer();
  final Map<String, (int, int)> _timings;

  static String _key(String word) => word.toLowerCase().replaceAll('’', "'");

  /// Where [word] (in any case) is in the file, or null when it isn't there.
  (int, int)? find(String word) => _timings[_key(word)];

  Future<void> openFile(String path) => player.setFilePath(path);
  Future<void> openUri(Uri uri) => player.setAudioSource(AudioSource.uri(uri));
  Future<void> dispose() => player.dispose();
}

/// What a player needs to read a recording's words: the words audio of the language being played
/// ([original]) and, when there is one, of the translation language ([translation]), the texts of
/// both, and the dictionary of the language being played, which gives each word's translation (the
/// recording's own word translations, when it has them, take priority).
class StudyWords {
  StudyWords({required this.original, this.translation, this.translationLanguage,
    this.originalTexts = const [], this.translationTexts = const [], this.dictionary});
  final WordAudio original;
  final WordAudio? translation;
  final String? translationLanguage;
  /// Per sentence.
  final List<String> originalTexts, translationTexts;
  final WordDictionary? dictionary;

  /// Sentence [index]'s words, each with where it is in [original] (null: not there) and its
  /// translation's words, each with where it is in [translation] (unknown ones left out).
  List<((int, int)?, List<(int, int)>)> wordPairs(int index) => [
    for (final word in WordDictionary.wordsIn(_at(originalTexts, index)))
      (original.find(word), [for (final w in _translationOf(word)) if (translation?.find(w) case final span?) span]),
  ];

  /// Where the words of sentence [index]'s translation are in [translation], in order (unknown ones left out).
  List<(int, int)> translationWords(int index) => [
    for (final word in WordDictionary.wordsIn(_at(translationTexts, index))) if (translation?.find(word) case final span?) span,
  ];

  /// The words of [word]'s translation in the dictionary: its first variant, without explanations in brackets.
  List<String> _translationOf(String word) {
    final language = translationLanguage;
    final tr = language == null ? null : dictionary?.lookup(word)?.tr[language];
    if (tr == null) return const [];
    final first = tr.split(RegExp(r'[,;/]')).first.replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ' ');
    return WordDictionary.wordsIn(first);
  }

  static String _at(List<String> list, int i) => i < list.length ? list[i] : '';

  Future<void> dispose() async { await original.dispose(); await translation?.dispose(); }

  /// The translation language for reading [r] in [language]: the first of the user's text languages,
  /// other than [language], whose words audio [r] has; null when there is none.
  static String? translationLanguageFor(Recording r, String language) {
    for (final l in AppSettings.instance.textLanguages) {
      if (l != language && r.words.containsKey(l)) return l;
    }
    return null;
  }

  /// Opens the words audio of [r] for playing it in [language]: [open] opens the file of a language's
  /// words audio into a [WordAudio] (returning false when that file isn't available). Null when the
  /// language being played has no words audio available.
  static Future<StudyWords?> load(Recording r, String language, Future<bool> Function(String language, WordAudio audio) open) async {
    final own = r.words[language];
    if (own == null) return null;
    final original = WordAudio(own.timings);
    if (!await _open(open, language, original)) { await original.dispose(); return null; }
    final tl = translationLanguageFor(r, language);
    WordAudio? translation;
    if (tl != null) {
      translation = WordAudio(r.words[tl]!.timings);
      if (!await _open(open, tl, translation)) { await translation.dispose(); translation = null; }
    }
    WordDictionary? dictionary;
    try { if (await SavedDictionaries.instance.has(language)) dictionary = await SavedDictionaries.instance.load(language); } catch (_) {}
    final ownTranslations = r.wordTranslationsFrom(language);
    if (ownTranslations.isNotEmpty) dictionary = (dictionary ?? WordDictionary(const {})).withTranslations(ownTranslations);
    return StudyWords(original: original, translation: translation, translationLanguage: translation == null ? null : tl,
      originalTexts: r.sentences[language] ?? const [], translationTexts: translation == null ? const [] : r.sentences[tl] ?? const [],
      dictionary: dictionary);
  }

  static Future<bool> _open(Future<bool> Function(String, WordAudio) open, String language, WordAudio audio) async {
    try { return await open(language, audio); } catch (_) { return false; }
  }
}
