import 'dart:async';
import 'dart:typed_data';

import 'package:collection/collection.dart' show IterableIntegerExtension;
import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:flutter/widgets.dart';
import 'package:signals_flutter/signals_flutter.dart';

import 'pdf_toc.dart';

/// What the open document is showing, for the pane around it to read.
@immutable
class PdfViewStatus {
  const PdfViewStatus({
    this.pageNumber,
    this.pageCount,
    this.hasSelection = false,
    this.searching = false,
    this.matchCount = 0,
    this.currentMatch,
    this.textlessPages = const {},
    this.checkedEveryPage = false,
    this.onlyPages,
    this.readingPosition,
    this.jumpedTo,
    this.scrollProgress,
  });

  /// The page being read, 1-based: the page shown with the largest share
  /// of its own height in view, the first on a tie; with none in view, the
  /// first shown below the view's top, else the last shown. Null until the
  /// document has laid out.
  final int? pageNumber;
  final int? pageCount;

  /// Whether text is selected, which is when *Ask about this* is offered.
  final bool hasSelection;

  /// Whether a search is still scanning pages.
  final bool searching;
  final int matchCount;

  /// The current match, 0-based; null with no matches.
  final int? currentMatch;

  /// Pages found to carry no text of their own — scans, typically — so
  /// nothing on them can be selected or searched. Pages are checked after
  /// the document opens, so this grows as they are.
  final Set<int> textlessPages;

  /// Whether the check for text of its own has gone through every page, so
  /// [textlessPages] grows no further; a page whose text can't be read is
  /// left out of it.
  final bool checkedEveryPage;

  /// The only pages shown, 1-based; null when every page is.
  final Set<int>? onlyPages;

  /// Where the reader is, to place them among the document's headings: the
  /// point on the reading line (see [PdfDocumentController]), or on the
  /// view's bottom edge once the view has scrolled to the document's end,
  /// where the last headings can never rise to the line. Null until the
  /// document has laid out.
  final PdfReadingPosition? readingPosition;

  /// The Contents entry last jumped to, while the jump lands and while the
  /// view stays where it left it; null otherwise. [readingPosition] can't
  /// name it: entries can share a start, and near the document's end a jump
  /// stops short of the reading line. Compared by identity, since two equal
  /// entries are still different rows.
  final PdfTocEntry? jumpedTo;

  /// How far down the pages shown the view has scrolled, from 0 at their
  /// top to 1 at their end. Null until they have laid out, and while all of
  /// them fit in the view.
  final double? scrollProgress;

  PdfViewStatus copyWith({
    int? pageNumber,
    int? pageCount,
    bool? hasSelection,
    bool? searching,
    int? matchCount,
    int? Function()? currentMatch,
    Set<int>? textlessPages,
    bool? checkedEveryPage,
    Set<int>? Function()? onlyPages,
    PdfReadingPosition? readingPosition,
    PdfTocEntry? Function()? jumpedTo,
    double? Function()? scrollProgress,
  }) =>
      PdfViewStatus(
        pageNumber: pageNumber ?? this.pageNumber,
        pageCount: pageCount ?? this.pageCount,
        hasSelection: hasSelection ?? this.hasSelection,
        searching: searching ?? this.searching,
        matchCount: matchCount ?? this.matchCount,
        currentMatch: currentMatch == null ? this.currentMatch : currentMatch(),
        textlessPages: textlessPages == null
            ? this.textlessPages
            : Set.unmodifiable(textlessPages),
        checkedEveryPage: checkedEveryPage ?? this.checkedEveryPage,
        onlyPages: onlyPages == null ? this.onlyPages : onlyPages(),
        readingPosition: readingPosition ?? this.readingPosition,
        jumpedTo: jumpedTo == null ? this.jumpedTo : jumpedTo(),
        scrollProgress:
            scrollProgress == null ? this.scrollProgress : scrollProgress(),
      );

  @override
  bool operator ==(Object other) =>
      other is PdfViewStatus &&
      other.pageNumber == pageNumber &&
      other.pageCount == pageCount &&
      other.hasSelection == hasSelection &&
      other.searching == searching &&
      other.matchCount == matchCount &&
      other.currentMatch == currentMatch &&
      setEquals(other.textlessPages, textlessPages) &&
      other.checkedEveryPage == checkedEveryPage &&
      setEquals(other.onlyPages, onlyPages) &&
      other.readingPosition == readingPosition &&
      identical(other.jumpedTo, jumpedTo) &&
      other.scrollProgress == scrollProgress;

