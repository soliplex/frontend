import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';
import 'package:soliplex_client/src/domain/document_ref.dart';

/// A cited figure the backend shipped inline: a picture [ref] with its decoded
/// [bytes] and optional [caption].
///
/// Equality compares [ref] and [caption] by value but deliberately excludes
/// [bytes]: a picture self_ref is content-addressed, so an equal ref implies
/// equal bytes, and comparing them would diff megabytes of image data to gate
/// a widget rebuild. (If the backend ever reissued different bytes for an
/// unchanged ref, a rebuild-gated widget could show a stale figure.)
@immutable
class Figure {
  /// Creates a cited figure.
  const Figure({required this.ref, required this.bytes, this.caption});

  /// Picture self_ref (e.g. `#/pictures/0`).
  final String ref;

  /// Decoded image bytes.
  final Uint8List bytes;

  /// Caption text, or null when the backend shipped none.
  final String? caption;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Figure && other.ref == ref && other.caption == caption;

  @override
  int get hashCode => Object.hash(ref, caption);
}

/// A stable, frontend-owned citation reference.
///
/// Unlike schema types (which mirror the backend wire format and may change),
/// SourceReference is controlled by the frontend and provides a stable API
/// for UI components to display citation information.
@immutable
class SourceReference {
  /// Creates a source reference.
  const SourceReference({
    required this.documentId,
    required this.documentUri,
    required this.content,
    required this.chunkId,
    List<String> chunkIds = const [],
    this.documentTitle,
    this.sourceUrl,
    this.headings = const [],
    this.pageNumbers = const [],
    this.docItemRefs = const [],
    this.chunkDocItemRefs = const [],
    this.chunkPageNumbers = const [],
    this.figures = const [],
    this.index,
    this.database,
  }) : _chunkIds = chunkIds;

  /// Unique identifier for the document.
  final String documentId;

  /// URI to access the document.
  final String documentUri;

  /// The cited text content.
  final String content;

  /// Unique identifier for this chunk within the document.
  final String chunkId;

  /// Every chunk this citation stands for: several when it merged more than
  /// one search hit, [chunkId] among them. Their own items are the passage to
  /// highlight; [chunkDocItemRefs] holds [chunkId]'s alone. A citation that
  /// reports none stands for [chunkId] alone.
  List<String> get chunkIds => _chunkIds.isEmpty ? [chunkId] : _chunkIds;

  final List<String> _chunkIds;

  /// Human-readable document title, if available.
  final String? documentTitle;

  /// The document's clickable origin URL, from the cited document's
  /// `source_url` metadata. Null when the backend shipped no usable web URL.
  final Uri? sourceUrl;

  /// The cited chunk's heading path, outermost first, without empty headings.
  /// For a citation that merged several chunks, the path of the one it cites;
  /// empty when the citation does not report that path, or the chunk sits
  /// under no heading.
  final List<String> headings;

  /// Page numbers where this content appears.
  final List<int> pageNumbers;

  /// The doc-item refs the model saw for this citation. Sent to the
  /// visualization endpoint only when the user asks for the context the answer
  /// used, so the highlight then covers the cited passage.
  final List<String> docItemRefs;

  /// The doc-item refs of the cited chunk itself, as stored with it — the
  /// items the visualization draws as the matched chunk. [docItemRefs] covers
  /// the whole cited passage: these, plus the context search added around
  /// them, less any a size budget clipped. Empty when the citation does not
  /// report them, so an empty list does not mean the chunk has none.
  final List<String> chunkDocItemRefs;

  /// The pages the cited chunk itself appears on, where [pageNumbers] covers
  /// the whole cited passage. Empty when the citation does not report them.
  final List<int> chunkPageNumbers;

  /// The cited figures the backend shipped inline (a picture ref with its
  /// decoded bytes and optional caption). Only figures that resolved to
  /// in-state bytes appear here; refs without bytes remain viewable via chunk
  /// visualization. Empty for text-only citations.
  final List<Figure> figures;

  /// Display index for numbered citations.
  final int? index;

  /// The name of the RAG database the cited chunk came from, as the backend
  /// reports it (`source` on the citation). Chunk ids repeat between copies
  /// of a database, so the visualization endpoint is told which one to ask.
  /// Null for a citation whose capability reports no `source`.
  final String? database;

