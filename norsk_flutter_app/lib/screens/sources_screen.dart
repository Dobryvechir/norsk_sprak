import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../models/entities.dart';
import '../services/api.dart';
import '../services/sources/sources.dart';

/// The fields of an S3-compatible source, as the server takes them (`endpoint_url`, `bucket`, …).
class SourceFields {
  String name, endpoint, accessKeyId, secretAccessKey, bucket, region, addressingStyle;
  Set<String> groups;
  SourceFields({this.name = '', this.endpoint = '', this.accessKeyId = '', this.secretAccessKey = '', this.bucket = '',
    this.region = 'auto', this.addressingStyle = 'path', Set<String>? groups}) : groups = groups ?? {};
  Map<String, dynamic> toJson() => {'name': name, 'endpoint_url': endpoint, 'access_key_id': accessKeyId,
    'secret_access_key': secretAccessKey, 'bucket': bucket, 'region': region, 'addressing_style': addressingStyle, 'groups': [...groups]};
}

/// Edits [fields]. [test] checks the connection with the fields as typed (null = fine, else why not).
/// With [groups], the source's groups are chosen too (shared sources). With [keepSecret], an empty
/// secret key keeps the saved one. Returns true when saved.
Future<bool> showSourceForm(BuildContext context, {required String title, required SourceFields fields,
    required Future<String?> Function(SourceFields) test, required Future<void> Function(SourceFields) save,
    List<StudyGroup>? groups, bool keepSecret = false}) async =>
  await showDialog<bool>(context: context, barrierDismissible: false, builder: (_) => _SourceForm(title: title, fields: fields,
    test: test, save: save, groups: groups, keepSecret: keepSecret)) == true;

class _SourceForm extends StatefulWidget {
  final String title; final SourceFields fields; final List<StudyGroup>? groups; final bool keepSecret;
  final Future<String?> Function(SourceFields) test;
  final Future<void> Function(SourceFields) save;
  const _SourceForm({required this.title, required this.fields, required this.test, required this.save, this.groups, this.keepSecret = false});
  @override State<_SourceForm> createState() => _SourceFormState();
}

class _SourceFormState extends State<_SourceForm> {
  late final f = widget.fields;
  late final name = TextEditingController(text: f.name), endpoint = TextEditingController(text: f.endpoint),
    accessKey = TextEditingController(text: f.accessKeyId), secret = TextEditingController(text: f.secretAccessKey),
    bucket = TextEditingController(text: f.bucket), region = TextEditingController(text: f.region);
  late String addressing = f.addressingStyle;
  late final Set<String> groups = {...f.groups};
  bool busy = false, hideSecret = true;
  String? error, testResult;
  bool testOk = false;

  @override void dispose() { for (final c in [name, endpoint, accessKey, secret, bucket, region]) { c.dispose(); } super.dispose(); }

  SourceFields current() => SourceFields(name: name.text.trim(), endpoint: endpoint.text.trim(), accessKeyId: accessKey.text.trim(),
    secretAccessKey: secret.text.trim(), bucket: bucket.text.trim(), region: region.text.trim().isEmpty ? 'auto' : region.text.trim(),
    addressingStyle: addressing, groups: groups);

  /// The first required field left empty, or a malformed endpoint.
  String? invalid(SourceFields s) {
    final missing = [
      if (s.name.isEmpty) 'sourceName', if (s.endpoint.isEmpty) 'sourceEndpoint', if (s.accessKeyId.isEmpty) 'sourceAccessKey',
      if (s.secretAccessKey.isEmpty && !widget.keepSecret) 'sourceSecretKey', if (s.bucket.isEmpty) 'sourceBucket'];
    if (missing.isNotEmpty) return context.tr('sourceFieldRequired', {'field': context.tr(missing.first)});
    final uri = Uri.tryParse(s.endpoint);
    if (uri == null || !(uri.scheme == 'https' || uri.scheme == 'http') || uri.host.isEmpty) {
      return context.tr('sourceFieldRequired', {'field': context.tr('sourceEndpoint')});
    }
    return null;
  }

  Future<void> run(Future<void> Function(SourceFields) action) async {
    final s = current();
    final problem = invalid(s);
    if (problem != null) { setState(() => error = problem); return; }
    setState(() { busy = true; error = null; });
    try { await action(s); }
    catch (e) { if (mounted) setState(() => error = e is SourceException ? e.message : readableError(e)); }
    finally { if (mounted) setState(() => busy = false); }
  }

  Future<void> test() => run((s) async {
    setState(() => testResult = null);
    final problem = await widget.test(s);
    if (mounted) setState(() { testOk = problem == null; testResult = problem == null ? context.tr('sourceTestOk') : context.tr('sourceTestFailed', {'error': problem}); });
  });

