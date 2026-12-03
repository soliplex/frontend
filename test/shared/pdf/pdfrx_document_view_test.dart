import 'package:flutter/cupertino.dart' show CupertinoButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdfrx_document_view.dart';

void main() {
  group('nextMatchIndex', () {
    test('starts at the first match when none is chosen', () {
      expect(nextMatchIndex(null, 3), 0);
    });

    test('steps to the next match', () {
      expect(nextMatchIndex(0, 3), 1);
    });

    test('wraps from the last match to the first', () {
      expect(nextMatchIndex(2, 3), 0);
    });
  });

  group('previousMatchIndex', () {
    test('starts at the last match when none is chosen', () {
      expect(previousMatchIndex(null, 3), 2);
    });

    test('steps to the previous match', () {
      expect(previousMatchIndex(2, 3), 1);
    });

    test('wraps from the first match to the last', () {
      expect(previousMatchIndex(0, 3), 2);
    });
  });

  group('textMenuFor', () {
    final copy = ContextMenuButtonItem(
      onPressed: () {},
      type: ContextMenuButtonType.copy,
    );
    final selectAll = ContextMenuButtonItem(
      onPressed: () {},
      type: ContextMenuButtonType.selectAll,
    );

    test('leaves the menu of a page with text as it is', () {
      final menu = textMenuFor(
        [copy, selectAll],
        pressedPage: 1,
        textlessPages: const {2},
        pageCount: 3,
      );

      expect(menu.note, isNull);
      expect(menu.items, [copy, selectAll]);
    });

    test('leaves the menu as it is when pressed off the pages', () {
      final menu = textMenuFor(
        [selectAll],
        pressedPage: null,
        textlessPages: const {2},
        pageCount: 3,
      );

      expect(menu.note, isNull);
      expect(menu.items, [selectAll]);
    });

    test('says a textless page has no text, in place of Select all', () {
      // Select all would select only other pages' text, out of sight.
      final menu = textMenuFor(
        [copy, selectAll],
        pressedPage: 2,
        textlessPages: const {2},
        pageCount: 3,
      );

      expect(menu.note, 'This page has no text to select');
      expect(menu.items, [copy]);
    });

    test('says a document with no text has none, in place of Select all', () {
      final menu = textMenuFor(
        [copy, selectAll],
        pressedPage: 2,
        textlessPages: const {1, 2, 3},
        pageCount: 3,
      );

      expect(menu.note, 'There is no text to select');
      expect(menu.items, [copy]);
    });

    test('says so for a document with no text wherever it is pressed', () {
      final menu = textMenuFor(
        [selectAll],
        pressedPage: null,
        textlessPages: const {1, 2},
        pageCount: 2,
      );

      expect(menu.note, 'There is no text to select');
      expect(menu.items, isEmpty);
    });
  });

  group('PdfTextMenu', () {
    Future<void> show(WidgetTester tester, {required String? note}) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PdfTextMenu(
                anchors: const TextSelectionToolbarAnchors(
                  primaryAnchor: Offset(100, 100),
                ),
                note: note,
                items: [
                  ContextMenuButtonItem(
                    onPressed: () {},
                    type: ContextMenuButtonType.selectAll,
                  ),
                ],
              ),
            ),
          ),
        );

    // Cupertino's labels are title case.
    final selectAll =
        find.textContaining(RegExp('^select all\$', caseSensitive: false));

    bool isButton(Element element) =>
        element.widget is ButtonStyleButton ||
        element.widget is CupertinoButton ||
        element.widget is InkWell;

    testWidgets(
      'shows its note as text, not as a button',
      (tester) async {
        await show(tester, note: 'This page has no text to select');

        final note = tester.element(
          find.text('This page has no text to select'),
        );
        var insideButton = false;
        note.visitAncestorElements((ancestor) {
          insideButton = isButton(ancestor);
          return !insideButton;
        });
        expect(insideButton, isFalse);
        expect(selectAll, findsOneWidget);
      },
      variant: TargetPlatformVariant.all(),
    );

    testWidgets('shows only its items without a note', (tester) async {
      await show(tester, note: null);

      expect(selectAll, findsOneWidget);
      expect(find.textContaining('no text'), findsNothing);
    });
  });
}
