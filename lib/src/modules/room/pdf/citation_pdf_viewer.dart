import 'dart:async';
import 'dart:typed_data';

import 'package:collection/collection.dart' show IterableIntegerExtension;
import 'package:flutter/material.dart';
import 'package:soliplex_client/soliplex_client.dart'
    show
        CancelledException,
        DocumentBoxes,
        NotFoundException,
        PassageBox,
        SoliplexApi,
        SourceReference;
import 'package:soliplex_design/soliplex_design.dart';

import '../../../shared/pdf/pdf_document_view.dart';
import '../../../shared/pdf/pdf_fetch_failure.dart';
import '../../../shared/pdf/pdf_source.dart';
import 'passage_failure.dart';
import 'pdf_quote.dart';
import 'pdf_targets.dart';

/// Builds the viewer for a cited document: [source] opened at [page], with
/// [passage] marked once it is known, [banner] under its header, and
/// [citedPages] — the pages its citations come from — offered to show
/// alone; it tells [onPageCount] the document's page count once open.
typedef CitationPaneBuilder = Widget Function(
  PdfViewerSource source, {
  required int page,
  required PdfPassage? passage,
  required Widget banner,
  required Set<int>? citedPages,
  required void Function(int pageCount) onPageCount,
});

/// A cited document in the viewer, at the passage of the citation it was
/// opened from, with a strip naming that citation and stepping between the
/// thread's others in the same document.
///
/// Each citation's passage is asked of the server when it shows, and kept
/// once had; a failure asking again may mend is asked again the next time.
/// Until it arrives the viewer opens at the citation's page, or the first
/// when it names none; if it cannot be had, the strip says so, with the page
/// when the citation names one.
class CitationPdfViewer extends StatefulWidget {
  const CitationPdfViewer({
    super.key,
    required this.target,
    required this.api,
    required this.pane,
    required this.onUnavailable,
  });

  final CitationPdfTarget target;
  final SoliplexApi api;
  final CitationPaneBuilder pane;

  /// The server has no PDF for the document — no original is stored for it,
  /// the original is not a PDF, or the server predates the route — called
  /// with the citation showing, so its pages can be shown another way.
  final void Function(SourceReference citation) onUnavailable;

  @override
  State<CitationPdfViewer> createState() => _CitationPdfViewerState();
}

class _CitationPdfViewerState extends State<CitationPdfViewer> {
  late int _index = widget.target.active;

  /// What each chunk's passage fetch came to; a chunk not here has had no
  /// answer yet, or its fetch was cancelled.
  final _passages = <String, _Passage>{};

  /// Chunks whose passage is being fetched.
  final _loading = <String>{};

  /// The open document's page count, once it reports one.
  int? _pageCount;

  SourceReference get _citation => widget.target.citations[_index];

  @override
  void initState() {
    super.initState();
    unawaited(_loadPassage());
  }

  @override
  void didUpdateWidget(CitationPdfViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.target, widget.target)) return;
    _index = widget.target.active;
    unawaited(_loadPassage());
  }

  void _select(int index) {
    setState(() => _index = index);
    unawaited(_loadPassage());
  }

  Future<void> _loadPassage() async {
    final citation = _citation;
    final chunkId = citation.chunkId;
    if (_passages[chunkId] case _Marked() || _Unmarkable()) return;
    if (!_loading.add(chunkId)) return;
    final target = widget.target;
    final DocumentBoxes boxes;
    try {
      boxes = await widget.api.getDocumentBoxes(
        target.roomId,
        target.documentId,
        chunkIds: citation.chunkIds,
        contextRefs: citation.docItemRefs,
        database: target.database,
      );
    } on CancelledException {
      // The client closed mid-fetch — its server removed, or the app
      // shutting down — or the browser aborted the request: nothing is
      // wrong with the passage, which is asked again when the citation next
      // shows.
      return;
    } on Object catch (error, stackTrace) {
      logPdfFetchFailure(
        "Fetching a citation's passage failed",
        error,
        stackTrace,
        attributes: {'document': target.documentId, 'chunk': chunkId},
      );
      if (!mounted) return;
      setState(
        () => _passages[chunkId] = isPermanentPassageFailure(error)
            ? const _Unmarkable()
            : const _Retry(),
      );
      return;
    } finally {
      _loading.remove(chunkId);
    }
    if (!mounted) return;
    final passage = _passageOf(boxes);
    setState(
      () => _passages[chunkId] =
          passage == null ? const _Unmarkable() : _Marked(passage),
    );
  }

  static PdfPassage? _passageOf(DocumentBoxes boxes) {
    PdfPassageBox box(PassageBox b) => PdfPassageBox(
          page: b.page,
          left: b.left,
          top: b.top,
          right: b.right,
          bottom: b.bottom,
        );
    if (boxes.anchor.isEmpty && boxes.context.isEmpty) return null;
    return PdfPassage(
      anchor: [for (final b in boxes.anchor) box(b)],
      context: [for (final b in boxes.context) box(b)],
    );
  }

  /// The source, its fetch watched for a server without the file.
  PdfViewerSource _source() {
    final source = pdfViewerSourceFor(widget.target, widget.api);
    final fetch = (source.load as PdfLoadBytes).fetch;
    return PdfViewerSource(
      title: source.title,
      origin: source.origin,
      cacheKey: source.cacheKey,
      sizeBytes: source.sizeBytes,
      load: PdfLoadBytes((onProgress, cancelToken) async {
        final Uint8List bytes;
        try {
          bytes = await fetch(onProgress, cancelToken);
        } on NotFoundException {
          if (mounted) widget.onUnavailable(_citation);
          rethrow;
        }
        return bytes;
      }),
    );
  }

  /// The pages every citation of the document comes from — its chunks'
  /// pages where it names them, else the pages of what it cites — or null
  /// when none names a page. The citations carry them, so nothing is asked
  /// of the server.
  Set<int>? get _citedPages {
    final pages = {
      for (final citation in widget.target.citations)
        ...(citation.chunkPageNumbers.isNotEmpty
            ? citation.chunkPageNumbers
            : citation.pageNumbers),
    };
    return pages.isEmpty ? null : pages;
  }

  @override
  Widget build(BuildContext context) {
    final citation = _citation;
    final chunkId = citation.chunkId;
    final fetched = _passages[chunkId];
    final loaded = switch (fetched) {
      _Marked(:final passage) => passage,
      _Unmarkable() || _Retry() || null => null,
    };
    final pageCount = _pageCount;
    final passage = pageCount == null ? loaded : loaded?.inDocument(pageCount);
    // The index and the file disagree, and there is nothing to mark.
    final offDocument = loaded != null && passage == null;
    final page = _pageOf(citation);
    final unmarked = offDocument ||
        switch (fetched) {
          _Unmarkable() || _Retry() => true,
          _Marked() || null => false,
        };
    String? note;
    if (unmarked) {
      note = page == null
          ? "Couldn't mark the passage."
          : "Couldn't mark the passage — it's on page $page.";
    }
    return widget.pane(
      _source(),
      page: passage?.firstPage ?? page ?? 1,
      passage: passage,
      citedPages: _citedPages,
      onPageCount: (count) {
        if (count != _pageCount) setState(() => _pageCount = count);
      },
      banner: _CitationStrip(
        citation: citation,
        position: _index,
        count: widget.target.citations.length,
        note: note,
        onSelect: _select,
      ),
    );
  }

  /// The lowest page the citation names: its chunks', else what it cites';
  /// null when it names none.
  static int? _pageOf(SourceReference citation) {
    final pages = citation.chunkPageNumbers.isNotEmpty
        ? citation.chunkPageNumbers
        : citation.pageNumbers;
    return pages.minOrNull;
  }
}

