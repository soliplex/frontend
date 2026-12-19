import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_design/soliplex_design.dart';
import 'package:soliplex_frontend/src/shared/pdf/paper_highlight_painter.dart';

/// Records the paths drawn and the paints they were drawn with.
class _RecordingCanvas extends Fake implements Canvas {
  final draws = <(Path, Paint)>[];

  /// The clips in force at each of [draws], at the same index.
  final _clipsAt = <List<Path>>[];
  final _clips = <List<Path>>[[]];

  @override
  void save() => _clips.add([..._clips.last]);

  @override
  void restore() => _clips.removeLast();

  @override
  void clipPath(Path path, {bool doAntiAlias = true}) => _clips.last.add(path);

  @override
  void drawPath(Path path, Paint paint) {
    draws.add((path, paint));
    _clipsAt.add(_clips.last);
  }

  Iterable<(Path, Paint)> withColor(Color color) =>
      draws.where((d) => d.$2.color.toARGB32() == color.toARGB32());

  /// Whether a draw in [color] covers [point], inside its clips.
  bool paints(Color color, Offset point) => [
        for (final (i, (path, paint)) in draws.indexed)
          if (paint.color.toARGB32() == color.toARGB32() &&
              path.contains(point) &&
              _clipsAt[i].every((clip) => clip.contains(point)))
            i,
      ].isNotEmpty;
}

int _contours(Path path) => path.computeMetrics().toList().length;

/// The bounds of each of [path]'s contours, left to right.
List<Rect> _contourBounds(Path path) => [
      for (final metric in path.computeMetrics())
        metric.extractPath(0, metric.length).getBounds(),
    ]..sort((a, b) => a.left.compareTo(b.left));

/// Each box's line of text, where every box starts its own line.
Rect _ownLine(Rect box) => box;

