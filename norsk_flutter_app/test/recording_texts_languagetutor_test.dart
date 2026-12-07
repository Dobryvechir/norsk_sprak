import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:norsk_audio_groups/models/entities.dart';
import 'package:norsk_audio_groups/services/recording_texts.dart';

Matcher fails(String key) => throwsA(isA<RecordingTextsException>().having((e) => e.key, 'key', key));

/// An .odt as LanguageTutor (NetOdt) makes it: "Audio: ..." and a table "Time" + language codes,
/// then per sentence the time its audio ends ("m:ss.cc") and its texts.
List<int> odt(List<List<String>> rows, {bool repeatedEmptyCell = false}) {
  String cell(String text) => '<table:table-cell office:value-type="string"><text:p>${const HtmlEscape().convert(text)}</text:p></table:table-cell>';
  final body = [
    for (final row in rows) '<table:table-row>${row.map(cell).join()}'
      '${repeatedEmptyCell ? '<table:table-cell table:number-columns-repeated="2"/>' : ''}</table:table-row>',
  ].join();
  final xml = '<?xml version="1.0" encoding="UTF-8"?><office:document-content '
    'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" '
    'xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"><office:body><office:text>'
    '<text:p>Audio: https://example.com/a.mp3</text:p><text:p/>'
    '<table:table table:name="Table"><table:table-column table:number-columns-repeated="3"/>$body</table:table>'
    '</office:text></office:body></office:document-content>';
  final archive = Archive()
    ..addFile(ArchiveFile.string('mimetype', 'application/vnd.oasis.opendocument.text'))
    ..addFile(ArchiveFile.bytes('content.xml', utf8.encode(xml)));
  return ZipEncoder().encode(archive);
}

