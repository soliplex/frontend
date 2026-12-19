import 'dart:math';
import 'dart:ui';

import 'package:soliplex_design/soliplex_design.dart';

// The painters take rectangles in the canvas's coordinates, already placed
// on the page. The canvas is scaled by `zoom`, so stroke widths, bar
// widths, gaps and marker sizes are divided by it and stay the same number
// of logical pixels on screen. `_bleed` is not: it frames the glyphs, so it
// is measured on the page and grows with them.
//
// Tints multiply, as their tokens were measured: ink stays dark and paper
// takes the tint's colour. Lines and outlines blend normally, over the tints.
// The selection is the exception: it blends normally outside a citation and
// inverts the page inside one.
//
// Each tint is drawn as one path, which paints every pixel once, so
// rectangles that overlap do not stack it. A path operation's cost grows
// faster than the number of rectangles it takes, so it runs on as few as it
// can. A tint is clipped round its merged holes, not cut. A selection is
// clipped round the merged citation near it. Search matches are merged one
// match at a time, as a page can hold hundreds.

/// Paints a cited passage on a page.
///
/// Its [context] takes [PaperHighlights.citationContext] and its [anchor]
/// the stronger [PaperHighlights.citationAnchor]. The context's tint leaves
/// out the anchor, so the two never stack. Both tints leave out the
/// [untinted] rectangles, such as the current search match, so a mark
/// painted there shows its own colour. Two bars run left of each column's
/// leftmost line: [PaperHighlights.citationAnchorBar] beside the anchor's
/// boxes, next to the text, and [PaperHighlights.citationBar] beside every
/// box, one lane further out. [lineOf] gives a box's line of text, which
/// starts left of the box when the box starts mid-line.
void paintPaperPassage(
  Canvas canvas, {
  required double zoom,
  required Iterable<Rect> context,
  required Iterable<Rect> anchor,
  required Iterable<Rect> untinted,
  required Rect Function(Rect box) lineOf,
}) {
  if (context.isEmpty && anchor.isEmpty) return;
  if (anchor.isNotEmpty) {
    _multiplyWithout(
      canvas,
      anchor,
      untinted,
      PaperHighlights.citationAnchor,
    );
  }
  if (context.isNotEmpty) {
    _multiplyWithout(
      canvas,
      context,
      [...anchor, ...untinted],
      PaperHighlights.citationContext,
    );
  }
  final anchorBoxes = anchor.toSet();
  final width = _barWidth / zoom;
  final bars = <Rect>[];
  final anchorBars = <Rect>[];
  for (final column in _columns([...context, ...anchor], lineOf)) {
    final anchorRight = column.map((box) => lineOf(box).left).reduce(min) -
        _bleed -
        _gap / zoom;
    final right = anchorRight - width - _laneGap / zoom;
    for (final box in column) {
      final row = box.inflate(_bleed);
      bars.add(Rect.fromLTRB(right - width, row.top, right, row.bottom));
      if (anchorBoxes.contains(box)) {
        anchorBars.add(
          Rect.fromLTRB(anchorRight - width, row.top, anchorRight, row.bottom),
        );
      }
    }
  }
  _solid(canvas, bars, PaperHighlights.citationBar);
  if (anchorBars.isNotEmpty) {
    _solid(canvas, anchorBars, PaperHighlights.citationAnchorBar);
  }
}

/// Paints a text selection's [selected] rectangles.
///
/// Where they cross the [cited] rectangles, a passage's context and anchor,
/// each reaching [_bleed] past its glyphs, they take
/// [PaperHighlights.selectionInCitation]. Elsewhere they take
/// [PaperHighlights.selection].
void paintPaperSelection(
  Canvas canvas, {
  required Iterable<Rect> selected,
  required Iterable<Rect> cited,
}) {
  if (selected.isEmpty) return;
  final selection = _rects(selected);
  final plain = Paint()..color = PaperHighlights.selection;
  final bounds = selection.getBounds();
  final near = [
    for (final rect in cited)
      if (rect.inflate(_bleed).overlaps(bounds)) rect,
  ];
  if (near.isEmpty) {
    canvas.drawPath(selection, plain);
    return;
  }
  final citation = _merged(near);
  canvas
    ..save()
    ..clipPath(_outside(bounds, citation))
    ..drawPath(selection, plain)
    ..restore()
    ..save()
    ..clipPath(citation)
    ..drawPath(
      selection,
      Paint()
        ..color = PaperHighlights.selectionInCitation
        ..blendMode = BlendMode.difference,
    )
    ..restore();
}

/// [boxes] in columns. Boxes whose lines' spans across the page overlap,
/// directly or through other boxes, share a column.
List<List<Rect>> _columns(List<Rect> boxes, Rect Function(Rect box) lineOf) {
  final columns = <List<Rect>>[];
  var right = double.negativeInfinity;
  final byLeft = [for (final box in boxes) (box: box, line: lineOf(box))]
    ..sort((a, b) => a.line.left.compareTo(b.line.left));
  for (final (:box, :line) in byLeft) {
    if (line.left >= right) columns.add([]);
    columns.last.add(box);
    right = max(right, line.right);
  }
  return columns;
}

