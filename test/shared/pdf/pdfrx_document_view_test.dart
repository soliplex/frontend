import 'package:flutter/cupertino.dart' show CupertinoButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, MethodCall, PlatformException, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart'
    show
        PdfDest,
        PdfDestCommand,
        PdfPage,
        PdfPageRotation,
        PdfPageText,
        PdfRect,
        PdfTextDirection,
        PdfTextSelectionAnchor,
        PdfTextSelectionAnchorType,
        PdfTextSelectionPoint,
        PdfTextSelectionRange,
        PdfViewerTextSelectionAnchorHandleState;
import 'package:soliplex_design/soliplex_design.dart' show PaperHighlights;
import 'package:soliplex_frontend/src/shared/pdf/pdf_document_view.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_toc.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdfrx_document_view.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

/// A page [width] by [height] points as shown, turned by [rotation].
class _Page extends Fake implements PdfPage {
  _Page(this.width, this.height, [this.rotation = PdfPageRotation.none]);

  @override
  final double width;
  @override
  final double height;
  @override
  final PdfPageRotation rotation;
}

PdfPassageBox _box(int page, double left, double top) => PdfPassageBox(
      page: page,
      left: left,
      top: top,
      right: left + 100,
      bottom: top - 50,
    );

/// Page [page]'s text: each of [chars] in the box at the same index of
/// [rects].
PdfPageText _text(String chars, List<PdfRect> rects, {int page = 1}) =>
    PdfPageText(
      pageNumber: page,
      fullText: chars,
      charRects: rects,
      fragments: const [],
    );

