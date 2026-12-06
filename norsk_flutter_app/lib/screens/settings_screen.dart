import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/api.dart';
import '../services/dictionaries.dart';
import '../services/settings.dart';
import '../version.dart';
import 'dictionaries_screen.dart';
import 'sources_screen.dart';
/// [ms] milliseconds as seconds: "0 s", "0.5 s", "10 s".
String formatSeconds(int ms) => '${ms % 1000 == 0 ? ms ~/ 1000 : (ms / 1000).toStringAsFixed(1)} s';

/// Language preferences and the user's private sources, kept locally on this device.
class SettingsScreen extends StatelessWidget {
  final Api api;
  const SettingsScreen({super.key, required this.api});
  @override Widget build(BuildContext context) {
    final settings = AppSettings.instance;
    Widget languagePicker(String label, String value, ValueChanged<String> onChanged) => InputDecorator(
      decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
      child: DropdownButtonHideUnderline(child: DropdownButton<String>(value: value, isExpanded: true, isDense: true,
        items: [for (final e in languageNames.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
        onChanged: (v) { if (v != null) onChanged(v); })));
    return Scaffold(appBar: AppBar(title: Text(context.tr('menuSettings'))),
      body: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 520), child: ListView(padding: const EdgeInsets.all(16), children: [
        languagePicker(context.tr('uiLanguage'), settings.uiLanguage, settings.setUiLanguage),
        const SizedBox(height: 16),
        languagePicker(context.tr('audioLanguage'), settings.audioLanguage, settings.setAudioLanguage),
        const SizedBox(height: 24),
        Text(context.tr('textLanguages'), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(context.tr('textLanguagesHint')),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final e in languageNames.entries) FilterChip(label: Text(e.value),
            selected: settings.textLanguages.contains(e.key), onSelected: (on) => settings.setTextLanguage(e.key, on)),
        ]),
        const SizedBox(height: 24),
        InputDecorator(decoration: InputDecoration(labelText: context.tr('repeatPause'), helperText: context.tr('repeatPauseHint'),
            helperMaxLines: 3, border: const OutlineInputBorder()),
          child: DropdownButtonHideUnderline(child: DropdownButton<int>(value: settings.repeatPause.inMilliseconds, isExpanded: true, isDense: true,
            items: [for (final ms in AppSettings.repeatPauses) DropdownMenuItem(value: ms, child: Text(formatSeconds(ms)))],
            onChanged: (v) { if (v != null) settings.setRepeatPause(Duration(milliseconds: v)); }))),
        const SizedBox(height: 24),
        OutlinedButton.icon(icon: const Icon(Icons.lock_outline), label: Text(context.tr('privateSources')),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PrivateSourcesScreen(api: api)))),
        const SizedBox(height: 24),
        OutlinedButton.icon(icon: const Icon(Icons.menu_book), label: Text(context.tr('manageDictionaries')),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DictionariesScreen(dictionaries: Dictionaries(api))))),
        const SizedBox(height: 24),
        Text(context.tr('appVersion', {'version': appVersion}), textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
      ]))));
  }
}