/// A citation bar's width.
const _barWidth = 4.0;

/// The space between the anchor's bar and the passage's bar.
const _laneGap = 2.0;

/// The space between the anchor's lane and the [_bleed] left of its
/// column's leftmost line.
const _gap = 4.0;

/// Paints search matches on a page.
///
/// The [others], the rectangles of each match, are outlined in
/// [PaperHighlights.searchMatchOutline], with no fill, so a match shows over
/// any citation. The [current] match's rectangles take an opaque
/// [PaperHighlights.searchCurrentMatch] fill, a thicker outline in
/// [PaperHighlights.searchCurrentMatchOutline], and a marker of the same
/// colour in the left margin of [page], level with the match's first line.
/// A match's rectangles that overlap merge into one outline.
void paintPaperMatches(
  Canvas canvas, {
  required double zoom,
  required Rect page,
  required List<List<Rect>> others,
  required List<Rect> current,
}) {
  if (others.isNotEmpty) {
    final outlines = Path();
    for (final match in others) {
      outlines.addPath(_merged(match), Offset.zero);
    }
    _outline(
      canvas,
      outlines,
      PaperHighlights.searchMatchOutline,
      width: _matchOutlineWidth / zoom,
    );
  }
  if (current.isEmpty) return;
  final currentPath = _merged(current);
  _multiply(canvas, currentPath, PaperHighlights.searchCurrentMatch);
  _outline(
    canvas,
    currentPath,
    PaperHighlights.searchCurrentMatchOutline,
    width: _currentOutlineWidth / zoom,
  );
  final first = current.reduce((a, b) => a.top <= b.top ? a : b);
  final left = page.left + _markerInset / zoom;
  final width = _markerWidth / zoom;
  final half = _markerHeight / zoom / 2;
  final middle = first.center.dy;
  canvas.drawPath(
    Path()
      ..moveTo(left, middle - half)
      ..lineTo(left + width, middle)
      ..lineTo(left, middle + half)
      ..close(),
    Paint()..color = PaperHighlights.searchCurrentMatchOutline,
  );
}

/// The outline round a match that is not the current one.
const _matchOutlineWidth = 1.1;

/// The current match's outline.
const _currentOutlineWidth = 2.4;

/// The current match's marker, a triangle pointing at its line.
const _markerWidth = 8.0;
const _markerHeight = 10.0;

/// The space between the page's left edge and the marker.
const _markerInset = 4.0;

/// Paints the blocks of indexed text on a page as brackets, each just right
/// of its block's text. A gutter narrower than a bracket puts it over the
/// next block's text.
///
/// Each of [blocks] gets a bracket in [PaperHighlights.textBlockBracket],
/// spanning the block's height. The [selected] block, if any, gets a
/// heavier bracket.
void paintPaperTextBlocks(
  Canvas canvas, {
  required double zoom,
  required List<Rect> blocks,
  Rect? selected,
}) {
  final arm = _bracketArm / zoom;
  void bracket(Iterable<Rect> marked, {required double width}) {
    final path = Path();
    for (final block in marked) {
      final x = block.right + _bleed + _bracketGap / zoom;
      path
        ..moveTo(x - arm, block.top)
        ..lineTo(x, block.top)
        ..lineTo(x, block.bottom)
        ..lineTo(x - arm, block.bottom);
    }
    _outline(
      canvas,
      path,
      PaperHighlights.textBlockBracket,
      width: width / zoom,
    );
  }

  final unselected = [
    for (final block in blocks)
      if (block != selected) block,
  ];
  if (unselected.isNotEmpty) bracket(unselected, width: _bracketWidth);
  if (selected != null) bracket([selected], width: _selectedBracketWidth);
}

/// Where to tap each of [blocks], the blocks of indexed text on a page, at
/// the same index. [blocks] are relative to the page's top-left corner, at
/// its size in the document.
///
/// While [framed], each target starts [_bleed] past its block's text and
/// reaches [_bracketTargetWidth] on screen, over the bracket. It stops at
/// the [_bleed] round the text of the nearest block to its right on some
/// of the same rows, so a narrow gutter gives a narrower target. It is
/// always as wide as the drawn bracket, [_bracketReach], even over that
/// block's text. On a [textless] page, where no text can be selected, each
/// target also covers its block, and is the block alone while not
/// [framed]. Empty on a page with text while not [framed].
List<Rect> textBlockTargets(
  List<Rect> blocks, {
  required double zoom,
  required bool framed,
  required bool textless,
}) {
  if (!framed) return textless ? blocks : const [];
  final ends = _nextOnRows(blocks);
  final targets = <Rect>[];
  for (final (i, block) in blocks.indexed) {
    final left = block.right + _bleed;
    final right = max(
      min(left + _bracketTargetWidth / zoom, ends[i] - _bleed),
      left + _bracketReach / zoom,
    );
    final target = Rect.fromLTRB(left, block.top, right, block.bottom);
    targets.add(textless ? block.expandToInclude(target) : target);
  }
  return targets;
}