  @override
  int get hashCode => Object.hash(
        pageNumber,
        pageCount,
        hasSelection,
        searching,
        matchCount,
        currentMatch,
        Object.hashAllUnordered(textlessPages),
        checkedEveryPage,
        onlyPages == null ? null : Object.hashAllUnordered(onlyPages!),
        readingPosition,
        identityHashCode(jumpedTo),
        scrollProgress,
      );
}

/// The selected text, whitespace collapsed, and the page it starts on.
final class PdfSelectedText {
  const PdfSelectedText({required this.text, required this.pageNumber});

  final String text;
  final int pageNumber;
}

/// One box on a page of the document, in PDF points with the origin at the
/// page's bottom left, as the PDF's own coordinates are.
@immutable
class PdfPassageBox {
  const PdfPassageBox({
    required this.page,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  /// The 1-based page the box is on.
  final int page;
  final double left;
  final double top;
  final double right;
  final double bottom;

  @override
  bool operator ==(Object other) =>
      other is PdfPassageBox &&
      other.page == page &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(page, left, top, right, bottom);
}

/// A passage to mark in the document: the [anchor] it is about, drawn as the
/// current match is, over a fainter wash on its [context].
@immutable
class PdfPassage {
  const PdfPassage({required this.anchor, this.context = const []});

  final List<PdfPassageBox> anchor;
  final List<PdfPassageBox> context;

  /// The page to show the passage on: the lowest its anchor is on, else
  /// the lowest its context is on; null when it has no boxes at all.
  int? get firstPage => _lowestPage(anchor) ?? _lowestPage(context);

  static int? _lowestPage(List<PdfPassageBox> boxes) =>
      boxes.map((box) => box.page).minOrNull;

  /// The passage as a document of [pageCount] pages can mark it: its boxes
  /// on the pages it has; null when it has none of them.
  PdfPassage? inDocument(int pageCount) {
    final kept = pagesInDocument(pages, pageCount: pageCount);
    if (kept == null) return null;
    return PdfPassage(
      anchor: [...anchor.where((box) => kept.contains(box.page))],
      context: [...context.where((box) => kept.contains(box.page))],
    );
  }

  /// Every page the passage has a box on.
  Set<int> get pages => {
        for (final box in [...anchor, ...context]) box.page
      };

  @override
  bool operator ==(Object other) =>
      other is PdfPassage &&
      listEquals(other.anchor, anchor) &&
      listEquals(other.context, context);

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(anchor), Object.hashAll(context));
}

/// A block of the document's text as it was indexed — read by OCR where a
/// page has no text of its own — and the [box] it was read from.
@immutable
class PdfTextBlock {
  const PdfTextBlock({required this.box, required this.text, this.label});

  final PdfPassageBox box;
  final String text;

  /// What the indexer took the block for — `text`, `section_header`,
  /// `title`, `page_header`…; null when it didn't say.
  final String? label;

  @override
  bool operator ==(Object other) =>
      other is PdfTextBlock &&
      other.box == box &&
      other.text == text &&
      other.label == label;

  @override
  int get hashCode => Object.hash(box, text, label);
}

/// Drives an open document. The pane holds one per document it shows; the
/// real one wraps pdfrx, and tests supply a fake so no widget test loads
/// PDFium.
///
/// Going to a place in the document (a page, a paging key's step, a
/// Contents entry, a passage, a link in the PDF) keeps the zoom. It puts the
/// place's top-left corner at the start of the reading line: a short way
/// below the view's top, and the same way in from its left edge, as near as
/// the document's edges allow. A place nearer its page's top or left edge
/// than that goes with the page's edge at the view's. A place with no left
/// starts at its page's left edge. [goToPage] with a page outside the
/// document goes to the nearest one in it; a link to no page of the
/// document goes nowhere. A search scrolls its match into view as pdfrx's
/// `ensureVisible` does.
abstract interface class PdfDocumentController {
  ReadonlySignal<PdfViewStatus> get status;

  /// Puts [pageNumber]'s top at the view's top, as near as the document's
  /// end allows.
  Future<void> goToPage(int pageNumber);
  Future<void> zoomIn();
  Future<void> zoomOut();

