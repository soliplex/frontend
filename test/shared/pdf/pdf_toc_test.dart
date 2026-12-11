import 'dart:async';
import 'dart:math';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_toc.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_toc_panel.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdfrx_document_view.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

PdfOutlineNode _node(
  String title,
  PdfDest? dest, [
  List<PdfOutlineNode> children = const [],
]) =>
    PdfOutlineNode(title: title, dest: dest, children: children);

/// Stands in for pdfrx's document: its [pages] list is replaced page by page
/// as pages load, each load announced on [events], as pdfrx's progressive
/// loading does.
class _TaggedDocument extends Fake implements PdfDocument {
  final _events = StreamController<PdfDocumentEvent>.broadcast();

  @override
  final List<PdfPage> pages = [];

  @override
  Stream<PdfDocumentEvent> get events => _events.stream;

  /// Called on each page's read, before it answers.
  void Function()? onRead;

  /// Adds a page tagging [roots], or, with null, of a document not tagged;
  /// with [loaded] false, a placeholder for pdfrx to load.
  void add(List<PdfStructElement>? roots, {bool loaded = true}) =>
      pages.add(_TaggedPage(this, pages.length + 1, roots, isLoaded: loaded));

  /// Replaces placeholder [pageNumber] with its loaded page.
  void load(int pageNumber) {
    final placeholder = pages[pageNumber - 1] as _TaggedPage;
    final page =
        _TaggedPage(this, pageNumber, placeholder.roots, isLoaded: true);
    pages[pageNumber - 1] = page;
    _events.add(
      PdfDocumentPageStatusChangedEvent(
        this,
        changes: {pageNumber: PdfPageStatusChange.modified(page: page)},
      ),
    );
  }
}

class _TaggedPage extends Fake implements PdfPage, PdfPageStructTreeSource {
  _TaggedPage(
    this.document,
    this.pageNumber,
    this.roots, {
    required this.isLoaded,
  });

  @override
  final _TaggedDocument document;
  @override
  final int pageNumber;
  final List<PdfStructElement>? roots;
  @override
  final bool isLoaded;

  /// As pdfrx's own pages: a placeholder can't be read.
  @override
  Future<PdfPageStructTree?> loadStructTree({
    PdfStructDetail detail = PdfStructDetail.textAndRects,
  }) async {
    if (!isLoaded) throw StateError('Page is not available');
    document.onRead?.call();
    final roots = this.roots;
    return roots == null ? null : PdfPageStructTree(pageNumber, roots);
  }
}

PdfStructContent _text(String text, {List<PdfRect>? rects}) =>
    PdfStructContent(PdfStructResolved([PdfStructRun(text, rects: rects)]));

