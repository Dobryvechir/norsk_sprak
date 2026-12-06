import 'package:flutter_test/flutter_test.dart';
import 'package:norsk_audio_groups/models/entities.dart';
import 'package:norsk_audio_groups/screens/settings_screen.dart';
import 'package:norsk_audio_groups/services/sentence_player.dart';
import 'package:norsk_audio_groups/services/word_dictionary.dart';
import 'package:norsk_audio_groups/services/word_study.dart';

/// The steps as short strings: "S" (sentence), "P1000" (pause), "nb100" / "uk10" (a word at that start).
List<String> show(SentencePlayer p, List<PlayStep> steps) => [
  for (final s in steps) switch (s) {
    SentenceStep() => 'S',
    PauseStep(:final duration) => 'P${duration.inMilliseconds}',
    WordStep(:final audio, :final span) => '${identical(audio, p.words!.original) ? 'nb' : 'uk'}${span.$1}',
  },
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var pause = const Duration(seconds: 1);
  late SentencePlayer player;

  setUp(() {
    pause = const Duration(seconds: 1);
    player = SentencePlayer(const [Sentence(0, 0, 1000, 'Hei, ukjent du!'), Sentence(1, 1000, 2000, 'Ha det.')], () {}, pause: () => pause);
  });

  StudyWords words({bool translation = true}) => StudyWords(
    original: WordAudio({'hei': (100, 200), 'du': (300, 400), 'ha': (500, 600)}),
    translation: translation ? WordAudio({'привіт': (10, 20), 'ти': (30, 40), 'бувай': (50, 60)}) : null,
    translationLanguage: translation ? 'uk' : null,
    originalTexts: const ['Hei, ukjent du!', 'Ha det.'],
    translationTexts: const ['Привіт, невідоме ти!', 'Бувай.'],
    dictionary: WordDictionary({
      'hei': {'or': 'hei', 'tr': {'uk': 'привіт'}},
      'du': {'or': 'du', 'tr': {'uk': 'ти, ви (ввічливо)'}},
      'det': {'or': 'det', 'tr': {'uk': 'це'}},
    }));

  test('without words audio only the sentence is repeated, with the pause after each time', () {
    player.setRepeats(2);
    expect(player.cycles, 2);
    expect(show(player, player.planCycle(0, 1)), ['S', 'P1000']);
    expect(show(player, player.planCycle(0, 2)), ['S', 'P1000']);
    pause = Duration.zero;
    expect(show(player, player.planCycle(0, 1)), ['S'], reason: 'no pause by default');
  });

  test('a cycle: sentence, its words each with its translation, then the translation word by word; '
      'parts whose repetitions are done are left out', () async {
    await player.setWords(words());
    player..setRepeats(2)..setWordRepeats(1)..setTranslationRepeats(3);
    expect(player.cycles, 3);
    // "ukjent" has no timing and "ви" (the second variant) is not read; "невідоме" is not in the words audio.
    expect(show(player, player.planCycle(0, 1)), ['S', 'P1000', 'nb100', 'uk10', 'nb300', 'uk30', 'P1000', 'uk10', 'uk30', 'P1000']);
    expect(show(player, player.planCycle(0, 2)), ['S', 'P1000', 'uk10', 'uk30', 'P1000']);
    expect(show(player, player.planCycle(0, 3)), ['uk10', 'uk30', 'P1000']);
    // "det" has a translation ("це") that is not in the words audio, and no timing itself: nothing of it is read.
    expect(show(player, player.planCycle(1, 1)), ['S', 'P1000', 'nb500', 'P1000', 'uk50', 'P1000']);
  });

  test('without the translation\'s words audio: the words alone, and no translation control', () async {
    await player.setWords(words(translation: false));
    player..setRepeats(1)..setWordRepeats(2)..setTranslationRepeats(5);
    expect((player.hasOriginalWords, player.hasTranslationWords), (true, false));
    expect(player.cycles, 2, reason: 'translation repetitions count only with its words audio');
    expect(show(player, player.planCycle(0, 2)), ['nb100', 'nb300', 'P1000']);
  });

  test('defaults: no word or translation repetitions; repetitions stay within their limits', () async {
    await player.setWords(words());
    expect((player.wordRepeats, player.translationRepeats, player.cycles), (0, 0, 3));
    player..setWordRepeats(-1)..setTranslationRepeats(99)..setRepeats(0);
    expect((player.wordRepeats, player.translationRepeats, player.repeats), (0, 20, 1));
  });

  test('the words audio is found in any case, and the translation language follows the text languages', () {
    final audio = WordAudio({'Abraham': (1, 2), "Abde'els": (3, 4)});
    expect((audio.find('ABRAHAM'), audio.find('Abde’els'), audio.find('x')), ((1, 2), (3, 4), null));
    const recording = Recording('r', '', 'R', {}, {}, null, RecordingInfo(), {
      'nb': RecordingWords('s', 'a', {}), 'uk': RecordingWords('s', 'b', {})});
    // The default text languages are ['nb']: no other language to translate into.
    expect(StudyWords.translationLanguageFor(recording, 'nb'), isNull);
    expect(StudyWords.translationLanguageFor(recording, 'uk'), 'nb');
  });

  test('pauses in Settings are shown in seconds', () {
    expect([for (final ms in [0, 500, 1500, 10000]) formatSeconds(ms)], ['0 s', '0.5 s', '1.5 s', '10 s']);
  });
}