/// For each of [blocks], at the same index, the left edge of the nearest
/// block to its right on some of the same rows, or infinity.
List<double> _nextOnRows(List<Rect> blocks) {
  final byTop = [for (var i = 0; i < blocks.length; i++) i]
    ..sort((a, b) => blocks[a].top.compareTo(blocks[b].top));
  final end = List.filled(blocks.length, double.infinity);
  for (var i = 0; i < byTop.length; i++) {
    final a = byTop[i];
    // Sorted by top: the blocks up to the first that starts below [a]
    // share a row with it, and none after.
    for (var j = i + 1;
        j < byTop.length && blocks[byTop[j]].top < blocks[a].bottom;
        j++) {
      final b = byTop[j];
      // A block that overlaps [a] is neither left nor right of it.
      if (blocks[a].right > blocks[b].left &&
          blocks[b].right > blocks[a].left) {
        continue;
      }
      final (left, right) = blocks[a].right <= blocks[b].left ? (a, b) : (b, a);
      end[left] = min(end[left], blocks[right].left);
    }
  }
  return end;
}

/// A bracket's tap target at most, the 24 px that WCAG 2.5.8 asks for.
const _bracketTargetWidth = 24.0;

/// The space between the [_bleed] round a block and its bracket's centre
/// line.
const _bracketGap = 6.0;

/// How far a bracket reaches past the [_bleed] round its block: its gap and
/// half the heavier stroke.
const _bracketReach = _bracketGap + _selectedBracketWidth / 2;

/// The bracket's top and bottom arms, pointing back at the block.
const _bracketArm = 6.0;

/// A bracket's stroke.
const _bracketWidth = 2.0;

/// The chosen block's bracket stroke.
const _selectedBracketWidth = 4.0;

void _outline(
  Canvas canvas,
  Path path,
  Color color, {
  required double width,
}) =>
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..color = color,
    );

void _solid(Canvas canvas, Iterable<Rect> rects, Color color) =>
    canvas.drawPath(_rects(rects), Paint()..color = color);

/// The marks reach a little past the glyphs, so the fill frames the text
/// rather than cutting through ascenders.
const _bleed = 1.0;

/// [rects] as one path, a contour each.
Path _rects(Iterable<Rect> rects) {
  final path = Path();
  for (final rect in rects) {
    path.addRect(rect);
  }
  return path;
}

/// [rects], each reaching [_bleed] past its glyphs, as one path with
/// overlapping rectangles merged, so an outline stroked on it runs round its
/// edge only.
Path _merged(List<Rect> rects) {
  final joined = _joined(rects);
  final path = _rects(joined);
  return joined.length == 1
      ? path
      : Path.combine(PathOperation.union, path, Path());
}

/// [rects], each reaching [_bleed] past its glyphs, with each run of
/// neighbours that overlap on exactly the same rows joined into their
/// bounds, which is their union. pdfrx gives a match a rectangle per word
/// and per space, so a match on one line usually joins into one rectangle,
/// and a match of one rectangle needs no path operation.
List<Rect> _joined(List<Rect> rects) {
  final joined = <Rect>[];
  for (final rect in rects.map((rect) => rect.inflate(_bleed))) {
    final last = joined.isEmpty ? null : joined.last;
    if (last != null &&
        last.top == rect.top &&
        last.bottom == rect.bottom &&
        last.overlaps(rect)) {
      joined.last = last.expandToInclude(rect);
    } else {
      joined.add(rect);
    }
  }
  return joined;
}

/// Multiplies [color] over [shape], each rectangle reaching [_bleed] past
/// its glyphs, less [_merged] of [hole].
void _multiplyWithout(
  Canvas canvas,
  Iterable<Rect> shape,
  Iterable<Rect> hole,
  Color color,
) {
  final path = _rects(shape.map((rect) => rect.inflate(_bleed)));
  if (hole.isEmpty) {
    _multiply(canvas, path, color);
    return;
  }
  canvas
    ..save()
    ..clipPath(_outside(path.getBounds(), _merged([...hole])));
  _multiply(canvas, path, color);
  canvas.restore();
}

/// [bounds] with [merged], a shape whose contours do not overlap, cut out
/// by even-odd filling. Any part of [merged] past [bounds] is filled, where
/// nothing is drawn.
Path _outside(Rect bounds, Path merged) => Path()
  ..fillType = PathFillType.evenOdd
  ..addRect(bounds)
  ..addPath(merged, Offset.zero);

void _multiply(Canvas canvas, Path path, Color color) => canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..blendMode = BlendMode.multiply,
    );
