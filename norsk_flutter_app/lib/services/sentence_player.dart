import 'dart:async';
import 'dart:math' as math;
import 'package:just_audio/just_audio.dart';
import '../models/entities.dart';
import 'settings.dart';
import 'word_study.dart';

/// One step of a cycle (see [SentencePlayer.planCycle]).
sealed class PlayStep { const PlayStep(); }
/// The current sentence in the recording's audio.
class SentenceStep extends PlayStep { const SentenceStep(); }
/// Silence, of the length set in Settings.
class PauseStep extends PlayStep { const PauseStep(this.duration); final Duration duration; }
/// One word: [span] (start and end in milliseconds) of a words audio.
class WordStep extends PlayStep {
  const WordStep(this.audio, this.span);
  final WordAudio audio;
  final (int, int) span;
}

/// Plays a recording's audio sentence by sentence, in cycles. A cycle of a sentence is:
/// 1. the sentence (while the cycle's number is at most [repeats]), then a pause;
/// 2. with words audio ([words]): each word of the sentence followed by its translation's words
///    (while at most [wordRepeats]), then a pause;
/// 3. the translation of the sentence, word after word (while at most [translationRepeats]), then a pause.
/// A part with nothing to play is left out with its pause, and so is a word missing in a words audio.
/// After [cycles] cycles the next sentence follows; after the last one, playing stops.
/// The pause is AppSettings.repeatPause (or [pause], for tests).
class SentencePlayer {
  final AudioPlayer audio = AudioPlayer();
  final List<Sentence> sentences;
  final void Function() changed;
  int index = 0, repeats = 3, iteration = 1;
  /// How often each word with its translation, and the whole translation, is read (0: never).
  int wordRepeats = 0, translationRepeats = 0;
  StudyWords? words;
  final Duration Function() pause;
  double _speed = 1;
  /// Increased whenever what is playing is stopped: a run of [_play] goes on only while it is the same.
  int _run = 0;
  bool _running = false, _disposed = false;
  StreamSubscription<PlayerState>? _stateSub;

  SentencePlayer(this.sentences, this.changed, {Duration Function()? pause})
    : pause = pause ?? (() => AppSettings.instance.repeatPause) {
    _stateSub = audio.playerStateStream.listen((_) => changed());
  }

  Sentence get current => sentences[index];
  /// Whether it is playing: the audio, a words audio, or a pause between them.
  bool get playing => _running || audio.playing;
  bool get hasOriginalWords => words != null;
  bool get hasTranslationWords => words?.translation != null;
  /// The number of cycles of each sentence: the largest of the repetitions of the parts there are.
  int get cycles => math.max(repeats, math.max(hasOriginalWords ? wordRepeats : 0, hasTranslationWords ? translationRepeats : 0));

  Future<void> open(String path) => _opened(audio.setFilePath(path));
  /// Opens audio from [uri] (on web: a `blob:` URL of saved audio, the audio's own URL, or a data URI).
  Future<void> openUri(Uri uri) => _opened(audio.setAudioSource(AudioSource.uri(uri)));
  Future<void> _opened(Future<Duration?> loading) async {
    await loading;
    if (sentences.isNotEmpty) await audio.seek(Duration(milliseconds: current.startMs));
    changed();
  }

  /// Uses [words] for the word parts of the cycles (the previous ones are closed).
  Future<void> setWords(StudyWords? words) async {
    final old = this.words;
    this.words = words;
    if (old != null && old != words) await old.dispose();
    if (words != null) {
      await words.original.player.setSpeed(_speed);
      await words.translation?.player.setSpeed(_speed);
    }
    changed();
  }

  Future<void> playPause() async {
    if (playing) { await _stop(); changed(); return; }
    if (sentences.isEmpty) { await audio.play(); return; }
    _start();
  }

  void _start() {
    final run = ++_run;
    _running = true;
    changed();
    unawaited(_play(run));
  }

  /// Stops whatever is playing (the current run ends at its next check).
  Future<void> _stop() async {
    _run++;
    _running = false;
    await audio.pause();
    await words?.original.player.pause();
    await words?.translation?.player.pause();
  }

  bool _valid(int run) => run == _run && !_disposed;