  Future<void> save() => run((s) async { await widget.save(s); if (mounted) Navigator.pop(context, true); });

  @override Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget field(TextEditingController c, String label, {String? hint, bool obscure = false, Widget? suffix}) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(controller: c, enabled: !busy, obscureText: obscure, autocorrect: false, enableSuggestions: !obscure,
        decoration: InputDecoration(labelText: context.tr(label), hintText: hint, border: const OutlineInputBorder(), suffixIcon: suffix)));
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(width: 440, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        field(name, 'sourceName'),
        field(endpoint, 'sourceEndpoint', hint: 'https://<account>.r2.cloudflarestorage.com'),
        field(accessKey, 'sourceAccessKey'),
        field(secret, 'sourceSecretKey', obscure: hideSecret, hint: widget.keepSecret ? context.tr('sourceSecretKeep') : null,
          suffix: IconButton(onPressed: () => setState(() => hideSecret = !hideSecret), icon: Icon(hideSecret ? Icons.visibility : Icons.visibility_off))),
        field(bucket, 'sourceBucket'),
        field(region, 'sourceRegion', hint: 'auto, eu-central-003'),
        InputDecorator(decoration: InputDecoration(labelText: context.tr('sourceAddressing'), border: const OutlineInputBorder()),
          child: DropdownButtonHideUnderline(child: DropdownButton<String>(value: addressing, isExpanded: true, isDense: true,
            items: [
              DropdownMenuItem(value: 'path', child: Text(context.tr('sourceAddressingPath'))),
              DropdownMenuItem(value: 'virtual', child: Text(context.tr('sourceAddressingVirtual'))),
            ],
            onChanged: busy ? null : (v) { if (v != null) setState(() => addressing = v); }))),
        if (widget.groups != null) ...[
          const SizedBox(height: 16),
          Text(context.tr('sourceGroups'), style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [for (final g in widget.groups!) FilterChip(label: Text(g.name), selected: groups.contains(g.id),
            onSelected: busy ? null : (on) => setState(() => on ? groups.add(g.id) : groups.remove(g.id)))]),
        ],
        if (busy) const Padding(padding: EdgeInsets.only(top: 16), child: LinearProgressIndicator()),
        if (testResult != null) Padding(padding: const EdgeInsets.only(top: 12),
          child: Text(testResult!, style: TextStyle(color: testOk ? theme.colorScheme.primary : theme.colorScheme.error))),
        if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: TextStyle(color: theme.colorScheme.error))),
      ]))),
      actions: [
        TextButton(onPressed: busy ? null : () => Navigator.pop(context, false), child: Text(context.tr('cancel'))),
        OutlinedButton(onPressed: busy ? null : test, child: Text(context.tr('sourceTest'))),
        FilledButton(onPressed: busy ? null : save, child: Text(context.tr('save'))),
      ],
    );
  }
}

Future<bool> _confirmDelete(BuildContext context, String name, String info) async => await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
  title: Text(ctx.tr('sourceDeleteQuestion', {'name': name})), content: Text(ctx.tr(info)), actions: [
    TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.tr('cancel'))),
    FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.tr('delete')))])) == true;

/// Settings → Private sources: the user's own S3-compatible buckets, used directly from this device.
/// Their keys are kept only on this device (in its secure storage), for this user.
class PrivateSourcesScreen extends StatefulWidget {
  final Api api;
  const PrivateSourcesScreen({super.key, required this.api});
  @override State<PrivateSourcesScreen> createState() => _PrivateSourcesScreenState();
}

class _PrivateSourcesScreenState extends State<PrivateSourcesScreen> {
  final sources = Sources.instance;
  @override void initState() { super.initState(); sources.refresh(widget.api); }

  static S3Settings _settings(String id, SourceFields f) => S3Settings(id: id, name: f.name, endpoint: f.endpoint,
    accessKeyId: f.accessKeyId, secretAccessKey: f.secretAccessKey, bucket: f.bucket, region: f.region, addressingStyle: f.addressingStyle);

  Future<void> edit([S3Settings? s]) async {
    final id = s?.id ?? S3Settings.newId();
    await showSourceForm(context, title: context.tr(s == null ? 'sourceAdd' : 'sourceEdit'),
      fields: s == null ? SourceFields() : SourceFields(name: s.name, endpoint: s.endpoint, accessKeyId: s.accessKeyId,
        secretAccessKey: s.secretAccessKey, bucket: s.bucket, region: s.region, addressingStyle: s.addressingStyle),
      test: (f) async {
        try { await PrivateSource(_settings(id, f)).list('media/'); return null; }
        on SourceException catch (e) { return e.message; }
      },
      save: (f) => sources.putPrivate(_settings(id, f)));
  }

