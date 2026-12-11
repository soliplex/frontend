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
    this.placeUnknown = false,
    this.children = const [],
  });

  final String title;

  /// The 1-based page the heading is on.
  final int page;

  /// How far up the page the heading sits, in PDF points from the page's
  /// bottom; null when only the page is known. With [placeUnknown] set, it
  /// is where the heading before it on the page starts, or null with none.
  /// Measured on the page as stored, unturned, while jumps and the Contents
  /// mark read it on the page as shown: on a page with a rotation they miss
  /// the heading.
  final double? top;

  /// True for a tagged heading whose place on its page can't be found,
  /// though its text is known. The last heading before it with a known
  /// place stands in for it. [top] is where that heading starts when both
  /// are on one page, and null otherwise. The Contents marks that heading,
  /// never this one.
  final bool placeUnknown;
  final List<PdfTocEntry> children;

  @override
  bool operator ==(Object other) =>
      other is PdfTocEntry &&
      other.title == title &&
      other.page == page &&
      other.top == top &&
      other.placeUnknown == placeUnknown &&
      listEquals(other.children, children);

  @override
  int get hashCode =>
      Object.hash(title, page, top, placeUnknown, Object.hashAll(children));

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
/// than it; one with none shallower before it is a top-level entry. A
/// heading with no height becomes an entry with [PdfTocEntry.placeUnknown]
/// set.
List<PdfTocEntry> nestHeadings(List<PdfLeveledHeading> headings) {
  final roots = <_Nest>[];
  final open = <_Nest>[];
  _Nest? before;
  for (final heading in headings) {
    final node = _Nest(
      heading,
      top: heading.top ??
          (before != null && before.heading.page == heading.page
              ? before.top
              : null),
    );
    while (open.isNotEmpty && open.last.heading.level >= heading.level) {
      open.removeLast();
    }
    (open.isEmpty ? roots : open.last.children).add(node);
    open.add(node);
    before = node;
  }
  return [for (final node in roots) node.entry()];
}

class _Nest {
  _Nest(this.heading, {required this.top});

  final PdfLeveledHeading heading;
  final double? top;
  final children = <_Nest>[];

  PdfTocEntry entry() => PdfTocEntry(
        title: heading.title,
        page: heading.page,
        top: top,
        placeUnknown: heading.top == null,
        children: [for (final child in children) child.entry()],
      );
}