void main() {
  const a = Rect.fromLTWH(60, 10, 40, 8);
  const b = Rect.fromLTWH(60, 30, 40, 8);
  const page = Rect.fromLTWH(0, 0, 200, 300);

  group('paintPaperPassage', () {
    test('draws nothing without boxes', () {
      final canvas = _RecordingCanvas();
      paintPaperPassage(
        canvas,
        zoom: 1,
        context: const [],
        anchor: const [],
        untinted: const [],
        lineOf: _ownLine,
      );
      expect(canvas.draws, isEmpty);
    });

    test('tints context and anchor, multiplied', () {
      final canvas = _RecordingCanvas();
      paintPaperPassage(
        canvas,
        zoom: 1,
        context: const [b],
        anchor: const [a],
        untinted: const [],
        lineOf: _ownLine,
      );

      final (contextPath, contextTint) =
          canvas.withColor(PaperHighlights.citationContext).single;
      final (anchorPath, anchorTint) =
          canvas.withColor(PaperHighlights.citationAnchor).single;
      for (final tint in [contextTint, anchorTint]) {
        expect(tint.blendMode, BlendMode.multiply);
        expect(tint.style, PaintingStyle.fill);
      }
      expect(contextPath.getBounds(), b.inflate(1));
      expect(anchorPath.getBounds(), a.inflate(1));
    });

    test('bars an anchor beside its text and the passage one lane further out',
        () {
      final canvas = _RecordingCanvas();
      paintPaperPassage(
        canvas,
        zoom: 1,
        context: const [],
        anchor: const [a],
        untinted: const [],
        lineOf: _ownLine,
      );

      // The anchor's bar ends the bleed and a 4 px gap left of the text; the
      // passage's ends a 2 px lane gap left of that. Each is 4 px wide.
      final (anchorBar, anchorPaint) =
          canvas.withColor(PaperHighlights.citationAnchorBar).single;
      final (bar, paint) = canvas.withColor(PaperHighlights.citationBar).single;
      expect(anchorBar.getBounds(), const Rect.fromLTRB(51, 9, 55, 19));
      expect(bar.getBounds(), const Rect.fromLTRB(45, 9, 49, 19));
      for (final paint in [anchorPaint, paint]) {
        expect(paint.blendMode, BlendMode.srcOver);
        expect(paint.style, PaintingStyle.fill);
      }
    });

    test('runs the passage bar beside every box, the anchor bar beside its own',
        () {
      final canvas = _RecordingCanvas();
      paintPaperPassage(
        canvas,
        zoom: 1,
        context: const [b],
        anchor: const [a],
        untinted: const [],
        lineOf: _ownLine,
      );

      const passageLane = 47.0;
      const anchorLane = 53.0;
      expect(
          canvas.paints(
              PaperHighlights.citationBar, Offset(passageLane, a.center.dy)),
          isTrue);
      expect(
          canvas.paints(
              PaperHighlights.citationBar, Offset(passageLane, b.center.dy)),
          isTrue);
      expect(
          canvas.paints(PaperHighlights.citationAnchorBar,
              Offset(anchorLane, a.center.dy)),
          isTrue);
      expect(
          canvas.paints(PaperHighlights.citationAnchorBar,
              Offset(anchorLane, b.center.dy)),
          isFalse);
    });

    test('bars boxes whose lines overlap across the page as one column', () {
      // Its line spans 80 to 100, inside a's 60 to 100.
      const indented = Rect.fromLTWH(80, 50, 20, 8);
      final canvas = _RecordingCanvas();
      paintPaperPassage(
        canvas,
        zoom: 1,
        context: const [indented],
        anchor: const [a],
        untinted: const [],
        lineOf: _ownLine,
      );

      final (bar, _) = canvas.withColor(PaperHighlights.citationBar).single;
      expect(
        _contourBounds(bar).map((bar) => bar.right),
        everyElement(closeTo(49, 1e-4)),
      );
    });

    test('joins boxes into one column through a box that overlaps both', () {
      const left = Rect.fromLTWH(20, 10, 40, 8);
      const middle = Rect.fromLTWH(50, 30, 40, 8);
      const right = Rect.fromLTWH(80, 50, 40, 8);
      final canvas = _RecordingCanvas();
      paintPaperPassage(
        canvas,
        zoom: 1,
        context: const [left, middle, right],
        anchor: const [],
        untinted: const [],
        lineOf: _ownLine,
      );

      final (bar, _) = canvas.withColor(PaperHighlights.citationBar).single;
      expect(
        _contourBounds(bar).map((bar) => bar.right),
        everyElement(closeTo(left.left - 11, 1e-4)),
      );
    });

    test("bars each column beside that column's leftmost line", () {
      const leftColumn = Rect.fromLTWH(10, 200, 80, 8);
      const rightColumn = Rect.fromLTWH(110, 20, 80, 8);
      final canvas = _RecordingCanvas();
      paintPaperPassage(
        canvas,
        zoom: 1,
        context: const [leftColumn],
        anchor: const [rightColumn],
        untinted: const [],
        lineOf: _ownLine,
      );

      final (bar, _) = canvas.withColor(PaperHighlights.citationBar).single;
      expect(_contourBounds(bar), [
        const Rect.fromLTRB(-5, 199, -1, 209),
        const Rect.fromLTRB(95, 19, 99, 29),
      ]);
      final (anchorBar, _) =
          canvas.withColor(PaperHighlights.citationAnchorBar).single;
      expect(anchorBar.getBounds(), const Rect.fromLTRB(101, 19, 105, 29));
    });

    test("bars a box that starts mid-line beside its line's left edge", () {
      // a's line starts 40 left of it.
      Rect lineOf(Rect box) =>
          Rect.fromLTRB(20, box.top, box.right, box.bottom);
      final canvas = _RecordingCanvas();
      paintPaperPassage(
        canvas,
        zoom: 1,
        context: const [],
        anchor: const [a],
        untinted: const [],
        lineOf: lineOf,
      );

      final (anchorBar, _) =
          canvas.withColor(PaperHighlights.citationAnchorBar).single;
      final (bar, _) = canvas.withColor(PaperHighlights.citationBar).single;
      expect(anchorBar.getBounds(), const Rect.fromLTRB(11, 9, 15, 19));
      expect(bar.getBounds(), const Rect.fromLTRB(5, 9, 9, 19));
    });

    test('leaves the anchor out of the context tint, so tints never stack', () {
      const passage = Rect.fromLTWH(60, 10, 40, 30);
      final canvas = _RecordingCanvas();
      paintPaperPassage(
        canvas,
        zoom: 1,
        context: const [passage],
        anchor: const [b],
        untinted: const [],
        lineOf: _ownLine,
      );

      const tint = PaperHighlights.citationContext;
      expect(canvas.paints(tint, b.center), isFalse);
      expect(canvas.paints(tint, const Offset(80, 15)), isTrue);
    });

    test('leaves the current match out of both tints, bars untouched', () {
      const passage = Rect.fromLTWH(60, 10, 40, 30);
      const onContext = Rect.fromLTWH(62, 12, 10, 4);
      const onAnchor = Rect.fromLTWH(62, 32, 10, 4);
      final canvas = _RecordingCanvas();
      paintPaperPassage(
        canvas,
        zoom: 1,
        context: const [passage],
        anchor: const [b],
        untinted: const [onContext, onAnchor],
        lineOf: _ownLine,
      );

      const context = PaperHighlights.citationContext;
      const anchor = PaperHighlights.citationAnchor;
      expect(canvas.paints(context, onContext.center), isFalse);
      expect(canvas.paints(context, const Offset(90, 15)), isTrue);
      expect(canvas.paints(anchor, onAnchor.center), isFalse);
      expect(canvas.paints(anchor, const Offset(90, 34)), isTrue);
      final (bar, _) = canvas.withColor(PaperHighlights.citationBar).single;
      expect(bar.getBounds().top, passage.top - 1);
      expect(bar.getBounds().bottom, passage.bottom + 1);
    });

    test('keeps the bars and their gaps their size on screen at any zoom', () {
      final canvas = _RecordingCanvas();
      paintPaperPassage(
        canvas,
        zoom: 2,
        context: const [],
        anchor: const [a],
        untinted: const [],
        lineOf: _ownLine,
      );

      // Widths and gaps halve. The bleed frames the glyphs, so it does not.
      final (anchorBar, _) =
          canvas.withColor(PaperHighlights.citationAnchorBar).single;
      final (bar, _) = canvas.withColor(PaperHighlights.citationBar).single;
      expect(anchorBar.getBounds(), const Rect.fromLTRB(55, 9, 57, 19));
      expect(bar.getBounds(), const Rect.fromLTRB(52, 9, 54, 19));
    });
  });

  group('paintPaperSelection', () {
    // A line selected across the page, through a.
    const line = Rect.fromLTWH(20, 10, 160, 8);
    const selection = PaperHighlights.selection;
    const inCitation = PaperHighlights.selectionInCitation;

    test('draws nothing without a selection', () {
      final canvas = _RecordingCanvas();
      paintPaperSelection(canvas, selected: const [], cited: const [a]);
      expect(canvas.draws, isEmpty);
    });

    test('fills the selection plainly, unclipped, with no citation near', () {
      const far = Rect.fromLTWH(60, 200, 40, 8);
      final canvas = _RecordingCanvas();
      paintPaperSelection(canvas, selected: const [line], cited: const [far]);

      final (path, paint) = canvas.draws.single;
      expect(paint.color.toARGB32(), selection.toARGB32());
      expect(paint.blendMode, BlendMode.srcOver);
      expect(path.getBounds(), line);
      expect(canvas._clipsAt.single, isEmpty);
    });

    test('inverts the selection inside a citation and fills it plainly outside',
        () {
      final canvas = _RecordingCanvas();
      paintPaperSelection(canvas, selected: const [line], cited: const [a]);

      final (_, inverted) = canvas.withColor(inCitation).single;
      expect(inverted.blendMode, BlendMode.difference);
      expect(canvas.paints(inCitation, a.center), isTrue);
      expect(canvas.paints(selection, a.center), isFalse);
      const outside = Offset(30, 14);
      expect(canvas.paints(selection, outside), isTrue);
      expect(canvas.paints(inCitation, outside), isFalse);
    });

    test('inverts only the selected part of a citation', () {
      // A citation over three lines, the middle one of them selected.
      const citation = Rect.fromLTWH(60, 0, 40, 30);
      final canvas = _RecordingCanvas();
      paintPaperSelection(canvas, selected: const [a], cited: const [citation]);

      expect(canvas.paints(inCitation, a.center), isTrue);
      const unselected = Offset(80, 25);
      expect(canvas.paints(inCitation, unselected), isFalse);
      expect(canvas.paints(selection, unselected), isFalse);
    });
  });

  group('paintPaperMatches', () {
    (Path, Paint) currentRing(_RecordingCanvas canvas) => canvas
        .withColor(PaperHighlights.searchCurrentMatchOutline)
        .firstWhere((d) => d.$2.style == PaintingStyle.stroke);
    (Path, Paint) currentMarker(_RecordingCanvas canvas) => canvas
        .withColor(PaperHighlights.searchCurrentMatchOutline)
        .firstWhere((d) => d.$2.style == PaintingStyle.fill);

    test('draws nothing without matches', () {
      final canvas = _RecordingCanvas();
      paintPaperMatches(
        canvas,
        zoom: 1,
        page: page,
        others: const [],
        current: const [],
      );
      expect(canvas.draws, isEmpty);
    });

    test('outlines the other matches without a fill', () {
      final canvas = _RecordingCanvas();
      paintPaperMatches(
        canvas,
        zoom: 1,
        page: page,
        others: const [
          [a],
          [b]
        ],
        current: const [],
      );

      final (path, outline) = canvas.draws.single;
      expect(outline.style, PaintingStyle.stroke);
      expect(outline.strokeWidth, closeTo(1.1, 1e-4));
      expect(
        outline.color.toARGB32(),
        PaperHighlights.searchMatchOutline.toARGB32(),
      );
      expect(outline.blendMode, BlendMode.srcOver);
      expect(path.getBounds(), a.expandToInclude(b).inflate(1));
    });

    test('outlines a match split into fragments as one shape', () {
      const left = Rect.fromLTWH(60, 10, 20, 8);
      const right = Rect.fromLTWH(80, 10, 20, 8);
      final canvas = _RecordingCanvas();
      paintPaperMatches(
        canvas,
        zoom: 1,
        page: page,
        others: const [
          [left, right]
        ],
        current: const [left, right],
      );

      final (others, _) =
          canvas.withColor(PaperHighlights.searchMatchOutline).single;
      expect(_contours(others), 1);
      expect(_contours(currentRing(canvas).$1), 1);
    });

    test('outlines fragments that overlap on different rows as one shape', () {
      const word = Rect.fromLTWH(60, 10, 20, 8);
      // A superscript, raised and overlapping the word's end.
      const raised = Rect.fromLTWH(75, 6, 10, 6);
      final canvas = _RecordingCanvas();
      paintPaperMatches(
        canvas,
        zoom: 1,
        page: page,
        others: const [
          [word, raised]
        ],
        current: const [],
      );

      final (outline, _) =
          canvas.withColor(PaperHighlights.searchMatchOutline).single;
      expect(_contours(outline), 1);
    });

    test('fills the current match amber, multiplied, with a thick outline', () {
      final canvas = _RecordingCanvas();
      paintPaperMatches(
        canvas,
        zoom: 1,
        page: page,
        others: const [
          [b]
        ],
        current: const [a],
      );

      final (fillPath, fill) =
          canvas.withColor(PaperHighlights.searchCurrentMatch).single;
      expect(fill.blendMode, BlendMode.multiply);
      expect(fillPath.getBounds(), a.inflate(1));
      final (ringPath, ring) = currentRing(canvas);
      expect(ring.strokeWidth, closeTo(2.4, 1e-4));
      expect(ringPath.getBounds(), a.inflate(1));
    });

    test('marks the current match in the left margin, level with it', () {
      final canvas = _RecordingCanvas();
      paintPaperMatches(
        canvas,
        zoom: 1,
        page: page,
        others: const [],
        current: const [b, a],
      );

      final (marker, paint) = currentMarker(canvas);
      final bounds = marker.getBounds();
      // 4 px in from the page's left edge.
      expect(bounds.left, closeTo(page.left + 4, 1e-4));
      expect(bounds.right, lessThan(a.left));
      expect(bounds.center.dy, closeTo(a.center.dy, 1e-4));
      expect(paint.blendMode, BlendMode.srcOver);
    });

    test('keeps strokes and the marker their size on screen at any zoom', () {
      final canvas = _RecordingCanvas();
      paintPaperMatches(
        canvas,
        zoom: 2,
        page: page,
        others: const [
          [b]
        ],
        current: const [a],
      );

      final (_, others) =
          canvas.withColor(PaperHighlights.searchMatchOutline).single;
      expect(others.strokeWidth, closeTo(0.55, 1e-4));
      expect(currentRing(canvas).$2.strokeWidth, closeTo(1.2, 1e-4));
      final marker = currentMarker(canvas).$1.getBounds();
      expect(marker.width, closeTo(4, 1e-4));
      expect(marker.left, closeTo(page.left + 2, 1e-4));
    });
  });

  group('paintPaperTextBlocks', () {
    const narrow = Rect.fromLTWH(60, 60, 30, 20);

    test('draws nothing without blocks', () {
      final canvas = _RecordingCanvas();
      paintPaperTextBlocks(canvas, zoom: 1, blocks: const []);
      expect(canvas.draws, isEmpty);
    });

    test('brackets each block just right of its own text', () {
      final canvas = _RecordingCanvas();
      paintPaperTextBlocks(canvas, zoom: 1, blocks: const [a, narrow]);

      final (path, bracket) = canvas.draws.single;
      expect(bracket.style, PaintingStyle.stroke);
      expect(bracket.strokeWidth, 2);
      expect(
        bracket.color.toARGB32(),
        PaperHighlights.textBlockBracket.toARGB32(),
      );
      final brackets = _contourBounds(path);
      expect(brackets, hasLength(2));
      for (final (bracket, block) in [
        (brackets[0], narrow),
        (brackets[1], a)
      ]) {
        expect(bracket.right, closeTo(block.right + 1 + 6, 1e-4));
        expect(bracket.left, closeTo(block.right + 1, 1e-4));
        expect(bracket.top, block.top);
        expect(bracket.bottom, block.bottom);
      }
    });

    test('keeps each bracket in its column, whatever sits in the gutter', () {
      const leftColumn = Rect.fromLTWH(10, 100, 40, 20);
      const rightColumn = Rect.fromLTWH(70, 105, 50, 20);
      // A page number centred under the columns, its right edge in the
      // gutter.
      const footer = Rect.fromLTWH(52, 200, 10, 8);
      final canvas = _RecordingCanvas();
      paintPaperTextBlocks(
        canvas,
        zoom: 1,
        blocks: const [leftColumn, rightColumn, footer],
      );

      final (path, _) = canvas.draws.single;
      final spines = [for (final b in _contourBounds(path)) b.right];
      expect(spines, [
        closeTo(leftColumn.right + 1 + 6, 1e-4),
        closeTo(footer.right + 1 + 6, 1e-4),
        closeTo(rightColumn.right + 1 + 6, 1e-4),
      ]);
    });

    test('marks the open block with a heavier bracket, off the text', () {
      final canvas = _RecordingCanvas();
      paintPaperTextBlocks(
        canvas,
        zoom: 1,
        blocks: const [a, narrow],
        selected: narrow,
      );

      final draws = canvas.draws;
      expect(draws, hasLength(2));
      final heavy = draws.singleWhere((d) => d.$2.strokeWidth == 4);
      expect(heavy.$1.getBounds().top, narrow.top);
      expect(heavy.$1.getBounds().bottom, narrow.bottom);
      final light = draws.singleWhere((d) => d.$2.strokeWidth == 2);
      expect(light.$1.getBounds().bottom, a.bottom);
      expect(heavy.$1.getBounds().left, greaterThan(narrow.right));
      expect(light.$1.getBounds().left, greaterThan(a.right));
      for (final (_, paint) in draws) {
        expect(paint.color.toARGB32(),
            PaperHighlights.textBlockBracket.toARGB32());
      }
    });

    test('marks the open block when no blocks are framed', () {
      final canvas = _RecordingCanvas();
      paintPaperTextBlocks(
        canvas,
        zoom: 1,
        blocks: const [],
        selected: narrow,
      );

      expect(canvas.draws.map((d) => d.$2.strokeWidth), [4]);
    });

    test('keeps the marks their size on screen at any zoom', () {
      final canvas = _RecordingCanvas();
      paintPaperTextBlocks(canvas, zoom: 2, blocks: const [a]);

      final (path, bracket) = canvas.draws.single;
      expect(bracket.strokeWidth, 1);
      expect(path.getBounds().width, closeTo(3, 1e-4));
      expect(path.getBounds().right, closeTo(a.right + 1 + 3, 1e-4));
    });

    test("keeps the open block's bracket its size on screen at any zoom", () {
      final canvas = _RecordingCanvas();
      paintPaperTextBlocks(canvas, zoom: 2, blocks: const [], selected: a);

      expect(canvas.draws.single.$2.strokeWidth, 2);
    });
  });

  group('textBlockTargets', () {
    const narrow = Rect.fromLTWH(60, 60, 30, 20);

    test("covers each bracket, 24 px wide from its block's edge", () {
      final targets = textBlockTargets(
        const [a, narrow],
        zoom: 1,
        framed: true,
        textless: false,
      );

      expect(targets, [
        Rect.fromLTRB(a.right + 1, a.top, a.right + 25, a.bottom),
        Rect.fromLTRB(
          narrow.right + 1,
          narrow.top,
          narrow.right + 25,
          narrow.bottom,
        ),
      ]);
    });

    test('covers a bracket beside its block where blocks sit side by side', () {
      const leftColumn = Rect.fromLTWH(10, 100, 40, 20);
      const rightColumn = Rect.fromLTWH(90, 105, 50, 20);
      final targets = textBlockTargets(
        const [leftColumn, rightColumn],
        zoom: 1,
        framed: true,
        textless: false,
      );

      expect(targets.map((t) => t.left), [
        leftColumn.right + 1,
        rightColumn.right + 1,
      ]);
    });

    test("stops a target in a narrow gutter at the next block's bleed", () {
      const leftColumn = Rect.fromLTWH(10, 100, 40, 20);
      // 10 px right of the left column.
      const rightColumn = Rect.fromLTWH(60, 105, 50, 20);
      final targets = textBlockTargets(
        const [leftColumn, rightColumn],
        zoom: 1,
        framed: true,
        textless: false,
      );

      expect(targets, [
        const Rect.fromLTRB(51, 100, 59, 120),
        const Rect.fromLTRB(111, 105, 135, 125),
      ]);
    });

    test('keeps a target over the bracket in a gutter under two bleeds', () {
      const leftColumn = Rect.fromLTWH(10, 100, 40, 20);
      // 1.5 px right of the left column.
      const rightColumn = Rect.fromLTWH(51.5, 105, 50, 20);
      final targets = textBlockTargets(
        const [leftColumn, rightColumn],
        zoom: 1,
        framed: true,
        textless: false,
      );

      // Over the drawn bracket: its gap and half the heavy stroke.
      expect(targets.first, const Rect.fromLTRB(51, 100, 59, 120));
    });

    test('keeps the target over the bracket its size on screen at any zoom',
        () {
      const leftColumn = Rect.fromLTWH(10, 100, 40, 20);
      const touching = Rect.fromLTWH(50, 100, 50, 20);
      final targets = textBlockTargets(
        const [leftColumn, touching],
        zoom: 2,
        framed: true,
        textless: false,
      );

      expect(targets.first, const Rect.fromLTRB(51, 100, 55, 120));
    });

    test('lets a block to the right on other rows leave a target whole', () {
      const leftColumn = Rect.fromLTWH(10, 100, 40, 20);
      // In the gutter, below the left column's last row.
      const footer = Rect.fromLTWH(55, 130, 10, 8);
      final targets = textBlockTargets(
        const [leftColumn, footer],
        zoom: 1,
        framed: true,
        textless: false,
      );

      expect(targets.first, const Rect.fromLTRB(51, 100, 75, 120));
    });

    test('lets a block starting on the row below leave a target whole', () {
      const leftColumn = Rect.fromLTWH(10, 100, 40, 20);
      // Starts where the left column ends, 10 px to its right.
      const below = Rect.fromLTWH(60, 120, 50, 20);
      final targets = textBlockTargets(
        const [leftColumn, below],
        zoom: 1,
        framed: true,
        textless: false,
      );

      expect(targets.first, const Rect.fromLTRB(51, 100, 75, 120));
    });

    test('keeps only the bracket beside a block that touches its text', () {
      const leftColumn = Rect.fromLTWH(10, 100, 40, 20);
      // Starts where the left column ends, on the same rows.
      const touching = Rect.fromLTWH(50, 100, 50, 20);
      final targets = textBlockTargets(
        const [leftColumn, touching],
        zoom: 1,
        framed: true,
        textless: false,
      );

      expect(targets.first, const Rect.fromLTRB(51, 100, 59, 120));
    });

    test('lets a block over the same columns leave a target whole', () {
      const upper = Rect.fromLTWH(10, 100, 40, 20);
      // Overlaps the upper block's last rows and reaches past its right.
      const lower = Rect.fromLTWH(20, 110, 40, 20);
      final targets = textBlockTargets(
        const [upper, lower],
        zoom: 1,
        framed: true,
        textless: false,
      );

      expect(targets, [
        const Rect.fromLTRB(51, 100, 75, 120),
        const Rect.fromLTRB(61, 110, 85, 130),
      ]);
    });

    test('stops a target at the nearest of several blocks to its right', () {
      const first = Rect.fromLTWH(10, 100, 40, 20);
      const second = Rect.fromLTWH(60, 100, 40, 20);
      const third = Rect.fromLTWH(110, 100, 40, 20);
      final targets = textBlockTargets(
        const [first, second, third],
        zoom: 1,
        framed: true,
        textless: false,
      );

      expect(targets.first, const Rect.fromLTRB(51, 100, 59, 120));
    });

    test('stops a target at the next block, whichever is listed first', () {
      const leftColumn = Rect.fromLTWH(10, 100, 40, 20);
      // Starts higher than the left column, 10 px right of it.
      const rightColumn = Rect.fromLTWH(60, 95, 50, 20);
      final targets = textBlockTargets(
        const [rightColumn, leftColumn],
        zoom: 1,
        framed: true,
        textless: false,
      );

      expect(targets, [
        const Rect.fromLTRB(111, 95, 135, 115),
        const Rect.fromLTRB(51, 100, 59, 120),
      ]);
    });

    test('pairs blocks by their rows, in whatever order they are listed', () {
      const upper = Rect.fromLTWH(10, 0, 40, 40);
      const lower = Rect.fromLTWH(10, 100, 40, 20);
      // Right of the upper block only, 10 px from it.
      const beside = Rect.fromLTWH(60, 10, 40, 20);
      final targets = textBlockTargets(
        const [upper, lower, beside],
        zoom: 1,
        framed: true,
        textless: false,
      );

      expect(targets.take(2), [
        const Rect.fromLTRB(51, 0, 59, 40),
        const Rect.fromLTRB(51, 100, 75, 120),
      ]);
    });

    test('keeps each target 24 px wide on screen at any zoom', () {
      final targets = textBlockTargets(
        const [a],
        zoom: 2,
        framed: true,
        textless: false,
      );

      expect(targets.single.width, 12);
    });

    test('covers each block and its bracket on a page without text', () {
      final targets = textBlockTargets(
        const [a, narrow],
        zoom: 1,
        framed: true,
        textless: true,
      );

      expect(targets, [
        Rect.fromLTRB(a.left, a.top, a.right + 25, a.bottom),
        Rect.fromLTRB(
            narrow.left, narrow.top, narrow.right + 25, narrow.bottom),
      ]);
    });

    test('covers each block alone on a page without text, unframed', () {
      final targets = textBlockTargets(
        const [a, narrow],
        zoom: 1,
        framed: false,
        textless: true,
      );

      expect(targets, [a, narrow]);
    });

    test('is empty on a page with text while no bracket shows', () {
      final targets = textBlockTargets(
        const [a, narrow],
        zoom: 1,
        framed: false,
        textless: false,
      );

      expect(targets, isEmpty);
    });
  });
}