  Future<void> remove(S3Settings s) async {
    if (await _confirmDelete(context, s.name, 'sourceDeleteInfo')) await sources.removePrivate(s.id);
  }

  @override Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.tr('privateSources'))),
    floatingActionButton: FloatingActionButton.extended(onPressed: () => edit(), icon: const Icon(Icons.add), label: Text(context.tr('sourceAdd'))),
    body: ListenableBuilder(listenable: sources, builder: (context, _) => Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560),
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 88), children: [
        Text(context.tr('privateSourcesHint'), style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 12),
        for (final s in sources.privateSettings) Card(child: ListTile(
          leading: const Icon(Icons.lock_outline), title: Text(s.name), subtitle: Text('${s.bucket} · ${Uri.tryParse(s.endpoint)?.host ?? s.endpoint}'),
          onTap: () => edit(s),
          trailing: IconButton(tooltip: context.tr('delete'), onPressed: () => remove(s), icon: const Icon(Icons.delete_outline)))),
      ])))),
  );
}

/// Admin → Shared sources (system admins): buckets used through our server by the members of the
/// chosen groups. Their keys stay on the server; the secret key is never sent back.
class SharedSourcesScreen extends StatefulWidget {
  final Api api;
  const SharedSourcesScreen({super.key, required this.api});
  @override State<SharedSourcesScreen> createState() => _SharedSourcesScreenState();
}

class _SharedSourcesScreenState extends State<SharedSourcesScreen> {
  late Future<(List<Map<String, dynamic>>, List<StudyGroup>)> data;
  @override void initState() { super.initState(); refresh(); }
  void refresh() => setState(() { data = (widget.api.adminSources(), widget.api.groups()).wait; });

  void showError(Object e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(readableError(e)))); }

  Future<void> edit(List<StudyGroup> groups, [Map<String, dynamic>? s]) async {
    final id = s?['id'] as String?;
    final saved = await showSourceForm(context, title: context.tr(s == null ? 'sourceAdd' : 'sourceEdit'), groups: groups, keepSecret: s != null,
      fields: s == null ? SourceFields() : SourceFields(name: '${s['name']}', endpoint: '${s['endpoint_url']}', accessKeyId: '${s['access_key_id']}',
        bucket: '${s['bucket']}', region: '${s['region'] ?? 'auto'}', addressingStyle: '${s['addressing_style'] ?? 'path'}',
        groups: {for (final g in (s['groups'] as List? ?? const [])) '$g'}),
      test: (f) => widget.api.testSource(id, f.toJson()),
      save: (f) => widget.api.saveSource(id, f.toJson()));
    if (saved) refresh();
  }

  Future<void> remove(Map<String, dynamic> s) async {
    if (!await _confirmDelete(context, '${s['name']}', 'sourceDeleteInfo')) return;
    try { await widget.api.deleteSource('${s['id']}'); refresh(); } catch (e) { showError(e); }
  }

  @override Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.tr('sharedSources')), actions: [
      IconButton(tooltip: context.tr('refresh'), onPressed: refresh, icon: const Icon(Icons.refresh))]),
    body: FutureBuilder(future: data, builder: (context, snap) {
      if (snap.hasError) return Center(child: Text(readableError(snap.error!)));
      if (!snap.hasData) return const Center(child: CircularProgressIndicator());
      final (sources, groups) = snap.data!;
      final groupNames = {for (final g in groups) g.id: g.name};
      return Stack(children: [
        Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560), child: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 88), children: [
          Text(context.tr('sharedSourcesHint'), style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          for (final s in sources) Card(child: ListTile(
            leading: const Icon(Icons.cloud_outlined), title: Text('${s['name']}'),
            subtitle: Text([
              '${s['bucket']} · ${Uri.tryParse('${s['endpoint_url']}')?.host ?? s['endpoint_url']}',
              [for (final g in (s['groups'] as List? ?? const [])) groupNames['$g'] ?? '$g'].join(', '),
            ].where((t) => t.isNotEmpty).join('\n')),
            onTap: () => edit(groups, s),
            trailing: IconButton(tooltip: context.tr('delete'), onPressed: () => remove(s), icon: const Icon(Icons.delete_outline)))),
        ]))),
        Positioned(right: 16, bottom: 16, child: FloatingActionButton.extended(onPressed: () => edit(groups),
          icon: const Icon(Icons.add), label: Text(context.tr('sourceAdd')))),
      ]);
    }),
  );
}