  /// The steps of cycle [iteration] of sentence [index].
  List<PlayStep> planCycle(int index, int iteration) {
    final gap = pause();
    final steps = <PlayStep>[];
    void part(List<PlayStep> played) {
      if (played.isEmpty) return;
      steps.addAll(played);
      if (gap > Duration.zero) steps.add(PauseStep(gap));
    }
    if (iteration <= repeats) part(const [SentenceStep()]);
    final w = words;
    if (w != null && iteration <= wordRepeats) {
      part([
        for (final (word, translation) in w.wordPairs(index)) ...[
          if (word != null) WordStep(w.original, word),
          for (final t in translation) WordStep(w.translation!, t),
        ],
      ]);
    }
    if (w?.translation != null && iteration <= translationRepeats) {
      part([for (final t in w!.translationWords(index)) WordStep(w.translation!, t)]);
    }
    return steps;
  }

  /// Plays cycles from the current one until stopped or the end of the recording.
  Future<void> _play(int run) async {
    try {
      while (_valid(run)) {
        for (final step in planCycle(index, iteration)) {
          if (!_valid(run)) return;
          switch (step) {
            case SentenceStep(): await _playSentence(run);
            case PauseStep(:final duration): await _wait(duration, run);
            case WordStep(:final audio, :final span): await _playSegment(audio.player, span.$1, span.$2, run);
          }
        }
        if (!_valid(run)) return;
        if (iteration < cycles) { iteration++; }
        else if (index + 1 < sentences.length) { index++; iteration = 1; }
        else {
          _running = false;
          iteration = 1;
          await audio.seek(Duration(milliseconds: current.startMs));
          changed();
          return;
        }
        changed();
      }
    } catch (_) {
      if (_valid(run)) { _running = false; changed(); }
    }
  }

  /// The current sentence, from where the audio is when that is inside it (a resumed sentence), else from its start.
  Future<void> _playSentence(int run) async {
    final s = current;
    final p = audio.position.inMilliseconds;
    if (p < s.startMs || p >= s.endMs - 50) await audio.seek(Duration(milliseconds: s.startMs));
    await _playSegment(audio, null, s.endMs, run);
  }

  /// Plays [player] from [startMs] (null: where it is) until [endMs], then pauses it.
  Future<void> _playSegment(AudioPlayer player, int? startMs, int endMs, int run) async {
    if (!_valid(run)) return;
    if (startMs != null) await player.seek(Duration(milliseconds: startMs));
    if (!_valid(run)) return;
    final from = player.position.inMilliseconds;
    // In case the position stops moving (e.g. the file is shorter than the timings say).
    final limit = Stopwatch()..start();
    final maxMs = ((endMs - from) / _speed).round() + 3000;
    unawaited(player.play());
    while (_valid(run) && player.position.inMilliseconds < endMs
        && player.processingState != ProcessingState.completed && limit.elapsedMilliseconds < maxMs) {
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
    if (_valid(run)) await player.pause();
  }

  Future<void> _wait(Duration duration, int run) async {
    final watch = Stopwatch()..start();
    while (_valid(run) && watch.elapsed < duration) {
      await Future<void>.delayed(Duration(milliseconds: math.min(50, (duration - watch.elapsed).inMilliseconds + 1)));
    }
  }

  Future<void> select(int i) async {
    if (i < 0 || i >= sentences.length) return;
    final wasPlaying = playing;
    await _stop();
    index = i; iteration = 1;
    await audio.seek(Duration(milliseconds: current.startMs));
    changed();
    if (wasPlaying) _start();
  }
  Future<void> next() => select(index + 1);
  Future<void> previous() => select(index - 1);
  void setRepeats(int value) { repeats = value.clamp(1, 20); iteration = 1; changed(); }
  void setWordRepeats(int value) { wordRepeats = value.clamp(0, 20); iteration = 1; changed(); }
  void setTranslationRepeats(int value) { translationRepeats = value.clamp(0, 20); iteration = 1; changed(); }
  Future<void> setSpeed(double speed) async {
    _speed = speed;
    await audio.setSpeed(speed);
    await words?.original.player.setSpeed(speed);
    await words?.translation?.player.setSpeed(speed);
    changed();
  }
  Future<void> dispose() async {
    _run++; _disposed = true; _running = false;
    await _stateSub?.cancel(); await audio.dispose(); await words?.dispose();
  }
}
