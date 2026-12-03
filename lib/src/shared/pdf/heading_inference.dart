import 'dart:math' as math;

import 'pdf_document_view.dart';
import 'pdf_toc.dart';

/// A table of contents inferred from a document's indexed text, for a PDF
/// with no outline of its own; empty when too few headings turn up to be
/// worth one.
///
/// The indexer has already said which blocks are headings; what it does not
/// say is how they nest. That comes from one of:
///
/// - **Numbering**, where most headings start `2`, `2.3`, `2.3.1`: the
///   count of numbers is the depth.
/// - Otherwise **size, then indent.** A heading block's box is tight
///   around its glyphs, so a one-line heading's height is its font size.
///   Sizes are grouped at the gaps between them wider than OCR's jitter,
///   the larger group nesting the smaller; see [_sameSize]. Within a size,
///   the less indented nests the more: a man page's subsections are too
///   little smaller than its sections to tell, but further in. A heading
///   the indexer calls the title, or a lone heading larger than all the
///   rest, is the document's title: at the top, holding nothing.
List<PdfTocEntry> inferHeadings(List<PdfTextBlock> blocks) {
  final headings = [
    for (final block in blocks)
      if (_Heading.from(block) case final heading?) heading,
  ];
  _place(headings, blocks);
  if (headings.length < _fewestHeadings) return const [];
  final levels = _numberedLevels(headings) ?? _layoutLevels(headings);
  return _tree(headings, levels);
}

/// Places each of [headings] in its column, measures its indent from that
/// column's edge, and puts them in the order a reader meets them: by page,
/// then by column, then down the page. The indexer's reading order is not
/// always that — it can give a heading at the foot of a page before those
/// above it — and a heading out of order nests under the wrong one.
///
/// A block starting right of the middle of its page's text, from the
/// leftmost block's left edge to the rightmost block's right edge, is in
/// the second column; no more than two columns are told apart. A column's
/// edge is where its leftmost block starts.
void _place(List<_Heading> headings, List<PdfTextBlock> blocks) {
  final spans = <int, (double, double)>{};
  for (final PdfTextBlock(:box) in blocks) {
    final left = math.min(box.left, box.right);
    final right = math.max(box.left, box.right);
    spans[box.page] = switch (spans[box.page]) {
      (final from, final to) => (math.min(from, left), math.max(to, right)),
      null => (left, right),
    };
  }
  int columnOf(int page, double left) => switch (spans[page]) {
        (final from, final to) when left > (from + to) / 2 => 1,
        _ => 0,
      };
  final edges = <(int, int), double>{};
  for (final PdfTextBlock(:box) in blocks) {
    final left = math.min(box.left, box.right);
    final key = (box.page, columnOf(box.page, left));
    edges[key] = math.min(edges[key] ?? left, left);
  }
  for (final h in headings) {
    h
      ..column = columnOf(h.page, h.left)
      ..indent = h.left - (edges[(h.page, h.column)] ?? h.left);
  }
  headings.sort(
    (a, b) => a.page != b.page
        ? a.page - b.page
        : a.column != b.column
            ? a.column - b.column
            : b.top.compareTo(a.top),
  );
}

/// Fewer headings than this make no table of contents worth opening.
const _fewestHeadings = 2;

/// Average glyph advance as a fraction of the font size, for guessing how
/// many lines a block holds.
const _advance = 0.5;

/// More lines than this and a "heading" is a paragraph the indexer
/// mislabelled.
const _mostLines = 2;

/// Longer than this and a "heading" is a paragraph the indexer mislabelled.
const _longestTitle = 120;

/// Consecutive sizes, largest first, closer than this ratio are one size:
/// OCR's boxes for headings of one size differ by up to a tenth from one to
/// the next. Heading sizes a smaller step apart — a major second, 1.125,
/// as in Google Docs' 16 and 14 points — are one size too.
const _sameSize = 1.15;

/// Indents closer than this, in points, are one indent.
const _sameIndent = 6.0;

/// Headings deeper than this are shown at this depth.
const _deepest = 4;

final _numbering = RegExp(r'^(\d+(?:\.\d+)*)\.?\s+\S');
final _letter = RegExp(r'\p{L}', unicode: true);

class _Heading {
  _Heading({
    required this.title,
    required this.page,
    required this.top,
    required this.left,
    required this.size,
    required this.isTitle,
  });

  /// [block] as a heading; null when it isn't labelled one, or looks like
  /// something else the indexer labelled one: an option or a path (`-p
  /// paper`, `/usr/bin/foo2zjs`), text with no letter in it (a lone
  /// number), a paragraph, or a box of no finite size.
  static _Heading? from(PdfTextBlock block) {
    final isTitle = block.label == 'title';
    if (!isTitle && block.label != 'section_header') return null;
    final title = block.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (title.isEmpty ||
        title.length > _longestTitle ||
        title.startsWith('-') ||
        title.startsWith('/') ||
        !_letter.hasMatch(title)) {
      return null;
    }
    final box = block.box;
    final width = (box.right - box.left).abs();
    final height = (box.top - box.bottom).abs();
    if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
      return null;
    }
    final lines = linesIn(
      characters: title.replaceAll(' ', '').length,
      width: width,
      height: height,
    );
    if (lines > _mostLines) return null;
    return _Heading(
      title: title,
      page: box.page,
      top: math.max(box.top, box.bottom),
      left: math.min(box.left, box.right),
      size: height / lines,
      isTitle: isTitle,
    );
  }

  final String title;
  final int page;
  final double top;
  final double left;

  /// The font size, in points, estimated from the box.
  final double size;
  final bool isTitle;

  /// The column the heading is in on its page, 0 or 1, and how far in it
  /// starts from that column's edge; see [_place].
  var column = 0;
  var indent = 0.0;
}

