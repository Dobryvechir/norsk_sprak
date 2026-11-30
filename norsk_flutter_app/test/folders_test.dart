import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:norsk_audio_groups/screens/document_list_screen.dart';
import 'package:norsk_audio_groups/screens/media_list_screen.dart';
import 'package:norsk_audio_groups/services/document_store.dart';
import 'package:norsk_audio_groups/services/media_library.dart';
import 'package:norsk_audio_groups/services/media_store.dart';
import 'package:norsk_audio_groups/widgets/folder_browser.dart';
import 'memory_source.dart';

void main() {
  testWidgets('Media list: shows the current folder, opens folders, goes back up and creates folders', (tester) async {
    final source = MemorySource();
    final library = MediaLibrary(source);
    for (final path in ['Top.jpg', 'Trips/Bergen.jpg', 'Trips/2024/Oslo.jpg']) {
      await library.saveIcon(MediaItem(MediaKind.picture, path), Uint8List(0), 'image/png');
    }
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(body: TextButton(child: const Text('open'),
      onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => MediaListScreen(library: library, kind: MediaKind.picture))))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Top'), findsOneWidget);
    expect(find.text('Trips'), findsOneWidget);
    expect(find.text('Bergen'), findsNothing);

    await tester.tap(find.text('Trips'));
    await tester.pumpAndSettle();
    expect(find.text('Bergen'), findsOneWidget);
    expect(find.text('2024'), findsOneWidget);
    expect(find.text('Top'), findsNothing);

    // A new, empty folder here is kept by its marker.
    await tester.tap(find.text('New folder'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '2024');
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(find.textContaining('already exists'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Summer');
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(source.files.containsKey('media/picture_icon/Trips/Summer/.folder'), isTrue);
    expect(find.widgetWithText(FolderTile, 'Summer'), findsOneWidget);

    // Back goes up a folder, then leaves.
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Top'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('Documents list: folders above the files of the current folder', (tester) async {
    final store = SourceDocumentStore(MemorySource());
    await store.write(DocFolder.pdf, 'a.pdf', Uint8List(3));
    await store.write(DocFolder.pdf, 'Lessons/Week 1/b.pdf', Uint8List(3));
    await store.createFolder(DocFolder.pdf, 'Empty');
    await tester.pumpWidget(MaterialApp(home: DocumentListScreen(store: store, folder: DocFolder.pdf)));
    await tester.pumpAndSettle();
    expect(find.text('a.pdf'), findsOneWidget);
    expect(find.widgetWithText(FolderTile, 'Lessons'), findsOneWidget);
    expect(find.widgetWithText(FolderTile, 'Empty'), findsOneWidget);

    await tester.tap(find.text('Lessons'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Week 1'));
    await tester.pumpAndSettle();
    expect(find.text('b.pdf'), findsOneWidget);
    expect(find.text('a.pdf'), findsNothing);

    // The bar leads back to the top.
    await tester.tap(find.text('Top level'));
    await tester.pumpAndSettle();
    expect(find.text('a.pdf'), findsOneWidget);
  });
}
