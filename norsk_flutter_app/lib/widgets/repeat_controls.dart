import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/sentence_player.dart';

/// The repetitions of [player]: of the sentence, and (when its words audio is there) of its words
/// with their translations and of its translation read word by word.
class RepeatControls extends StatelessWidget {
  final SentencePlayer player;
  const RepeatControls({super.key, required this.player});

  @override Widget build(BuildContext context) {
    final p = player;
    Widget slider(String label, int value, int min, ValueChanged<int> onChanged) => Row(children: [
      Text(label),
      Expanded(child: Slider(value: value.toDouble(), min: min.toDouble(), max: 20, divisions: 20 - min,
        label: '$value', onChanged: (v) => onChanged(v.round()))),
      Text('$value×'),
    ]);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      slider(context.tr('repeats'), p.repeats, 1, p.setRepeats),
      if (p.hasOriginalWords) slider(context.tr('wordRepeats'), p.wordRepeats, 0, p.setWordRepeats),
      if (p.hasTranslationWords) slider(context.tr('translationRepeats', {'language': p.words!.translationLanguage!.toUpperCase()}),
        p.translationRepeats, 0, p.setTranslationRepeats),
    ]);
  }
}
