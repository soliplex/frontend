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

  test('draws nothing without matches', () {
    final canvas = _RecordingCanvas();
    paintPaperMatches(canvas, others: const [], active: const []);
    expect(canvas.draws, isEmpty);
  });

  test('fills the other matches once, multiplied, in the match colour', () {
    final canvas = _RecordingCanvas();
    paintPaperMatches(canvas, others: const [a, b], active: const []);

    final (path, paint) = canvas.draws.single;
    expect(paint.color.toARGB32(), PaperHighlights.match.toARGB32());
    expect(paint.blendMode, BlendMode.multiply);
    expect(paint.style, PaintingStyle.fill);
    expect(path.contains(a.center), isTrue);
    expect(path.contains(b.center), isTrue);
  });

  test('fills the current match, then outlines it', () {
    final canvas = _RecordingCanvas();
    paintPaperMatches(canvas, others: const [b], active: const [a]);

    expect(canvas.draws, hasLength(3));
    final (_, others) = canvas.draws[0];
    final (activePath, fill) = canvas.draws[1];
    final (outlinePath, outline) = canvas.draws[2];
    expect(others.color.toARGB32(), PaperHighlights.match.toARGB32());
    expect(fill.color.toARGB32(), PaperHighlights.activeMatch.toARGB32());
    expect(fill.blendMode, BlendMode.multiply);
    expect(activePath.contains(a.center), isTrue);
    expect(activePath.contains(b.center), isFalse);
    expect(outline.style, PaintingStyle.stroke);
    expect(outline.strokeWidth, 2);
    expect(outline.color.toARGB32(),
        PaperHighlights.activeMatchOutline.toARGB32());
    expect(outline.blendMode, BlendMode.srcOver);
    expect(identical(outlinePath, activePath), isTrue);
  });

  test('reaches a little past the glyphs', () {
    final canvas = _RecordingCanvas();
    paintPaperMatches(canvas, others: const [a], active: const []);

    final (path, _) = canvas.draws.single;
    expect(path.getBounds(), a.inflate(1));
  });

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

  group('paintPaperTextBlocks', () {
    test('draws nothing without blocks', () {
      final canvas = _RecordingCanvas();
      paintPaperTextBlocks(canvas, blocks: const []);
      expect(canvas.draws, isEmpty);
    });

    test('frames every block with a hairline', () {
      final canvas = _RecordingCanvas();
      paintPaperTextBlocks(canvas, blocks: const [a, b]);

      final (path, frame) = canvas.draws.single;
      expect(frame.style, PaintingStyle.stroke);
      expect(frame.strokeWidth, 1);
      expect(
        frame.color.toARGB32(),
        PaperHighlights.activeMatchOutline.toARGB32(),
      );
      expect(path.getBounds(), a.expandToInclude(b).inflate(1));
    });

    test('fills and outlines the selected block instead', () {
      final canvas = _RecordingCanvas();
      paintPaperTextBlocks(canvas, blocks: const [a, b], selected: b);

      expect(canvas.draws, hasLength(3));
      final (fillPath, fill) = canvas.draws[0];
      final (_, outline) = canvas.draws[1];
      final (framePath, frame) = canvas.draws[2];
      expect(fill.color.toARGB32(), PaperHighlights.context.toARGB32());
      expect(fill.blendMode, BlendMode.multiply);
      expect(fillPath.getBounds(), b.inflate(1));
      expect(outline.strokeWidth, 2);
      expect(frame.strokeWidth, 1);
      expect(framePath.getBounds(), a.inflate(1));
    });
  });
}
