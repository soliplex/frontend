import 'package:flutter/cupertino.dart' show CupertinoButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, MethodCall, PlatformException, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart' show PdfPageAnchor, PdfViewerPart;
import 'package:soliplex_frontend/src/shared/pdf/pdfrx_document_view.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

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

  group('pagingStep', () {
    const shown = {2, 4, 6};
    const top = PdfPageAnchor.top;
    const end = PdfPageAnchor.bottom;

    ({int page, PdfPageAnchor anchor})? step(
      LogicalKeyboardKey key, {
      required int from,
      bool shift = false,
    }) =>
        pagingStep(
          key,
          shiftPressed: shift,
          shown: shown,
          pageCount: 6,
          from: from,
        );

    test('Page Down and Space go to the top of the next page shown', () {
      expect(
          step(LogicalKeyboardKey.pageDown, from: 2), (page: 4, anchor: top));
      expect(step(LogicalKeyboardKey.space, from: 4), (page: 6, anchor: top));
    });

    test('Page Up and Shift+Space go to the top of the previous page shown',
        () {
      expect(step(LogicalKeyboardKey.pageUp, from: 6), (page: 4, anchor: top));
      expect(
        step(LogicalKeyboardKey.space, from: 4, shift: true),
        (page: 2, anchor: top),
      );
    });

    test('going on from the last page shown goes to its end', () {
      expect(
          step(LogicalKeyboardKey.pageDown, from: 6), (page: 6, anchor: end));
      expect(step(LogicalKeyboardKey.space, from: 6), (page: 6, anchor: end));
    });

    test('going back from the first page shown goes to its top', () {
      expect(step(LogicalKeyboardKey.pageUp, from: 2), (page: 2, anchor: top));
      expect(
        step(LogicalKeyboardKey.space, from: 2, shift: true),
        (page: 2, anchor: top),
      );
    });

    test('is null for any other key', () {
      expect(step(LogicalKeyboardKey.arrowDown, from: 2), isNull);
      expect(step(LogicalKeyboardKey.home, from: 4), isNull);
    });

    group('with every page shown', () {
      ({int page, PdfPageAnchor anchor})? stepAll(
        LogicalKeyboardKey key, {
        required int from,
        bool shift = false,
      }) =>
          pagingStep(
            key,
            shiftPressed: shift,
            shown: null,
            pageCount: 5,
            from: from,
          );

      test('Page Down onto the last page goes to its top', () {
        expect(
          stepAll(LogicalKeyboardKey.pageDown, from: 4),
          (page: 5, anchor: top),
        );
      });

      test('Page Up and Shift+Space go to the top of the previous page', () {
        expect(
          stepAll(LogicalKeyboardKey.pageUp, from: 5),
          (page: 4, anchor: top),
        );
        expect(
          stepAll(LogicalKeyboardKey.space, from: 2, shift: true),
          (page: 1, anchor: top),
        );
      });

      test('going on from the last page goes to its end', () {
        expect(
          stepAll(LogicalKeyboardKey.pageDown, from: 5),
          (page: 5, anchor: end),
        );
      });
    });
  });

  group('menuPage', () {
    test("is the selection's page for a menu over the selection", () {
      // Such a menu acts on the selection wherever it shows: pdfrx puts one
      // it opens by itself above and left of the selection, where another
      // page may lie.
      expect(
        menuPage(
          menuFor: PdfViewerPart.selectedText,
          selectionPage: 3,
          pageAtAnchor: 2,
        ),
        3,
      );
    });

    test('is the page at the anchor for any other menu', () {
      expect(
        menuPage(
          menuFor: PdfViewerPart.nonSelectedText,
          selectionPage: 3,
          pageAtAnchor: 2,
        ),
        2,
      );
      expect(
        menuPage(
          menuFor: PdfViewerPart.background,
          selectionPage: null,
          pageAtAnchor: null,
        ),
        isNull,
      );
    });

    test('is the page at the anchor when the selection has no page', () {
      expect(
        menuPage(
          menuFor: PdfViewerPart.selectedText,
          selectionPage: null,
          pageAtAnchor: 2,
        ),
        2,
      );
    });
  });

  group('joinPageTexts', () {
    test('puts a line break between pages', () {
      expect(
        joinPageTexts(['Nothing was found on site.', '3', 'Hollins Lane']),
        'Nothing was found on site.\n3\nHollins Lane',
      );
    });

    test('is the text of a single page as it is', () {
      expect(joinPageTexts(['one\ntwo']), 'one\ntwo');
    });
  });

  group('copyPageTexts', () {
    const source = 'report.pdf';
    const pages = ['Nothing was found on site.', 'Hollins Lane'];
    late MemorySink sink;
    late List<MethodCall> clipboardCalls;

    /// Answers the clipboard's platform calls with [answer].
    void clipboardAnswers(
      WidgetTester tester,
      Future<Object?> Function(MethodCall call) answer,
    ) {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) {
        clipboardCalls.add(call);
        return answer(call);
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
    }

    setUp(() {
      clipboardCalls = [];
      sink = MemorySink();
      LogManager.instance.addSink(sink);
    });

    tearDown(LogManager.instance.reset);

    testWidgets('puts the joined pages on the clipboard', (tester) async {
      clipboardAnswers(tester, (_) async => null);

      final copied = await copyPageTexts(() async => pages, source: source);

      expect(copied, isTrue);
      expect(clipboardCalls.single.method, 'Clipboard.setData');
      expect(
        clipboardCalls.single.arguments,
        {'text': joinPageTexts(pages)},
      );
      expect(sink.records, isEmpty);
    });

    testWidgets('logs a failed write without the selected text',
        (tester) async {
      clipboardAnswers(
        tester,
        (_) async => throw PlatformException(code: 'copy_fail'),
      );

      final copied = await copyPageTexts(() async => pages, source: source);

      expect(copied, isFalse);
      final record = sink.records.single;
      expect(record.level, LogLevel.warning);
      expect(record.error, isNull);
      expect(record.stackTrace, isNotNull);
      expect(record.attributes, {
        'source': source,
        'pages': 2,
        'failure': 'PlatformException',
      });
      expect(record.message, isNot(contains('Hollins')));
    });

    testWidgets('logs a failed read of the selection', (tester) async {
      clipboardAnswers(tester, (_) async => null);

      final copied = await copyPageTexts(
        () async => throw StateError('selection'),
        source: source,
      );

      expect(copied, isFalse);
      expect(clipboardCalls, isEmpty);
      expect(sink.records.single.attributes, {
        'source': source,
        'failure': 'StateError',
      });
    });
  });

  group('takesSelectAll', () {
    test('takes Cmd/Ctrl+A where the document forbids copying', () {
      expect(
        takesSelectAll(
          LogicalKeyboardKey.keyA,
          commandPressed: true,
          copyAllowed: false,
        ),
        isTrue,
      );
    });

    test('leaves Cmd/Ctrl+A to select all where copying is allowed', () {
      expect(
        takesSelectAll(
          LogicalKeyboardKey.keyA,
          commandPressed: true,
          copyAllowed: true,
        ),
        isFalse,
      );
    });

    test('leaves A alone without Cmd or Ctrl', () {
      expect(
        takesSelectAll(
          LogicalKeyboardKey.keyA,
          commandPressed: false,
          copyAllowed: false,
        ),
        isFalse,
      );
    });

    test('leaves other keys alone', () {
      expect(
        takesSelectAll(
          LogicalKeyboardKey.keyC,
          commandPressed: true,
          copyAllowed: false,
        ),
        isFalse,
      );
    });
  });

  group('textMenuFor', () {
    ({String? note, List<PdfMenuItem> items})? menu({
      bool hasSelection = true,
      bool canAskAbout = true,
      bool selectingAll = false,
      bool copyAllowed = true,
      int? pressedPage = 1,
      Set<int> textlessPages = const {2},
      int pageCount = 3,
      Set<int> paragraphPages = const {},
    }) =>
        textMenuFor(
          hasSelection: hasSelection,
          canAskAbout: canAskAbout,
          selectingAll: selectingAll,
          copyAllowed: copyAllowed,
          pressedPage: pressedPage,
          textlessPages: textlessPages,
          pageCount: pageCount,
          paragraphPages: paragraphPages,
        );

    Matcher isMenu(String? note, List<PdfMenuItem> items) =>
        isA<({String? note, List<PdfMenuItem> items})>()
            .having((m) => m.note, 'note', note)
            .having((m) => m.items, 'items', items);

    const noTextHere = 'This page has no text to select.';
    const noTextAnywhere = 'There is no text to select.';
    const tapHint = 'Tap a paragraph to read its scanned text.';

    test('offers Ask about this, Copy and Select all over a selection', () {
      expect(
        menu(),
        isMenu(
          null,
          [PdfMenuItem.askAbout, PdfMenuItem.copy, PdfMenuItem.selectAll],
        ),
      );
    });

    test('offers only Select all with nothing selected', () {
      expect(
        menu(hasSelection: false),
        isMenu(null, [PdfMenuItem.selectAll]),
      );
    });

    test('offers no Ask about this when nothing asks', () {
      expect(
        menu(canAskAbout: false),
        isMenu(null, [PdfMenuItem.copy, PdfMenuItem.selectAll]),
      );
    });

    test('offers no Select all while everything is selected', () {
      expect(
        menu(selectingAll: true),
        isMenu(null, [PdfMenuItem.askAbout, PdfMenuItem.copy]),
      );
    });

    test('is null with nothing to offer', () {
      expect(menu(hasSelection: false, selectingAll: true), isNull);
    });

    test('offers the items when pressed off the pages', () {
      expect(
        menu(pressedPage: null, hasSelection: false),
        isMenu(null, [PdfMenuItem.selectAll]),
      );
    });

    test('is only a note on a textless page, a selection elsewhere or not', () {
      // Each item would act only on other pages' text, out of sight.
      expect(menu(pressedPage: 2), isMenu(noTextHere, const []));
      expect(
        menu(pressedPage: 2, hasSelection: false),
        isMenu(noTextHere, const []),
      );
    });

    test('tells how to read a textless page that has paragraphs', () {
      expect(
        menu(pressedPage: 2, paragraphPages: {2}),
        isMenu('$noTextHere $tapHint', const []),
      );
    });

    test('gives no hint for paragraphs only on other pages', () {
      expect(
        menu(pressedPage: 2, paragraphPages: {3}),
        isMenu(noTextHere, const []),
      );
    });

    test('says a document with no text has none, wherever it is pressed', () {
      expect(
        menu(textlessPages: {1, 2, 3}),
        isMenu(noTextAnywhere, const []),
      );
      expect(
        menu(textlessPages: {1, 2, 3}, pressedPage: null),
        isMenu(noTextAnywhere, const []),
      );
    });

    test('tells how to read a document with no text, on a page with paragraphs',
        () {
      expect(
        menu(textlessPages: {1, 2, 3}, pressedPage: 1, paragraphPages: {1}),
        isMenu('$noTextAnywhere $tapHint', const []),
      );
    });

    test('says nothing of text before the pages are counted', () {
      expect(
        menu(textlessPages: const {}, pageCount: 0, hasSelection: false),
        isMenu(null, [PdfMenuItem.selectAll]),
      );
    });

    test('says a PDF that forbids copying allows none', () {
      expect(
        menu(copyAllowed: false, hasSelection: false),
        isMenu("This PDF doesn't allow copying its text.", const []),
      );
    });

    test('says a textless page has no text, in a PDF that forbids copying', () {
      expect(
        menu(copyAllowed: false, hasSelection: false, pressedPage: 2),
        isMenu(noTextHere, const []),
      );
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
        await show(tester, note: 'This page has no text to select.');

        final note = tester.element(
          find.text('This page has no text to select.'),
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