/// Boxes for [count] characters side by side from [left], each 6 points wide
/// and 10 tall, on the row whose bottom is [bottom].
List<PdfRect> _row(int count, {required double left, double bottom = 100}) => [
      for (var i = 0; i < count; i++)
        PdfRect(left + 6 * i, bottom + 10, left + 6 * (i + 1), bottom),
    ];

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

  group('scrollProgressIn', () {
    test('runs from 0 at the top to 1 at the end', () {
      Rect at(double top) => Rect.fromLTWH(0, top, 600, 800);
      expect(scrollProgressIn(view: at(0), documentHeight: 4800), 0);
      expect(scrollProgressIn(view: at(2000), documentHeight: 4800), 0.5);
      expect(scrollProgressIn(view: at(4000), documentHeight: 4800), 1);
    });

    test('stays within 0 and 1 past either end', () {
      Rect at(double top) => Rect.fromLTWH(0, top, 600, 800);
      expect(scrollProgressIn(view: at(-50), documentHeight: 4800), 0);
      expect(scrollProgressIn(view: at(4100), documentHeight: 4800), 1);
    });

    test('is null while the whole document fits in the view', () {
      const view = Rect.fromLTWH(0, 0, 600, 800);
      expect(scrollProgressIn(view: view, documentHeight: 700), isNull);
      // Exactly as tall: no travel, which would divide by zero.
      expect(scrollProgressIn(view: view, documentHeight: 800), isNull);
    });
  });

  group('readingLineBelowTop', () {
    test('is 48 pixels in a view with room for them', () {
      expect(readingLineBelowTop(const Size(800, 600), zoom: 1), 48);
    });

    test('is a quarter of the shorter side in a small view', () {
      expect(readingLineBelowTop(const Size(300, 120), zoom: 1), 30);
    });

    test('is in layout units, which the zoom scales', () {
      expect(readingLineBelowTop(const Size(800, 600), zoom: 2), 24);
    });
  });

  group('readingLineDest', () {
    // A US Letter page laid out 1224 units wide: 2 units a point.
    final pages = [_Page(612, 792), _Page(612, 792), _Page(306, 396)];
    const layouts = [
      Rect.fromLTWH(0, 0, 1224, 1584),
      Rect.fromLTWH(0, 1600, 1224, 1584),
      // Half the size in points, laid out as wide: 4 units a point.
      Rect.fromLTWH(0, 3200, 1224, 1584),
    ];

    PdfDest dest(int page, double? top, {double? left}) => readingLineDest(
          page,
          top,
          left: left,
          pages: pages,
          pageLayouts: layouts,
          lineBelowTop: 48,
        );

    test('puts the place the line in from the left and down from the top', () {
      // 48 units at 2 units a point is 24 points; PDF y runs up the page.
      final at = dest(2, 700, left: 72);
      expect(at.pageNumber, 2);
      expect(at.command, PdfDestCommand.xyz);
      expect(at.params, [48, 724, null]);
    });

    test("measures the line at the page's own scale", () {
      expect(dest(3, 300, left: 100).params, [88, 312, null]);
    });

    test("takes a null top as the page's top and a null left as its edge", () {
      expect(dest(2, null).params, [-24, 816, null]);
    });

    test('goes to the nearest page of the document from one outside it', () {
      final past = dest(9, null);
      expect(past.pageNumber, 3);
      expect(past.params, [-12, 408, null]);
      expect(dest(0, null).pageNumber, 1);
    });
  });

  group('pageAtLine', () {
    // Pages 800 tall, 10 apart; page 3 hidden, laid flat where page 4
    // starts, as OnlyPagesLayout does.
    const layouts = [
      Rect.fromLTWH(0, 0, 600, 800),
      Rect.fromLTWH(0, 810, 600, 800),
      Rect.fromLTWH(0, 1620, 0, 0),
      Rect.fromLTWH(0, 1620, 600, 800),
    ];

    test('is the page the line crosses', () {
      expect(pageAtLine(layouts, 400), 1);
      expect(pageAtLine(layouts, 1000), 2);
    });

    test('is the page below when the line falls in the gap above it', () {
      expect(pageAtLine(layouts, 805), 2);
    });

    test('skips a hidden page', () {
      expect(pageAtLine(layouts, 1615), 4);
      expect(pageAtLine(layouts, 1620), 4);
    });

    test('is the last page shown when the line is past them all', () {
      expect(pageAtLine(layouts, 5000), 4);
    });

    test('is null with no page shown', () {
      expect(pageAtLine(const [Rect.fromLTWH(0, 0, 0, 0)], 10), isNull);
    });
  });

  group('readView', () {
    // Three pages 800 tall, 792 points each, 20 apart; a view 500 tall.
    const layouts = [
      Rect.fromLTWH(0, 0, 600, 800),
      Rect.fromLTWH(0, 820, 600, 800),
      Rect.fromLTWH(0, 1640, 600, 800),
    ];
    const entry = PdfTocEntry(title: '2 Method', page: 2, top: 400);

    ({PdfViewStatus status, PdfTocJump? jump}) read(
      Rect view, {
      PdfTocJump? jumpedTo,
    }) {
      final read = readView(
        pageLayouts: layouts,
        pageHeights: const [792, 792, 792],
        view: view,
        documentHeight: 2440,
        lineBelowTop: 48,
        jumpedTo: jumpedTo,
        settled: false,
      );
      return (
        status: read.update(const PdfViewStatus(pageCount: 3)),
        jump: read.jump,
      );
    }

    test('reads the page, the position on the line and the progress', () {
      final after = read(const Rect.fromLTWH(0, 970, 600, 500));

      expect(after.status.pageNumber, 2);
      expect(after.status.pageCount, 3);
      // The line, 48 below the view's top at 970, is 198 down page 2.
      expect(after.status.readingPosition!.page, 2);
      expect(
          after.status.readingPosition!.top, closeTo(792 - 198 * 0.99, 1e-9));
      expect(after.status.scrollProgress, closeTo(970 / 1940, 1e-9));
      expect(after.status.jumpedTo, isNull);
      expect(after.jump, isNull);
    });

    test('reads the page under the line, not the one most in view', () {
      // Page 2 runs 820 to 1620, page 3 1640 to 2440: from 1500, page 3 is
      // nearly all in view, but the line, at 1548, is on page 2.
      final after = read(const Rect.fromLTWH(0, 1500, 600, 900));

      expect(after.status.pageNumber, 2);
      expect(after.status.readingPosition!.page, 2);
    });

    test("reads the last page at the document's end", () {
      // Pages 2 and 3 both whole in view, the view's bottom at the end.
      final after = read(const Rect.fromLTWH(0, 820, 600, 1620));

      expect(after.status.pageNumber, 3);
      expect(after.status.readingPosition!.page, 3);
    });

    test('names the entry of a jump still landing', () {
      final after = read(
        const Rect.fromLTWH(0, 970, 600, 500),
        jumpedTo: (entry: entry, view: null),
      );

      expect(after.status.jumpedTo, same(entry));
      expect(after.jump?.entry, same(entry));
    });
  });

  group('linkDestInDocument', () {
    late MemorySink sink;

    setUp(() {
      sink = MemorySink();
      LogManager.instance.addSink(sink);
    });

    tearDown(LogManager.instance.reset);

    PdfDest to(int page) => PdfDest(page, PdfDestCommand.fit, null);

    test('is true for a page of the document, logging nothing', () {
      expect(linkDestInDocument(to(1), pageCount: 4, source: 'r.pdf'), isTrue);
      expect(linkDestInDocument(to(4), pageCount: 4, source: 'r.pdf'), isTrue);
      expect(sink.records, isEmpty);
    });

    test('is false for no page of the document, logging the page', () {
      // PDFium gives a destination it can't resolve as page 0.
      expect(linkDestInDocument(to(0), pageCount: 4, source: 'r.pdf'), isFalse);
      expect(linkDestInDocument(to(5), pageCount: 4, source: 'r.pdf'), isFalse);

      expect(sink.records, hasLength(2));
      for (final record in sink.records) {
        expect(record.level, LogLevel.warning);
        expect(record.message, 'PDF link leads to a page the document lacks');
      }
      expect(
        [for (final record in sink.records) record.attributes],
        [
          {'source': 'r.pdf', 'page': 0, 'pageCount': 4},
          {'source': 'r.pdf', 'page': 5, 'pageCount': 4},
        ],
      );
    });
  });

  group('destPlace', () {
    ({double? left, double? top}) place(
      PdfDestCommand command,
      List<double?> params,
    ) =>
        destPlace(PdfDest(3, command, params));

    test('takes the left and top a destination names', () {
      expect(place(PdfDestCommand.xyz, [72, 700, 0]), (left: 72, top: 700));
      expect(place(PdfDestCommand.fitH, [512]), (left: null, top: 512));
      expect(place(PdfDestCommand.fitBH, [300]), (left: null, top: 300));
      expect(place(PdfDestCommand.fitV, [90]), (left: 90, top: null));
      expect(place(PdfDestCommand.fitBV, [90]), (left: 90, top: null));
    });

    test("takes a FitR rectangle's top-left corner", () {
      // FitR names left, bottom, right, top.
      expect(
        place(PdfDestCommand.fitR, [40, 100, 300, 420]),
        (left: 40, top: 420),
      );
    });

    test('names no place for a whole page, or a value left out', () {
      expect(place(PdfDestCommand.fit, []), (left: null, top: null));
      expect(place(PdfDestCommand.fitB, []), (left: null, top: null));
      expect(place(PdfDestCommand.xyz, [72]), (left: 72, top: null));
      expect(place(PdfDestCommand.xyz, [null, null]), (left: null, top: null));
    });
  });

  group('passagePlace', () {
    final pages = [_Page(600, 800), _Page(600, 800)];

    test("goes to the top-left corner of its first page's anchor", () {
      final passage = PdfPassage(
        anchor: [_box(2, 120, 500), _box(2, 80, 700), _box(1, 10, 10)],
        context: [_box(1, 10, 790)],
      );

      expect(passagePlace(passage, pages), (page: 1, left: 10, top: 10));
      expect(
        passagePlace(PdfPassage(anchor: passage.anchor.sublist(0, 2)), pages),
        (page: 2, left: 80, top: 700),
      );
    });

    test('goes to its context when it has no anchor', () {
      final passage = PdfPassage(anchor: const [], context: [_box(2, 50, 400)]);

      expect(passagePlace(passage, pages), (page: 2, left: 50, top: 400));
    });

    test('measures the place on the page as shown, turned', () {
      // Turned a quarter clockwise, the 600 by 800 page shows 800 by 600;
      // the box's bottom edge, 650 up the page, shows as its left.
      final turned = [_Page(800, 600, PdfPageRotation.clockwise90)];
      final passage = PdfPassage(anchor: [_box(1, 100, 700)]);

      expect(passagePlace(passage, turned), (page: 1, left: 650, top: 500));
    });

    test('is null for a passage with no boxes', () {
      expect(passagePlace(const PdfPassage(anchor: []), pages), isNull);
    });
  });

  group('lineAround', () {
    // Each box covers "cd", at 28 to 40 unless the text puts it elsewhere.
    const cd = PdfRect(28, 110, 40, 100);

    test('reaches back through the words before the box to the line start', () {
      final text = _text('ab cd', _row(5, left: 10));

      expect(lineAround(cd, text), const PdfRect(10, 110, 40, 100));
    });

    test('stops at a line break', () {
      final text = _text('ab\ncd', _row(5, left: 10));

      expect(lineAround(cd, text), cd);
    });

    test('stops at a character on another row', () {
      final text = _text(
        'abcd',
        [..._row(2, left: 10, bottom: 120), ..._row(2, left: 28)],
      );

      expect(lineAround(cd, text), cd);
    });

    test('stops at a gap wider than a character is tall, a column gutter', () {
      const box = PdfRect(40, 110, 52, 100);
      // 18 points between "b" and "c", characters 10 tall.
      final text = _text('abcd', [..._row(2, left: 10), ..._row(2, left: 40)]);

      expect(lineAround(box, text), box);
    });

    test('measures a gap between the characters either side of its spaces', () {
      const box = PdfRect(80, 110, 92, 100);
      // pdfrx gives the spaces boxes that fill the 58 point gap.
      final text = _text('ab  cd', [
        ..._row(2, left: 10),
        const PdfRect(22, 110, 51, 100),
        const PdfRect(51, 110, 80, 100),
        ..._row(2, left: 80),
      ]);

      expect(lineAround(box, text), box);
    });

    test('is the box itself when only spaces lie in it', () {
      const box = PdfRect(30, 110, 70, 100);
      final text = _text('ab  cd', [
        ..._row(2, left: 10),
        const PdfRect(22, 110, 51, 100),
        const PdfRect(51, 110, 80, 100),
        ..._row(2, left: 80),
      ]);

      expect(lineAround(box, text), box);
    });
  });

  group('selectionOnPage', () {
    PdfPageText page(int number) =>
        _text('abcdefghij', _row(10, left: 10), page: number);

    PdfTextSelectionRange ends(
            PdfPageText a, int aIndex, PdfPageText b, int bIndex) =>
        PdfTextSelectionRange.fromPoints(
          PdfTextSelectionPoint(a, aIndex),
          PdfTextSelectionPoint(b, bIndex),
        );

    ({int page, int start, int end})? on(
      PdfTextSelectionRange ends,
      int pageNumber, {
      PdfPageText? whole,
    }) {
      final range =
          selectionOnPage(ends, pageNumber, wholePageText: () => whole);
      return range == null
          ? null
          : (page: range.pageNumber, start: range.start, end: range.end);
    }

    group('over one page', () {
      test('runs from one end to the other, the last character included', () {
        final selection = ends(page(2), 7, page(2), 3);

        expect(on(selection, 2), (page: 2, start: 3, end: 8));
      });

      test('is null on any other page', () {
        final selection = ends(page(2), 3, page(2), 7);

        expect(on(selection, 1, whole: page(1)), isNull);
        expect(on(selection, 3, whole: page(3)), isNull);
      });
    });

    group('over several pages', () {
      final selection = ends(page(1), 3, page(3), 2);

      test('runs the first page from the start index to the end of its text',
          () {
        expect(on(selection, 1), (page: 1, start: 3, end: 10));
      });

      test('runs the last page from its start to the end index, included', () {
        expect(on(selection, 3), (page: 3, start: 0, end: 3));
      });

      test('covers the whole text of a page in between', () {
        expect(on(selection, 2, whole: page(2)), (page: 2, start: 0, end: 10));
      });

      test('is null on a page outside the selection', () {
        expect(on(selection, 4, whole: page(4)), isNull);
      });

      test('is null on a page in between whose text is not loaded', () {
        expect(on(selection, 2), isNull);
      });
    });
  });

  group('selectionHandle', () {
    final text = _text('a', _row(1, left: 10));
    final blue = PaperHighlights.selection.withValues(alpha: 1);

    Future<RenderObject> pumpHandle(
      WidgetTester tester, {
      PdfTextDirection direction = PdfTextDirection.ltr,
      PdfTextSelectionAnchorType end = PdfTextSelectionAnchorType.a,
      PdfViewerTextSelectionAnchorHandleState state =
          PdfViewerTextSelectionAnchorHandleState.normal,
    }) async {
      final anchor = PdfTextSelectionAnchor(Rect.zero, direction, end, text, 0);
      await tester.pumpWidget(
        Center(
          child: Builder(
            builder: (context) => selectionHandle(context, anchor, state)!,
          ),
        ),
      );
      return tester.renderObject(find.byType(CustomPaint));
    }

    testWidgets('fills opaque in the selection blue, outlined in white',
        (tester) async {
      final handle = await pumpHandle(tester);

      expect(
        handle,
        paints
          ..path(style: PaintingStyle.fill, color: blue)
          ..path(
            style: PaintingStyle.stroke,
            strokeWidth: 1.5,
            color: const Color(0xFFFFFFFF),
          ),
      );
    });

    testWidgets('casts a shadow at rest and under the pointer', (tester) async {
      for (final state in [
        PdfViewerTextSelectionAnchorHandleState.normal,
        PdfViewerTextSelectionAnchorHandleState.hover,
      ]) {
        final handle = await pumpHandle(tester, state: state);

        expect(handle, paintsExactlyCountTimes(#drawShadow, 1));
      }
    });

    testWidgets('casts no shadow while dragged', (tester) async {
      final handle = await pumpHandle(
        tester,
        state: PdfViewerTextSelectionAnchorHandleState.dragging,
      );

      expect(handle, paintsExactlyCountTimes(#drawShadow, 0));
    });

    // Each handle fills the corner of its 30 px square that points at the
    // selected text, as pdfrx's own do.
    for (final (direction, end, filled, empty) in [
      (
        PdfTextDirection.ltr,
        PdfTextSelectionAnchorType.a,
        const Offset(28, 28),
        const Offset(2, 2),
      ),
      (
        PdfTextDirection.ltr,
        PdfTextSelectionAnchorType.b,
        const Offset(2, 2),
        const Offset(28, 28),
      ),
      (
        PdfTextDirection.rtl,
        PdfTextSelectionAnchorType.a,
        const Offset(2, 28),
        const Offset(28, 2),
      ),
      (
        PdfTextDirection.rtl,
        PdfTextSelectionAnchorType.b,
        const Offset(28, 2),
        const Offset(2, 28),
      ),
    ]) {
      testWidgets('points the ${end.name} end of ${direction.name} text',
          (tester) async {
        final handle = await pumpHandle(tester, direction: direction, end: end);

        expect(
          handle,
          paints
            ..path(
              style: PaintingStyle.fill,
              includes: [filled],
              excludes: [empty],
            ),
        );
      });
    }

    testWidgets('fills the whole square for text of unknown direction',
        (tester) async {
      final handle = await pumpHandle(
        tester,
        direction: PdfTextDirection.unknown,
      );

      expect(
        handle,
        paints
          ..path(
            style: PaintingStyle.fill,
            includes: const [Offset(2, 2), Offset(28, 28)],
          ),
      );
    });
  });

  group('pagingStep', () {
    const shown = {2, 4, 6};
    // The heights it names: a page's top, and its bottom edge.
    const top = null;
    const end = 0.0;

    ({int page, double? top})? step(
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
      expect(step(LogicalKeyboardKey.pageDown, from: 2), (page: 4, top: top));
      expect(step(LogicalKeyboardKey.space, from: 4), (page: 6, top: top));
    });

    test('Page Up and Shift+Space go to the top of the previous page shown',
        () {
      expect(step(LogicalKeyboardKey.pageUp, from: 6), (page: 4, top: top));
      expect(
        step(LogicalKeyboardKey.space, from: 4, shift: true),
        (page: 2, top: top),
      );
    });

    test('going on from the last page shown goes to its end', () {
      expect(step(LogicalKeyboardKey.pageDown, from: 6), (page: 6, top: end));
      expect(step(LogicalKeyboardKey.space, from: 6), (page: 6, top: end));
    });

    test('going back from the first page shown goes to its top', () {
      expect(step(LogicalKeyboardKey.pageUp, from: 2), (page: 2, top: top));
      expect(
        step(LogicalKeyboardKey.space, from: 2, shift: true),
        (page: 2, top: top),
      );
    });

    test('is null for any other key', () {
      expect(step(LogicalKeyboardKey.arrowDown, from: 2), isNull);
      expect(step(LogicalKeyboardKey.home, from: 4), isNull);
    });

    group('with every page shown', () {
      ({int page, double? top})? stepAll(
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
          (page: 5, top: top),
        );
      });

      test('Page Up and Shift+Space go to the top of the previous page', () {
        expect(
          stepAll(LogicalKeyboardKey.pageUp, from: 5),
          (page: 4, top: top),
        );
        expect(
          stepAll(LogicalKeyboardKey.space, from: 2, shift: true),
          (page: 1, top: top),
        );
      });

      test('going on from the last page goes to its end', () {
        expect(
          stepAll(LogicalKeyboardKey.pageDown, from: 5),
          (page: 5, top: end),
        );
      });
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
      bool overSelection = false,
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
          overSelection: overSelection,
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

    test('offers the items over a selection that starts on a textless page',
        () {
      // A stray page number on a scanned page counts as no text, yet can be
      // selected.
      expect(
        menu(overSelection: true, pressedPage: 2),
        isMenu(
          null,
          [PdfMenuItem.askAbout, PdfMenuItem.copy, PdfMenuItem.selectAll],
        ),
      );
    });

    test('offers the items over a selection in a document with no text', () {
      expect(
        menu(overSelection: true, textlessPages: {1, 2, 3}),
        isMenu(
          null,
          [PdfMenuItem.askAbout, PdfMenuItem.copy, PdfMenuItem.selectAll],
        ),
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
