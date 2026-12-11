import 'dart:async';
import 'dart:math';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_toc.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_toc_panel.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdfrx_document_view.dart';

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
      final entries = tocEntriesFromOutline([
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

    test('takes the height an XYZ or FitH destination names', () {
      final entries = tocEntriesFromOutline([
        _node('XYZ', const PdfDest(3, PdfDestCommand.xyz, [72, 700, 0])),
        _node('XYZ, no top', const PdfDest(3, PdfDestCommand.xyz, [72])),
        _node('FitH', const PdfDest(5, PdfDestCommand.fitH, [512])),
        _node('FitBH', const PdfDest(5, PdfDestCommand.fitBH, [300])),
        _node('FitR', const PdfDest(6, PdfDestCommand.fitR, [0, 0, 9, 9])),
      ]);

      expect(entries.map((e) => e.top), [700, null, 512, 300, null]);
    });

    test('drops a node that leads nowhere, keeping its children', () {
      final entries = tocEntriesFromOutline([
        _node('Part I', null, [
          _node('Chapter 1', const PdfDest(2, PdfDestCommand.fit, null)),
        ]),
        _node('   ', const PdfDest(3, PdfDestCommand.fit, null), [
          _node('Chapter 2', const PdfDest(4, PdfDestCommand.fit, null)),
        ]),
      ]);

      expect(entries.map((e) => e.title), ['Chapter 1', 'Chapter 2']);
    });

    test('trims titles', () {
      final entries = tocEntriesFromOutline([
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
        'is the last heading at or above the reading position, and its '
        'parents', () {
      expect(currentTocPath(entries, (page: 2, top: 700)), [intro]);
      expect(currentTocPath(entries, (page: 2, top: 640)), [intro, scope]);
      expect(currentTocPath(entries, (page: 2, top: 500)), [intro, scope]);
      expect(currentTocPath(entries, (page: 2, top: 300)), [intro, results]);
      expect(currentTocPath(entries, (page: 3, top: 792)), [intro, results]);
    });

    test('takes a heading with no height to start its page', () {
      expect(currentTocPath(entries, (page: 4, top: 792)), [method]);
    });

    test('reaches a heading with no height under a parent lower on its page',
        () {
      // A tagged H3 whose text can't be placed, under an H2 placed below
      // the page's top: a jump to the H3 lands at the page's top.
      const placedByPage = PdfTocEntry(title: '4.1', page: 4);
      const discussion = PdfTocEntry(
        title: '4',
        page: 4,
        top: 700,
        children: [placedByPage],
      );

      expect(
        currentTocPath([intro, discussion], (page: 4, top: 792)),
        [discussion, placedByPage],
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

    test('marks every entry a jump goes to, over random trees', () {
      for (var seed = 0; seed < 3000; seed++) {
        final random = Random(seed);
        final entries = randomToc(random);
        final at = (page: 1 + random.nextInt(5), top: 792.0);
        for (final path in withParents(entries)) {
          final marked = markedTocPath(entries, jumpedTo: path.last, at: at);

          expect(marked.length, path.length, reason: 'seed $seed');
          for (var i = 0; i < path.length; i++) {
            expect(marked[i], same(path[i]), reason: 'seed $seed');
          }
        }
      }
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

    test("is the point at the view's top edge with no line below it", () {
      expect(at(const Rect.fromLTWH(0, 1210, 600, 500)), (page: 2, top: 396));
    });

    test("is the point [lineBelowTop] under the view's top edge", () {
      final reading =
          read(const Rect.fromLTWH(0, 1162, 600, 500), lineBelowTop: 48);

      expect(reading.position, (page: 2, top: 396));
    });

    test('is the top of the next page when the view starts between pages', () {
      expect(at(const Rect.fromLTWH(0, 805, 600, 500)), (page: 2, top: 792));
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
              children: [PdfTocEntry(title: 'Deep', page: 2, top: 300)],
            ),
          ],
        ),
        PdfTocEntry(title: 'Annex', page: 3, top: 760),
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

/// Heights the random trees place headings at, below the page's top so a
/// heading with a height never shares a start with one without.
const tops = [100.0, 300.0, 500.0, 700.0];

/// A Contents tree of up to three levels, its entries on pages 1 to 4 in
/// any order, some without a height, titles unique.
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

/// The rule written out plainly: of the entries that start at or above [at],
/// the one that starts nearest it, the later in list order on a tie, with
/// its parents. An entry with no height starts at its page's top.
List<PdfTocEntry> nearestReached(
  List<PdfTocEntry> entries,
  PdfReadingPosition at,
) {
  double top(PdfTocEntry e) => e.top ?? double.infinity;
  List<PdfTocEntry> best = const [];
  for (final path in withParents(entries)) {
    final e = path.last;
    final reached =
        e.page < at.page || e.page == at.page && top(e) >= at.top - 0.5;
    if (!reached) continue;
    if (best.isEmpty) {
      best = path;
      continue;
    }
    final b = best.last;
    final nearer = e.page > b.page || e.page == b.page && top(e) <= top(b);
    if (nearer) best = path;
  }
  return best;
}