  /// Formats page numbers for display.
  ///
  /// Returns:
  /// - `null` if no page numbers
  /// - `"p.5"` for single page
  /// - `"p.1-3"` for consecutive pages
  /// - `"p.1, 5, 10"` for non-consecutive pages
  String? get formattedPageNumbers {
    if (pageNumbers.isEmpty) return null;
    if (pageNumbers.length == 1) return 'p.${pageNumbers.first}';

    final sorted = [...pageNumbers]..sort();

    var isConsecutive = true;
    for (var i = 1; i < sorted.length; i++) {
      if (sorted[i] != sorted[i - 1] + 1) {
        isConsecutive = false;
        break;
      }
    }

    if (isConsecutive) {
      return 'p.${sorted.first}-${sorted.last}';
    } else {
      return 'p.${sorted.join(', ')}';
    }
  }

  /// [documentUri] decomposed into the document it lives in and the chain of
  /// attachment names leading to it.
  DocumentRef get _document => DocumentRef.parse(documentUri);

  /// The filename [documentUri] addresses — the attachment's own name when the
  /// URI addresses a file embedded in another document — or null when the URI
  /// names no file.
  ///
  /// Null is also what tells a surface rendering both a label and a title row
  /// that [displayTitle] has fallen back to [documentTitle], and so is already
  /// showing it.
  String? get fileName => _document.displayName;

  /// Returns a display-friendly title for the source reference.
  ///
  /// Uses [fileName], falling back to [documentTitle], then to
  /// "Unknown Document".
  ///
  /// The filename wins because it identifies the file the chunk came from: it
  /// names a cited attachment rather than the document it was embedded in.
  /// [documentTitle] is absent unless the backend is configured to generate
  /// titles, and a generated title is non-deterministic and can collide across
  /// documents.
  String get displayTitle {
    final name = fileName;
    if (name != null) return name;

    final title = documentTitle?.trim();
    if (title != null && title.isNotEmpty) return title;

    return 'Unknown Document';
  }

  /// The documents the cited file is embedded in, outermost first, or empty
  /// when it is not embedded in one.
  ///
  /// Read out of [documentUri], so these are names rather than verified
  /// documents: nothing here confirms one exists or is retrievable.
  List<String> get ancestorNames => _document.ancestorNames;

  /// Whether the cited file is a PDF.
  ///
  /// Reads the extension off [fileName], so a page fragment does not hide it
  /// and an embedded file is typed as itself rather than as its container.
  /// [documentUri] is consulted as well, because a URI that carries its
  /// filename in a query string names no `.pdf` file — dropping the raw test
  /// would take the page preview away from one.
  ///
  /// Either signal is enough: a missing preview is a feature silently gone,
  /// while an offered one that has no rasters lands on an empty state that
  /// already exists.
  bool get isPdf =>
      (fileName?.toLowerCase().endsWith('.pdf') ?? false) ||
      documentUri.toLowerCase().endsWith('.pdf');

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! SourceReference) return false;
    const listEquals = ListEquality<dynamic>();
    return documentId == other.documentId &&
        documentUri == other.documentUri &&
        content == other.content &&
        chunkId == other.chunkId &&
        listEquals.equals(chunkIds, other.chunkIds) &&
        documentTitle == other.documentTitle &&
        sourceUrl == other.sourceUrl &&
        listEquals.equals(headings, other.headings) &&
        listEquals.equals(pageNumbers, other.pageNumbers) &&
        listEquals.equals(docItemRefs, other.docItemRefs) &&
        listEquals.equals(chunkDocItemRefs, other.chunkDocItemRefs) &&
        listEquals.equals(chunkPageNumbers, other.chunkPageNumbers) &&
        const ListEquality<Figure>().equals(figures, other.figures) &&
        index == other.index &&
        database == other.database;
  }

  @override
  int get hashCode => Object.hash(
        documentId,
        documentUri,
        content,
        chunkId,
        const ListEquality<String>().hash(chunkIds),
        documentTitle,
        sourceUrl,
        const ListEquality<String>().hash(headings),
        const ListEquality<int>().hash(pageNumbers),
        const ListEquality<String>().hash(docItemRefs),
        const ListEquality<String>().hash(chunkDocItemRefs),
        const ListEquality<int>().hash(chunkPageNumbers),
        const ListEquality<Figure>().hash(figures),
        index,
        database,
      );

  @override
  String toString() => 'SourceReference('
      'documentId: $documentId, '
      'chunkId: $chunkId, '
      'index: $index)';
}