void main() {
  test("LanguageTutor's JSON gives its word translations: language aliases resolved, words in lower case", () {
    final data = {
      'audio': {'nb': {'start_ms': [0, 1500], 'end_ms': [1500, 3000]}},
      'sentences': {'nb': ['Hei.', 'Ha det.']},
      'word_translations': {'no_uk': {'Hei': ' привіт ', 'det': 'це, воно', 'ha': ''}, 'nb_cz': <String, String>{}},
    };
    final t = parseRecordingTexts('lesson.json', jsonEncode(data), 'nb');
    expect(t.wordTranslations, {'nb_uk': {'hei': 'привіт', 'det': 'це, воно'}});
    expect(t.toJson()['word_translations'], t.wordTranslations);
    expect(parseRecordingTexts('lesson.json', jsonEncode({...data}..remove('word_translations')), 'nb').toJson().containsKey('word_translations'), isFalse);

    expect(() => parseRecordingTexts('lesson.json', jsonEncode({...data, 'word_translations': {'nb_xx': {'a': 'b'}}}), 'nb'), fails('textsUnknownLanguage'));
    expect(() => parseRecordingTexts('lesson.json', jsonEncode({...data, 'word_translations': {'nb': {'a': 'b'}}}), 'nb'), fails('textsBadWordTranslations'));
    expect(() => parseRecordingTexts('lesson.json', jsonEncode({...data, 'word_translations': {'nb_uk': {'a': 1}}}), 'nb'), fails('textsBadWordTranslations'));
    expect(() => parseRecordingTexts('lesson.json', jsonEncode({...data, 'word_translations': []}), 'nb'), fails('textsBadWordTranslations'));

    // A recording keeps them through its JSON.
    final r = Recording('r', 'g', 'n', const {}, const {}, null, const RecordingInfo(), const {}, t.wordTranslations);
    expect(Recording.fromJson(r.toJson()).wordTranslations, {'nb_uk': {'hei': 'привіт', 'det': 'це, воно'}});
  });

  test('the word translations in assets/pr20261206.json are read', () {
    final file = File('assets/pr20261206.json');
    if (!file.existsSync()) return;
    final t = parseRecordingTextsBytes('pr20261206.json', file.readAsBytesSync(), 'nb');
    expect(t.wordTranslations['nb_uk']?['akkurat'], 'саме, якраз, точно');
  });

  test("LanguageTutor's JSON gives the texts, timings and the audio's language; its URL is ignored", () {
    final t = parseRecordingTexts('lesson.json', jsonEncode({
      'audio': {'nb': {'url': 'https://example.com/a.mp3', 'audio_key': 'lesson', 'start_ms': [0, 1500, 3000], 'end_ms': [1500, 3000, 4200]}},
      'sentences': {'nb': ['Hei.', 'God dag.', 'Ha det.'], 'cz': ['Ahoj.', 'Dobrý den.'], 'gr': ['', '', ''], 'en': ['Hi.', 'Good day.', 'Bye.', '']},
    }), 'en');
    expect(t.language, 'nb'); // en has no audio in the file
    expect(t.startMs, [0, 1500, 3000]);
    expect(t.endMs, [1500, 3000, 4200]);
    // "cz" → cs (padded), "gr" (no text) left out, the empty line past the timings dropped.
    expect(t.sentences, {'nb': ['Hei.', 'God dag.', 'Ha det.'], 'en': ['Hi.', 'Good day.', 'Bye.'], 'cs': ['Ahoj.', 'Dobrý den.', '']});
    expect(t.toJson()['start_ms'], [0, 1500, 3000]);
    expect(t.words, isEmpty);
  });

  group('words', () {
    String file(Object? words) => jsonEncode({
      'audio': {'nb': {'start_ms': [0, 1500], 'end_ms': [1500, 3000]}},
      'sentences': {'nb': ['Hei.', 'Ha det.'], 'uk': ['Привіт.', 'Бувай.']},
      'words': words,
    });

    test('per language, each word with its start and end in that language\'s words audio', () {
      final t = parseRecordingTexts('w.json', file({
        'no': {'hei': [550, 936], 'ha': [1436.0, 1954]},
        'uk': {'привіт': [100, 600]},
        'en': {},
      }), 'nb');
      expect(t.words, {'nb': {'hei': (550, 936), 'ha': (1436, 1954)}, 'uk': {'привіт': (100, 600)}},
        reason: '"no" is nb; a language without words is left out');
    });

    test('bad word timings or languages are refused', () {
      expect(() => parseRecordingTexts('w.json', file({'nb': {'hei': [900, 900]}}), 'nb'), fails('textsBadWords'));
      expect(() => parseRecordingTexts('w.json', file({'nb': {'hei': [5]}}), 'nb'), fails('textsBadWords'));
      expect(() => parseRecordingTexts('w.json', file({'nb': ['hei']}), 'nb'), fails('textsBadWords'));
      expect(() => parseRecordingTexts('w.json', file({'xx': {'hei': [1, 2]}}), 'nb'), fails('textsUnknownLanguage'));
    });

    test('the example file has words audio timings for nb and uk', () {
      final t = parseRecordingTextsBytes('example_whole.json', File('assets/example_whole.json').readAsBytesSync(), 'nb');
      expect(t.words.keys.toSet(), {'nb', 'uk'});
      expect(t.words['nb']!['abraham'], (1436, 1954));
    });

    test('a recording keeps its words audio through JSON', () {
      const words = RecordingWords('s1', 'media/audio/Ord/nb.m4a', {'hei': (550, 936)}, fileName: 'nb.m4a', mimeType: 'audio/mp4', size: 4);
      const r = Recording('r', 'g', 'Hei', {}, {'nb': ['Hei.']}, null, RecordingInfo(), {'nb': words});
      final back = Recording.fromJson(jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>);
      final w = back.words['nb']!;
      expect((w.sourceId, w.sourceKey, w.fileName, w.mimeType, w.size), ('s1', 'media/audio/Ord/nb.m4a', 'nb.m4a', 'audio/mp4', 4));
      expect(w.timings, {'hei': (550, 936)});
      expect(back.withInfo(const RecordingInfo()).words.keys, ['nb']);
      expect(Recording.fromJson(jsonDecode(jsonEncode(const Recording('r', 'g', 'X', {}, {}).toJson())) as Map<String, dynamic>).words, isEmpty);
    });
  });

  test("LanguageTutor's JSON problems are explained", () {
    String file({List<Object?>? starts, List<Object?>? ends, Map<String, Object?>? sentences}) => jsonEncode({
      'audio': {'nb': {'start_ms': starts ?? [0, 100], 'end_ms': ends ?? [100, 200]}},
      'sentences': sentences ?? {'nb': ['A', 'B']},
    });
    expect(() => parseRecordingTexts('a.json', jsonEncode({'audio': {'nb': {}}, 'sentences': {}}), 'nb'), fails('textsNoTimings'));
    expect(() => parseRecordingTexts('a.json', file(starts: [0, 1.5]), 'nb'), fails('textsBadTiming'));
    expect(() => parseRecordingTexts('a.json', file(starts: [100, 0]), 'nb'), fails('textsBadTiming'));
    expect(() => parseRecordingTexts('a.json', file(ends: [0, 200]), 'nb'), fails('textsBadTiming'));
    expect(() => parseRecordingTexts('a.json', file(sentences: {'nb': ['A', 'B', 'C']}), 'nb'), fails('textsMissingTimes'));
    expect(() => parseRecordingTexts('a.json', file(sentences: {'nb': ['', ''], 'en': ['A', 'B']}), 'nb'), fails('textsNoLanguageText'));
    expect(() => parseRecordingTexts('a.json', file(sentences: {'nb': ['A', 'B'], 'xx': ['?']}), 'nb'), fails('textsUnknownLanguage'));
  });

  test('a missing end is the next start, or the given end of the last sentence', () {
    final t = parseRecordingTexts('a.json', jsonEncode({'audio': {'nb': {'start_ms': [0, 1000]}}, 'sentences': {'nb': ['A', 'B']}}), 'nb');
    expect(t.endMs, [null, null]);
    expect(t.filledEnds(5000), [1000, 5000]);
  });

  test("LanguageTutor's ODT: the first language column is the audio's, sentences start where the one before ends", () {
    final bytes = odt([
      ['Time', 'nb', 'uk', 'en'],
      ['Time', 'nb', 'uk', 'en'], // the header may be written twice
      ['0:01.50', 'Hei.', 'Привіт.', 'Hi.'],
      ['0:03.05', 'God dag.', 'Добрий день.', ''],
      ['1:02.5', 'Ha det.', 'Бувай.', 'Bye.'],
      ['', '', '', ''],
    ], repeatedEmptyCell: true);
    final t = parseRecordingTextsBytes('lesson.odt', bytes, 'de');
    expect(t.language, 'nb');
    expect(t.startMs, [0, 1500, 3050]);
    expect(t.endMs, [1500, 3050, 62500]);
    expect(t.sentences, {'nb': ['Hei.', 'God dag.', 'Ha det.'], 'en': ['Hi.', '', 'Bye.'], 'uk': ['Привіт.', 'Добрий день.', 'Бувай.']});

    // Another of its languages may be chosen as the audio's.
    expect(parseRecordingTextsBytes('lesson.odt', bytes, 'uk').language, 'uk');
  });

  test('ODT problems are explained', () {
    expect(() => parseRecordingTextsBytes('a.odt', utf8.encode('not a zip'), 'nb'), fails('textsInvalidOdt'));
    expect(() => parseRecordingTextsBytes('a.odt', odt([['When', 'nb'], ['0:01.00', 'A']]), 'nb'), fails('textsOdtNoTable'));
    expect(() => parseRecordingTextsBytes('a.odt', odt([['Time', 'nb'], ['soon', 'A']]), 'nb'), fails('textsBadTiming'));
    expect(() => parseRecordingTextsBytes('a.odt', odt([['Time', 'nb'], ['0:02.00', 'A'], ['0:01.00', 'B']]), 'nb'), fails('textsBadTiming'));
    // Lines whose audio isn't marked yet.
    expect(() => parseRecordingTextsBytes('a.odt', odt([['Time', 'nb'], ['0:01.00', 'A'], ['', 'B']]), 'nb'), fails('textsMissingTimes'));
  });
}