  /// Starts a search for [query], replacing any previous one. An empty query
  /// clears it.
  void search(String query);
  Future<void> nextMatch();
  Future<void> previousMatch();

  /// Takes the selected text for a quote and clears the selection; null when
  /// nothing is selected. A document that forbids copying its text has no
  /// selection, so its text is never taken.
  Future<PdfSelectedText?> takeSelection();

  /// Marks [passage] in the document, replacing any passage marked before;
  /// null clears the marks. With [reveal], it also goes to its first page's
  /// anchor, or with no anchor its context; without, the view stays where
  /// it is.
  Future<void> showPassage(PdfPassage? passage, {bool reveal = true});

  /// Takes [blocks] — the document's text as it was indexed — and makes
  /// those on pages without text of their own targets that report a tap to
  /// [PdfDocumentViewRequest.onTextBlockTap]. [framed] outlines every block,
  /// on every page; [selected], if given, is drawn as chosen. Null drops
  /// them.
  void showTextBlocks(
    List<PdfTextBlock>? blocks, {
    PdfTextBlock? selected,
    bool framed = false,
  });

  /// Shows only [pages], 1-based, hiding the rest without renumbering any;
  /// null shows every page. A search match on a hidden page shows every
  /// page again before going to it.
  void showOnlyPages(Set<int>? pages);

  /// The document's outline — its bookmarks — as table of contents
  /// entries; empty when it has none.
  Future<List<PdfTocEntry>> loadOutline();

  /// The headings a tagged PDF marks as H1–H6, nested by level; empty when
  /// the document is not tagged or not ready. Throws when reading the tags
  /// fails.
  Future<List<PdfTocEntry>> loadTaggedHeadings();

  /// Goes to where [entry] starts, or to its page's top when it has no
  /// height. Shows every page first when its page is hidden.
  Future<void> goToEntry(PdfTocEntry entry);
}

/// Everything a document view needs to open one document.
@immutable
class PdfDocumentViewRequest {
  const PdfDocumentViewRequest({
    required this.sourceName,
    required this.onReady,
    required this.onLoadFailed,
    required this.passwordProvider,
    this.bytes,
    this.uri,
    this.initialPage = 1,
    this.onAskAbout,
    this.onTextBlockTap,
  }) : assert(
          (bytes == null) != (uri == null),
          'a document opens from bytes or from a URI',
        );

  /// The document's bytes, already fetched; or null when [uri] is given.
  final Uint8List? bytes;

  /// A public URL to load without credentials; or null when [bytes] is given.
  final Uri? uri;

  /// Names the document to pdfrx's caches; identifiers only.
  final String sourceName;
  final int initialPage;

  /// Called once the document is open, with the controller that drives it;
  /// its status already reports the page count.
  final void Function(PdfDocumentController controller) onReady;

  /// Called when the document cannot be opened: a load that failed, a
  /// password that was never given, a file that is not a PDF.
  final void Function(Object error, StackTrace? stackTrace) onLoadFailed;

  /// Asked for a password, again after each wrong one; null gives up.
  final FutureOr<String?> Function() passwordProvider;

  /// Called from the document's context menu with text selected. Null hides
  /// the *Ask about this* entry.
  final VoidCallback? onAskAbout;

  /// Called when one of the blocks [PdfDocumentController.showTextBlocks]
  /// shows is tapped.
  final void Function(PdfTextBlock block)? onTextBlockTap;
}

/// Builds the widget that shows one document. Injected so tests can stand
/// in for pdfrx.
typedef PdfDocumentViewFactory = Widget Function(
  PdfDocumentViewRequest request,
);

/// Whether a document of [pageCount] pages has [page], 1-based.
bool pageInDocument(int page, {required int pageCount}) =>
    page >= 1 && page <= pageCount;

/// The pages of [pages] a document of [pageCount] pages has, unmodifiable;
/// null — every page — when [pages] is null or names none of them.
Set<int>? pagesInDocument(Set<int>? pages, {required int pageCount}) {
  if (pages == null) return null;
  final kept = {
    for (final page in pages)
      if (pageInDocument(page, pageCount: pageCount)) page,
  };
  return kept.isEmpty ? null : Set.unmodifiable(kept);
}