/// What fetching a citation's passage came to.
sealed class _Passage {
  const _Passage();
}

/// Had, with boxes to mark.
final class _Marked extends _Passage {
  const _Marked(this.passage);

  final PdfPassage passage;
}

/// Cannot be had, or has no boxes to mark; never asked again.
final class _Unmarkable extends _Passage {
  const _Unmarkable();
}

/// Failed in a way asking again may mend, such as a server error or a lost
/// connection: asked again when the citation next shows, the note staying
/// until an answer comes.
final class _Retry extends _Passage {
  const _Retry();
}

/// The citation the viewer is showing, and the way to the document's others.
class _CitationStrip extends StatelessWidget {
  const _CitationStrip({
    required this.citation,
    required this.position,
    required this.count,
    required this.note,
    required this.onSelect,
  });

  final SourceReference citation;
  final int position;
  final int count;
  final String? note;
  final void Function(int index) onSelect;

  String? get _pages {
    final pages = [
      ...(citation.chunkPageNumbers.isNotEmpty
          ? citation.chunkPageNumbers
          : citation.pageNumbers),
    ]..sort();
    if (pages.isEmpty) return null;
    return pages.first == pages.last
        ? 'p. ${pages.first}'
        : 'pp. ${pages.first}–${pages.last}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final where = [
      if (_pages case final pages?) pages,
      ...citation.headings.skip(citation.headings.length > 1 ? 1 : 0),
    ].join(' · ');
    final note = this.note;

    return Container(
      color: theme.colorScheme.surfaceContainerLow,
      padding: const EdgeInsets.fromLTRB(
        SoliplexSpacing.s3,
        SoliplexSpacing.s2,
        SoliplexSpacing.s1,
        SoliplexSpacing.s2,
      ),
      child: Row(
        children: [
          // Only the backend's number names the citation as its chip does:
          // without one, the chip is numbered by its place in its answer's
          // list, which the strip, holding the whole thread's, cannot know.
          if (citation.index case final index?) ...[
            Semantics(
              label: 'Citation $index',
              excludeSemantics: true,
              child: SoliplexBadge(
                label: Text('$index'),
                intent: BadgeIntent.warning,
              ),
            ),
            const SizedBox(width: SoliplexSpacing.s2),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (where.isNotEmpty)
                  Text(
                    where,
                    style: theme.textTheme.labelMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                Text(
                  note ?? citation.content,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (count > 1) ...[
            IconButton(
              tooltip: 'Previous citation',
              icon: const Icon(Icons.chevron_left),
              onPressed: position == 0 ? null : () => onSelect(position - 1),
            ),
            Text(
              '${position + 1} / $count',
              style: theme.textTheme.labelMedium,
            ),
            IconButton(
              tooltip: 'Next citation',
              icon: const Icon(Icons.chevron_right),
              onPressed:
                  position == count - 1 ? null : () => onSelect(position + 1),
            ),
          ],
        ],
      ),
    );
  }
}
