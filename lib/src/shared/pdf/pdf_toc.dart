import 'package:flutter/foundation.dart' show immutable, listEquals;

/// Where a document's table of contents came from.
enum PdfTocSource {
  /// The PDF's own outline — its bookmarks — as its author wrote them.
  outline,

  /// The headings a tagged PDF marks as H1–H6.
  tags,

  /// Headings inferred from the document's indexed text, which a reader
  /// should trust less than an outline or tags.
  inferred,
}

/// A point a reader has reached: a 1-based [page], and how far up it, in
/// PDF points from the page's bottom, as [PdfTocEntry.top] measures.
typedef PdfReadingPosition = ({int page, double top});

/// One heading of a table of contents, and the headings under it.
@immutable
class PdfTocEntry {
  const PdfTocEntry({
    required this.title,
    required this.page,
    this.top,
    this.children = const [],
  });

  final String title;

  /// The 1-based page the heading is on.
  final int page;

  /// How far up the page the heading sits, in PDF points from the page's
  /// bottom; null when only the page is known.
  final double? top;
  final List<PdfTocEntry> children;

  @override
  bool operator ==(Object other) =>
      other is PdfTocEntry &&
      other.title == title &&
      other.page == page &&
      other.top == top &&
      listEquals(other.children, children);

  @override
  int get hashCode => Object.hash(title, page, top, Object.hashAll(children));

  @override
  String toString() => 'PdfTocEntry($title, p.$page, ${children.length} under)';
}

/// A document's table of contents: its top-level [entries], and where they
/// came from.
@immutable
class PdfToc {
  const PdfToc({required this.source, required this.entries});

  final PdfTocSource source;
  final List<PdfTocEntry> entries;

  @override
  bool operator ==(Object other) =>
      other is PdfToc &&
      other.source == source &&
      listEquals(other.entries, entries);

  @override
  int get hashCode => Object.hash(source, Object.hashAll(entries));
}

/// A heading at [level] 1 (outermost) to 6, before [nestHeadings] places
/// it under its parent.
typedef PdfLeveledHeading = ({int level, String title, int page, double? top});

/// [headings], in reading order, nested each under the last one shallower
/// than it; one with none shallower before it is a top-level entry.
List<PdfTocEntry> nestHeadings(List<PdfLeveledHeading> headings) {
  final roots = <_Nest>[];
  final open = <_Nest>[];
  for (final heading in headings) {
    final node = _Nest(heading);
    while (open.isNotEmpty && open.last.heading.level >= heading.level) {
      open.removeLast();
    }
    (open.isEmpty ? roots : open.last.children).add(node);
    open.add(node);
  }
  return [for (final node in roots) node.entry()];
}

class _Nest {
  _Nest(this.heading);

  final PdfLeveledHeading heading;
  final children = <_Nest>[];

  PdfTocEntry entry() => PdfTocEntry(
        title: heading.title,
        page: heading.page,
        top: heading.top,
        children: [for (final child in children) child.entry()],
      );
}