void main() {
  group('tocEntriesFromOutline', () {
    test('keeps titles, pages and nesting', () {
      final entries =
          tocEntriesFromOutline(pageCount: 4, source: 'report.pdf', [
        _node('1 Introduction', const PdfDest(1, PdfDestCommand.fit, null), [
          _node('1.1 Scope', const PdfDest(2, PdfDestCommand.fit, null)),
        ]),
        _node('2 Method', const PdfDest(4, PdfDestCommand.fit, null)),
      ]);

      expect(entries, const [
        PdfTocEntry(
          title: '1 Introduction',
          page: 1,
          children: [PdfTocEntry(title: '1.1 Scope', page: 2)],
        ),
        PdfTocEntry(title: '2 Method', page: 4),
      ]);
    });

    test('takes the height its destination names', () {
      final entries =
          tocEntriesFromOutline(pageCount: 4, source: 'report.pdf', [
        _node('XYZ', const PdfDest(3, PdfDestCommand.xyz, [72, 700, 0])),
      ]);

      expect(entries.single.top, 700);
    });

    test('drops a node that leads nowhere, keeping its children', () {
      final entries =
          tocEntriesFromOutline(pageCount: 4, source: 'report.pdf', [
        _node('Part I', null, [
          _node('Chapter 1', const PdfDest(2, PdfDestCommand.fit, null)),
        ]),
        _node('   ', const PdfDest(3, PdfDestCommand.fit, null), [
          _node('Chapter 2', const PdfDest(4, PdfDestCommand.fit, null)),
        ]),
      ]);

      expect(entries.map((e) => e.title), ['Chapter 1', 'Chapter 2']);
    });

    test('drops a node that leads to no page of the document', () {
      // PDFium gives a destination it can't resolve as page 0.
      final entries =
          tocEntriesFromOutline(pageCount: 4, source: 'report.pdf', [
        _node('Unresolved', const PdfDest(0, PdfDestCommand.fit, null), [
          _node('Chapter 1', const PdfDest(2, PdfDestCommand.fit, null)),
        ]),
        _node('Past the end', const PdfDest(5, PdfDestCommand.fit, null)),
        _node('Last page', const PdfDest(4, PdfDestCommand.fit, null)),
      ]);

      expect(entries.map((e) => e.title), ['Chapter 1', 'Last page']);
    });

    test('logs the pages of nodes that lead to no page of the document', () {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(LogManager.instance.reset);

      tocEntriesFromOutline(pageCount: 4, source: 'report.pdf', [
        _node('Unresolved', const PdfDest(0, PdfDestCommand.fit, null), [
          _node('Past the end', const PdfDest(5, PdfDestCommand.fit, null)),
        ]),
        _node('Further', const PdfDest(9, PdfDestCommand.fit, null)),
        _node('Again', const PdfDest(5, PdfDestCommand.fit, null)),
        _node('Last page', const PdfDest(4, PdfDestCommand.fit, null)),
      ]);

      final record = sink.records.single;
      expect(record.level, LogLevel.warning);
      expect(
        record.message,
        'PDF outline entries lead to pages the document lacks',
      );
      expect(record.attributes, {
        'source': 'report.pdf',
        'pages': [0, 5, 9],
        'pageCount': 4,
      });
    });

    test('logs nothing when every node leads to a page of the document', () {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(LogManager.instance.reset);

      tocEntriesFromOutline(pageCount: 4, source: 'report.pdf', [
        _node('Part I', null, [
          _node('Chapter 1', const PdfDest(2, PdfDestCommand.fit, null)),
        ]),
      ]);

      expect(sink.records, isEmpty);
    });

    test('trims titles', () {
      final entries =
          tocEntriesFromOutline(pageCount: 4, source: 'report.pdf', [
        _node('  Summary\n', const PdfDest(1, PdfDestCommand.fit, null)),
      ]);

      expect(entries.single.title, 'Summary');
    });
  });

  group('currentTocPath', () {
    const scope = PdfTocEntry(title: '1.1', page: 2, top: 640);
    const results = PdfTocEntry(title: '1.2', page: 2, top: 300);
    const intro = PdfTocEntry(
      title: '1',
      page: 2,
      top: 760,
      children: [scope, results],
    );
    const method = PdfTocEntry(title: '2', page: 4);
    const entries = [intro, method];

    test(
        'is the heading that starts nearest at or above the reading position, '
        'and its parents', () {
      expect(currentTocPath(entries, (page: 2, top: 700)), [intro]);
      expect(currentTocPath(entries, (page: 2, top: 640)), [intro, scope]);
      expect(currentTocPath(entries, (page: 2, top: 500)), [intro, scope]);
      expect(currentTocPath(entries, (page: 2, top: 300)), [intro, results]);
      expect(currentTocPath(entries, (page: 3, top: 792)), [intro, results]);
    });

    test('takes a heading with no height to start its page', () {
      expect(currentTocPath(entries, (page: 4, top: 792)), [method]);
    });

    test('reaches a heading placed higher on its page than its parent', () {
      // A two-column page: the H3 tops the right column, above its H2.
      const higher = PdfTocEntry(title: '4.1', page: 4, top: 700);
      const discussion = PdfTocEntry(
        title: '4',
        page: 4,
        top: 400,
        children: [higher],
      );

      expect(
        currentTocPath([intro, discussion], (page: 4, top: 600)),
        [discussion, higher],
      );
    });

    test('is never a heading whose place is unknown', () {
      const unplaced =
          PdfTocEntry(title: '4.1', page: 4, top: 700, placeUnknown: true);
      const discussion = PdfTocEntry(
        title: '4',
        page: 4,
        top: 700,
        children: [unplaced],
      );

      expect(
        currentTocPath([intro, discussion], (page: 4, top: 700)),
        [discussion],
      );
    });

    test('reaches a heading the view stopped a fraction of a point short of',
        () {
      expect(
        currentTocPath(entries, (page: 2, top: 640.0001)),
        [intro, scope],
      );
    });

    test('is empty before the first heading', () {
      expect(currentTocPath(entries, (page: 1, top: 100)), isEmpty);
      expect(currentTocPath(entries, (page: 2, top: 780)), isEmpty);
    });

    test('is the heading nearest above the reader, whatever the list order',
        () {
      // An outline that lists its annex before its introduction.
      const annex = PdfTocEntry(title: 'Annex', page: 5, top: 700);
      const introduction = PdfTocEntry(title: 'Intro', page: 1, top: 700);

      expect(
        currentTocPath([annex, introduction], (page: 6, top: 400)),
        [annex],
      );
    });

    test('takes the later of two headings that start at the same place', () {
      const chapter = PdfTocEntry(title: 'Chapter 1', page: 3);
      const part = PdfTocEntry(title: 'Part 1', page: 3, children: [chapter]);

      expect(currentTocPath([part], (page: 3, top: 792)), [part, chapter]);
    });

    test('agrees with the nearest start reached, over random trees', () {
      for (var seed = 0; seed < 3000; seed++) {
        final random = Random(seed);
        final entries = randomToc(random);
        final at = (
          page: 1 + random.nextInt(5),
          top: tops[random.nextInt(tops.length)] + random.nextInt(3) - 1.0,
        );

        expect(
          currentTocPath(entries, at),
          nearestReached(entries, at),
          reason: 'seed $seed, at $at',
        );
      }
    });
  });

  group('markedTocPath', () {
    const chapter = PdfTocEntry(title: 'Chapter 1', page: 3);
    const part = PdfTocEntry(title: 'Part 1', page: 3, children: [chapter]);
    const start = (page: 3, top: 792.0);

    test('is the entry jumped to, when another starts at the same place', () {
      expect(markedTocPath([part], jumpedTo: part, at: start), [part]);
      expect(markedTocPath([part], jumpedTo: chapter, at: start), [
        part,
        chapter,
      ]);
    });

    test('is the duplicate jumped to, of two equal entries', () {
      const first = PdfTocEntry(title: 'Summary', page: 2);
      // Not const, which would make it the same object as [first].
      final second = PdfTocEntry(title: 'Summary', page: first.page);
      final entries = [
        first,
        PdfTocEntry(title: 'B', page: 1, children: [second])
      ];

      expect(
        markedTocPath(entries, jumpedTo: first, at: start).single,
        same(first),
      );
      expect(
        markedTocPath(entries, jumpedTo: second, at: start).last,
        same(second),
      );
    });

    test(
        'is the heading before the entry jumped to, when its place is '
        'unknown', () {
      const before = PdfTocEntry(title: '3.2', page: 3, top: 300);
      const alsoUnplaced =
          PdfTocEntry(title: '4.1', page: 4, placeUnknown: true);
      const entries = [
        PdfTocEntry(title: '3', page: 3, top: 700, children: [before]),
        PdfTocEntry(title: '4', page: 4, placeUnknown: true),
      ];
      const nested = [
        PdfTocEntry(title: '3', page: 3, top: 700, children: [before]),
        PdfTocEntry(
          title: '4',
          page: 4,
          placeUnknown: true,
          children: [alsoUnplaced],
        ),
      ];

      expect(
        markedTocPath(entries, jumpedTo: entries.last, at: start),
        [entries.first, before],
      );
      expect(
        markedTocPath(nested, jumpedTo: alsoUnplaced, at: start),
        [nested.first, before],
      );
    });

    test(
        'is the heading the reader is in when nothing placed comes before '
        'the unplaced entry jumped to', () {
      const unplaced = PdfTocEntry(title: '0', page: 3, placeUnknown: true);

      expect(
        markedTocPath([unplaced, part], jumpedTo: unplaced, at: start),
        [part, chapter],
      );
    });

    test('is the heading the reader is in with no jump standing', () {
      expect(markedTocPath([part], jumpedTo: null, at: start), [part, chapter]);
    });

    test('is the heading the reader is in when the entry jumped to is gone',
        () {
      // The Contents reloaded from another source after the jump.
      const elsewhere = PdfTocEntry(title: 'Part 1', page: 3);

      expect(
        markedTocPath([part], jumpedTo: elsewhere, at: start),
        [part, chapter],
      );
    });

    test('is empty with no jump standing and no reading position', () {
      expect(markedTocPath([part], jumpedTo: null, at: null), isEmpty);
    });
  });

  group('currentTocRow', () {
    const leaf = PdfTocEntry(title: '1.1.1', page: 3);
    const section = PdfTocEntry(title: '1.1', page: 2, children: [leaf]);
    const chapter = PdfTocEntry(title: '1', page: 1, children: [section]);
    const path = [chapter, section, leaf];

    test('is the heading the reader is in when every parent is open', () {
      expect(currentTocRow(path, {chapter, section}), leaf);
    });

    test('is the outermost collapsed heading the reader is inside', () {
      expect(currentTocRow(path, {chapter}), section);
      expect(currentTocRow(path, {section}), chapter);
      expect(currentTocRow(path, {}), chapter);
    });

    test('is null before the first heading', () {
      expect(currentTocRow(const [], {chapter}), isNull);
    });
  });

  group('readingPositionIn', () {
    // Pages 800 px tall for 792 points, 10 px apart; page 3 hidden, laid
    // flat where page 4 starts, as OnlyPagesLayout does.
    const layouts = [
      Rect.fromLTWH(0, 0, 600, 800),
      Rect.fromLTWH(0, 810, 600, 800),
      Rect.fromLTWH(0, 1620, 0, 0),
      Rect.fromLTWH(0, 1620, 600, 800),
    ];
    const heights = [792.0, 792.0, 792.0, 792.0];
    const documentHeight = 2430.0;

    ({PdfReadingPosition? position, PdfTocJump? jump}) read(
      Rect view, {
      PdfTocJump? jumpedTo,
      bool settled = false,
      double lineBelowTop = 0,
    }) =>
        readingPositionIn(
          pageLayouts: layouts,
          pageHeights: heights,
          view: view,
          documentHeight: documentHeight,
          lineBelowTop: lineBelowTop,
          jumpedTo: jumpedTo,
          settled: settled,
        );

    PdfReadingPosition? at(Rect view) => read(view).position;

    test("is the point [lineBelowTop] under the view's top edge", () {
      final reading =
          read(const Rect.fromLTWH(0, 1162, 600, 500), lineBelowTop: 48);

      expect(reading.position, (page: 2, top: 396));
    });

    test('is the top of the next page when the line falls between pages', () {
      // The view's top is on page 1; the line, 48 below it, in the gap.
      final reading =
          read(const Rect.fromLTWH(0, 760, 600, 500), lineBelowTop: 48);

      expect(reading.position, (page: 2, top: 792));
    });

    test('passes over a hidden page', () {
      expect(at(const Rect.fromLTWH(0, 1615, 600, 500)), (page: 4, top: 792));
    });

    test("is the view's bottom edge once the view reaches the document's end",
        () {
      // The bottom edge, not the line below the top.
      final reading =
          read(const Rect.fromLTWH(0, 1930, 600, 500), lineBelowTop: 48);

      expect(reading.position, (page: 4, top: 0));
    });

    test("stays on the line for a document the view holds whole", () {
      final reading =
          read(const Rect.fromLTWH(0, 0, 600, 3000), lineBelowTop: 48);

      // 48 px down an 800 px page of 792 points.
      expect(reading.position!.page, 1);
      expect(reading.position!.top, closeTo(744.48, 1e-9));
    });

    test('is null when no page shows', () {
      expect(
        readingPositionIn(
          pageLayouts: const [Rect.fromLTWH(0, 0, 0, 0)],
          pageHeights: const [792],
          view: const Rect.fromLTWH(0, 0, 600, 500),
          documentHeight: 0,
          lineBelowTop: 0,
          jumpedTo: null,
          settled: false,
        ).position,
        isNull,
      );
    });

    // The view at the document's end, where a jump to any heading in the
    // last screen leaves it.
    const atEnd = Rect.fromLTWH(0, 1930, 600, 500);
    const heading = PdfTocEntry(title: 'Annex', page: 4, top: 600);
    const jump = (entry: heading, view: atEnd);

    test('keeps the jump while the view stays where the jump left it', () {
      final reading = read(atEnd, jumpedTo: jump);

      expect(reading.position, (page: 4, top: 0));
      expect(reading.jump, jump);
    });

    test('drops the jump once the view moves', () {
      const moved = Rect.fromLTWH(0, 1210, 600, 500);
      final reading = read(moved, jumpedTo: jump);

      expect(reading.position, (page: 2, top: 396));
      expect(reading.jump, isNull);
    });

    // A jump the view is still animating towards.
    const landing = (entry: heading, view: null);

    test('keeps the jump while it is still landing', () {
      // An animation frame partway down.
      const passing = Rect.fromLTWH(0, 1210, 600, 500);
      final reading = read(passing, jumpedTo: landing);

      expect(reading.position, (page: 2, top: 396));
      expect(reading.jump, landing);
    });

    test('keeps the jump the view settled where it left', () {
      final reading = read(atEnd, jumpedTo: jump, settled: true);

      expect(reading.jump, jump);
    });

    test('drops a jump that the view settled before it landed', () {
      // Another move cancelled the jump's animation.
      const stopped = Rect.fromLTWH(0, 1210, 600, 500);
      final reading = read(stopped, jumpedTo: landing, settled: true);

      expect(reading.position, (page: 2, top: 396));
      expect(reading.jump, isNull);
    });
  });

  group('nestHeadings', () {
    test('nests each heading under the last shallower one', () {
      final entries = nestHeadings(const [
        (level: 1, title: 'Report', page: 1, top: 760),
        (level: 2, title: 'Intro', page: 1, top: 600),
        (level: 3, title: 'Scope', page: 1, top: 400),
        (level: 2, title: 'Method', page: 2, top: null),
        (level: 4, title: 'Deep', page: 2, top: 300),
        (level: 1, title: 'Annex', page: 3, top: 760),
      ]);

      expect(entries, const [
        PdfTocEntry(
          title: 'Report',
          page: 1,
          top: 760,
          children: [
            PdfTocEntry(
              title: 'Intro',
              page: 1,
              top: 600,
              children: [PdfTocEntry(title: 'Scope', page: 1, top: 400)],
            ),
            PdfTocEntry(
              title: 'Method',
              page: 2,
              placeUnknown: true,
              children: [PdfTocEntry(title: 'Deep', page: 2, top: 300)],
            ),
          ],
        ),
        PdfTocEntry(title: 'Annex', page: 3, top: 760),
      ]);
    });

    test('folds a heading with no place into the heading before it', () {
      final entries = nestHeadings(const [
        (level: 1, title: '3', page: 3, top: 700),
        (level: 1, title: '4', page: 4, top: null),
        (level: 1, title: '5', page: 4, top: 500),
        (level: 2, title: '5.1', page: 4, top: 300),
        (level: 2, title: '5.2', page: 4, top: null),
        (level: 2, title: '5.3', page: 4, top: null),
      ]);

      expect(entries, const [
        PdfTocEntry(title: '3', page: 3, top: 700),
        PdfTocEntry(title: '4', page: 4, placeUnknown: true),
        PdfTocEntry(
          title: '5',
          page: 4,
          top: 500,
          children: [
            PdfTocEntry(title: '5.1', page: 4, top: 300),
            PdfTocEntry(title: '5.2', page: 4, top: 300, placeUnknown: true),
            PdfTocEntry(title: '5.3', page: 4, top: 300, placeUnknown: true),
          ],
        ),
      ]);
    });

    test('keeps headings that start deeper than the first at the top', () {
      final entries = nestHeadings(const [
        (level: 2, title: 'A', page: 1, top: null),
        (level: 1, title: 'B', page: 1, top: null),
      ]);

      expect(entries.map((e) => e.title), ['A', 'B']);
    });
  });

  group('taggedHeadings', () {
    test("gives every page's headings, in page order", () async {
      final document = _TaggedDocument()
        ..add([
          PdfStructElement('H1', [_text('Report')]),
        ])
        ..add([
          PdfStructElement('P', [_text('Body')]),
        ])
        ..add([
          PdfStructElement('H2', [_text('Findings')]),
        ]);

      final headings =
          await taggedHeadings(document, stop: Completer<void>().future);

      expect(headings, const [
        (level: 1, title: 'Report', page: 1, top: null),
        (level: 2, title: 'Findings', page: 3, top: null),
      ]);
    });

    test('reads a page pdfrx loads later once it has loaded', () async {
      final document = _TaggedDocument()
        ..add([
          PdfStructElement('H1', [_text('Report')]),
        ])
        ..add([
          PdfStructElement('H2', [_text('Findings')]),
        ], loaded: false);

      final walk = taggedHeadings(document, stop: Completer<void>().future);
      await pumpEventQueue();
      document.load(2);

      expect(
        (await walk.timeout(const Duration(seconds: 1))).map((h) => h.title),
        ['Report', 'Findings'],
      );
    });

    test('gives none for an untagged document without waiting on its pages',
        () async {
      final document = _TaggedDocument()
        ..add(null)
        ..add(null, loaded: false);

      final headings = await taggedHeadings(
        document,
        stop: Completer<void>().future,
      ).timeout(const Duration(seconds: 1));

      expect(headings, isEmpty);
    });

    test('gives none, and reads no further page, once stopped', () async {
      final document = _TaggedDocument()
        ..add([
          PdfStructElement('H1', [_text('Report')]),
        ])
        ..add([
          PdfStructElement('H2', [_text('Findings')]),
        ]);
      final stop = Completer<void>();
      var reads = 0;
      document.onRead = () {
        reads++;
        if (!stop.isCompleted) stop.complete();
      };

      final headings = await taggedHeadings(document, stop: stop.future);

      expect(headings, isEmpty);
      expect(reads, 1);
    });

    test('stops waiting for a page that will not load once stopped', () async {
      final document = _TaggedDocument()
        ..add([
          PdfStructElement('H1', [_text('Report')]),
        ], loaded: false);
      final stop = Completer<void>();

      final walk = taggedHeadings(document, stop: stop.future);
      stop.complete();

      expect(await walk.timeout(const Duration(seconds: 1)), isEmpty);
    });
  });

  group('taggedHeadingsOn', () {
    test('keeps level, page and where its content starts', () {
      final headings = taggedHeadingsOn(
        PdfPageStructTree(3, [
          PdfStructElement('Sect', [
            PdfStructElement('H1', [
              _text('Report', rects: const [PdfRect(72, 760, 200, 740)]),
            ]),
            PdfStructElement('Chapter', [_text('Findings')],
                standardType: 'H2'),
          ]),
        ]),
      );

      expect(headings, const [
        (level: 1, title: 'Report', page: 3, top: 760),
        (level: 2, title: 'Findings', page: 3, top: null),
      ]);
    });

    test("prefers a heading's ActualText, trimmed, to its text", () {
      final headings = taggedHeadingsOn(
        PdfPageStructTree(1, [
          PdfStructElement(
            'H1',
            const [
              PdfStructContent(
                PdfStructUnresolved(PdfStructUnresolvedReason.unavailable),
              ),
            ],
            actualText: '  Summary  ',
          ),
          PdfStructElement('H2', [_text('Scope')], actualText: '   '),
        ]),
      );

      expect(headings.map((h) => h.title), ['Summary', 'Scope']);
    });

    test("runs a heading's ActualText onto one line", () {
      final headings = taggedHeadingsOn(
        PdfPageStructTree(1, [
          PdfStructElement(
            'H1',
            [_text('Chapter 1')],
            actualText: 'Chapter 1\n\tIntroduction',
          ),
        ]),
      );

      expect(headings.single.title, 'Chapter 1 Introduction');
    });

    test('leaves out a heading whose text is empty or unknown', () {
      final headings = taggedHeadingsOn(
        PdfPageStructTree(1, [
          PdfStructElement('H1', [_text('  ')]),
          PdfStructElement('H2', const [
            PdfStructContent(
              PdfStructUnresolved(PdfStructUnresolvedReason.unavailable),
            ),
          ]),
          PdfStructElement('H3', [_text('Kept')]),
        ]),
      );

      expect(headings.map((h) => h.title), ['Kept']);
    });
  });
}