/// How many lines [characters] fill in a box [width] by [height]: n lines
/// of size height/n hold about n·width / (advance·height/n) characters.
int linesIn({
  required int characters,
  required double width,
  required double height,
}) =>
    math.max(1, math.sqrt(characters * _advance * height / width).round());

/// Each heading's depth, 1-based, from its numbering; null unless most
/// headings are numbered. An unnumbered heading in a numbered document —
/// *Contents*, *Abstract*, an *Example* between two sections — has no
/// depth: see [_tree].
List<int?>? _numberedLevels(List<_Heading> headings) {
  final depths = [
    for (final heading in headings)
      switch (_numbering.firstMatch(heading.title)) {
        final match? => '.'.allMatches(match.group(1)!).length + 1,
        null => null,
      },
  ];
  final numbered = depths.whereType<int>().length;
  if (numbered * 2 <= headings.length) return null;
  return [
    for (final depth in depths)
      if (depth == null) null else math.min(depth, _deepest),
  ];
}

/// Each heading's depth, 1-based, from its size and then its indent; 0 for
/// the document's title.
List<int> _layoutLevels(List<_Heading> headings) {
  final sizes = _groups(
    headings.where((h) => !h.isTitle).map((h) => h.size),
    apart: (smaller, larger) => larger / smaller > _sameSize,
  );
  // A lone heading of a size of its own, above all the others, is the
  // document's title, not a chapter holding all the rest.
  final titleSize =
      sizes.length > 1 && sizes.first.count == 1 ? sizes.first.top : null;
  int sizeOf(_Heading h) => _groupOf(sizes, h.size);

  // Indents negated, so the least indented groups first.
  final lefts = <int, List<double>>{};
  for (final h in headings) {
    (lefts[sizeOf(h)] ??= []).add(-h.indent);
  }
  final indents = {
    for (final MapEntry(:key, :value) in lefts.entries)
      key: _groups(
        value,
        apart: (a, b) => b - a > _sameIndent,
        // An indent only one heading of its size has is taken for a centred
        // heading, not a tier.
        fewest: 2,
      ),
  };

  bool isTitle(_Heading h) => h.isTitle || h.size == titleSize;
  final keys = [
    for (final h in headings)
      (sizeOf(h), _groupOf(indents[sizeOf(h)]!, -h.indent)),
  ];
  final ranks = {
    for (final (i, h) in headings.indexed)
      if (!isTitle(h)) keys[i],
  }.toList()
    ..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
  return [
    for (final (i, h) in headings.indexed)
      isTitle(h) ? 0 : math.min(ranks.indexOf(keys[i]) + 1, _deepest),
  ];
}

typedef _Group = ({double top, int count});

/// [values] grouped, largest first, breaking wherever two consecutive
/// values are [apart]: each group as its largest value and its size.
/// Groups of fewer than [fewest] are dropped, unless that would drop them
/// all; [_groupOf] then puts their values in the nearest larger group kept,
/// or the largest kept when none is larger.
List<_Group> _groups(
  Iterable<double> values, {
  required bool Function(double smaller, double larger) apart,
  int fewest = 1,
}) {
  final sorted = values.toList()..sort((a, b) => b.compareTo(a));
  final groups = <_Group>[];
  double? previous;
  for (final value in sorted) {
    if (previous == null || apart(value, previous)) {
      groups.add((top: value, count: 1));
    } else {
      groups.last = (top: groups.last.top, count: groups.last.count + 1);
    }
    previous = value;
  }
  final kept = groups.where((g) => g.count >= fewest).toList();
  return kept.isEmpty ? groups : kept;
}

/// The index of the group [value] falls in: the last whose largest value
/// is at least it, or the first when it is above them all.
int _groupOf(List<_Group> groups, double value) =>
    math.max(0, groups.lastIndexWhere((g) => g.top >= value));

/// [headings], depths [levels], nested in reading order: each under the
/// last heading shallower than it. A depth of 0 is a title: at the top,
/// holding nothing, and closing every heading before it. A heading with no
/// depth is at the top, holding nothing, and closes none: the headings
/// after it nest as if it weren't there.
List<PdfTocEntry> _tree(List<_Heading> headings, List<int?> levels) {
  final roots = <_Node>[];
  final open = <_Node>[];
  for (final (i, heading) in headings.indexed) {
    final level = levels[i];
    if (level == null) {
      roots.add(_Node(heading, 0));
      continue;
    }
    final node = _Node(heading, level);
    while (open.isNotEmpty && open.last.level >= node.level) {
      open.removeLast();
    }
    (open.isEmpty ? roots : open.last.children).add(node);
    if (node.level > 0) open.add(node);
  }
  return [for (final node in roots) node.entry()];
}

class _Node {
  _Node(this.heading, this.level);

  final _Heading heading;
  final int level;
  final children = <_Node>[];

  PdfTocEntry entry() => PdfTocEntry(
        title: heading.title,
        page: heading.page,
        top: heading.top,
        children: [for (final child in children) child.entry()],
      );
}
