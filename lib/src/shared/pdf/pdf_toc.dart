import 'package:flutter/foundation.dart' show immutable, listEquals;

/// Where a document's table of contents came from.
enum PdfTocSource {
  /// The PDF's own outline — its bookmarks — as its author wrote them.
  outline,

  /// Headings inferred from the document's indexed text, which a reader
  /// should trust less than an outline.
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