/// Heights the random trees place headings at.
const tops = [100.0, 300.0, 500.0, 700.0];

/// A Contents tree of up to three levels, its entries on pages 1 to 4 in
/// any order, some without a height, some with their place unknown, titles
/// unique.
List<PdfTocEntry> randomToc(Random random) {
  var count = 0;
  List<PdfTocEntry> level(int depth) => [
        for (var i = random.nextInt(depth == 0 ? 5 : 3); i > 0; i--)
          PdfTocEntry(
            title: 'e${count++}',
            page: 1 + random.nextInt(4),
            top: random.nextInt(5) == 0
                ? null
                : tops[random.nextInt(tops.length)],
            placeUnknown: random.nextInt(6) == 0,
            children: depth < 2 ? level(depth + 1) : const [],
          ),
      ];
  return level(0);
}

/// Each entry in list order, after the parents it sits under.
List<List<PdfTocEntry>> withParents(List<PdfTocEntry> entries) => [
      for (final entry in entries) ...[
        [entry],
        for (final below in withParents(entry.children)) [entry, ...below],
      ],
    ];

/// The rule written out plainly: every start, in reading order, then the
/// last of them at or above [at] (within half a point), the later in list
/// order on a tie, with its parents. An entry with no height starts above
/// every entry with one on its page. An entry whose place is unknown is
/// never one.
List<PdfTocEntry> nearestReached(
  List<PdfTocEntry> entries,
  PdfReadingPosition at,
) {
  // Down the document: by page, then from a page's top (the largest
  // height) to its bottom.
  int byReading((int, double) a, (int, double) b) =>
      a.$1 != b.$1 ? a.$1.compareTo(b.$1) : b.$2.compareTo(a.$2);
  (int, double) start(PdfTocEntry e) => (e.page, e.top ?? double.infinity);

  final reached = [
    for (final (index, path) in withParents(entries).indexed)
      if (!path.last.placeUnknown &&
          byReading(start(path.last), (at.page, at.top - 0.5)) <= 0)
        (index: index, path: path),
  ]..sort((a, b) {
      final order = byReading(start(a.path.last), start(b.path.last));
      return order != 0 ? order : a.index.compareTo(b.index);
    });
  return reached.lastOrNull?.path ?? const [];
}
