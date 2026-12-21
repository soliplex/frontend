import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_client/soliplex_client.dart'
    show CancelToken, CancelledException, NetworkException, NotFoundException;
import 'package:soliplex_design/soliplex_design.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../copy_button.dart';
import '../download_feedback.dart';
import '../file_size.dart';
import '../markdown/launch_markdown_link.dart';
import '../notice_pill.dart';
import '../progress_ring.dart';
import '../reduced_url.dart';
import '../selectable_content.dart';
import 'heading_inference.dart';
import 'pdf_document_view.dart';
import 'pdf_fetch_failure.dart';
import 'pdf_header_layout.dart';
import 'pdf_password_dialog.dart';
import 'pdf_source.dart';
import 'pdf_toc.dart';
import 'pdf_toc_panel.dart';

final _logger = LogManager.instance.getLogger('soliplex_frontend.pdf_viewer');

/// The largest file the viewer opens. A PDF is held in memory whole, once as
/// fetched bytes and again in PDFium, so past this a phone risks running out;
/// such a file is offered for download instead.
const pdfViewerSizeCapBytes = 50 * 1024 * 1024;

/// How many wrong passwords the viewer asks past before it gives up.
const _passwordAttempts = 3;

/// A file's download as the viewer shows and starts it. Its state must be
/// owned by whoever opened the viewer, so that a download outlives the
/// viewer.
class PdfDownload {
  const PdfDownload({required this.state, required this.start});

  /// Where the download stands. It must read a signal, so the viewer's
  /// controls follow it inside a `Watch`, and report each failed attempt as
  /// a new [DownloadFailed]: the viewer hides a dismissed failure by
  /// identity. A save must show for a while and then go: the viewer
  /// follows a download it was asked for until none runs and no save shows.
  final DownloadFeedbackState Function() state;

  /// Starts a download, asked from [context] inside the viewer: anything it
  /// shows first, such as a confirm, opens over the viewer. A control
  /// offers it as [state] stood when the control last built, so a call can
  /// arrive while a download runs. Such a call must start nothing.
  /// Completes once the attempt ends: when its confirm is declined, when it
  /// starts nothing, or once [state] shows its outcome.
  final Future<void> Function(BuildContext context) start;
}

/// Completes once [state] lets a download start, so none runs and no save
/// shows: at once when it already does.
Future<void> _startable(DownloadFeedbackState Function() state) {
  final ended = Completer<void>();
  final stop = effect(() {
    if (state().canStart && !ended.isCompleted) ended.complete();
  });
  return ended.future.whenComplete(stop);
}

/// What the viewer's Expand control shows and does: widening the viewer
/// beside the conversation, or resetting the layout.
class PdfExpand {
  const PdfExpand({required this.reset, required this.onPressed});

  /// Whether the control offers to reset the layout rather than to expand
  /// the viewer.
  final bool reset;

  final VoidCallback onPressed;
}

/// What the viewer's Full screen control shows and does: present the viewer
/// as a page that fills the window, or leave that page.
class PdfFullScreen {
  const PdfFullScreen({required this.exit, required this.onPressed});

  /// Whether the control offers to leave full screen rather than to enter it.
  final bool exit;

  final VoidCallback onPressed;
}

/// A PDF viewer: a header with the file's name, page, search, zoom and
/// download controls, the document, and — while text is selected —
/// *Ask about this*.
///
/// Fills whatever it is given: a pane beside the conversation, a dialog, or
/// a page of its own. Opening another [source] replaces the document; a new
/// [initialPage] on the same one moves to it, and a new [passage] marks it
/// and moves to it.
class PdfViewerPane extends StatefulWidget {
  const PdfViewerPane({
    super.key,
    required this.source,
    required this.documentViewFactory,
    required this.onClose,
    this.initialPage = 1,
    this.openCount = 0,
    this.passage,
    this.banner,
    this.onAskAbout,
    this.download,
    this.loadIndexedText,
    this.citedPages,
    this.onPageCount,
    this.expand,
    this.fullScreen,
    this.autofocus = false,
  });

  /// The narrowest the viewer gets beside the conversation, and the
  /// narrowest the conversation keeps beside it. A room too narrow for
  /// both side by side opens the viewer over the conversation.
  static const minWidth = 360.0;

  /// The width of the table of contents beside the document.
  static const contentsWidth = 280.0;

  final PdfViewerSource source;
  final PdfDocumentViewFactory documentViewFactory;
  final VoidCallback onClose;
  final int initialPage;

  /// Changes each time the caller opens a document. A change for the same
  /// [source] goes back to [initialPage] and [passage], wherever the reader
  /// has moved since.
  final int openCount;

  /// A passage to mark — a citation's — once the document is open. Null
  /// marks none.
  final PdfPassage? passage;

  /// Shown under the header, across the pane: what the passage is, and a
  /// way to step between passages.
  final Widget? banner;

  /// Receives the selected text when the user asks about it. Null hides
  /// *Ask about this* — where there is no conversation to ask in.
  final void Function(PdfSelectedText selection)? onAskAbout;

  /// The file's download, behind the viewer's Download controls and the
  /// notice of a failed one. Null hides them, as does a file that cannot be
  /// fetched at all (gone, or an address the client refuses).
  final PdfDownload? download;

  /// Fetches the document's text as it was indexed, block by block, OCR
  /// included. Its blocks make a scanned page's paragraphs tappable,
  /// *Show indexed text* brackets them all, and its headings give the
  /// Contents of a document without an outline. Null offers none of these.
  final Future<List<PdfTextBlock>> Function()? loadIndexedText;

  /// The pages the document's citations come from, 1-based: *Only cited
  /// pages*, off by default, shows just these. Null — not opened from a
  /// citation — offers no such option.
  final Set<int>? citedPages;

  /// Told the document's page count once it opens, so whoever supplies the
  /// [passage] can tell one the document has no page of.
  final void Function(int pageCount)? onPageCount;

  /// The header's Expand / Reset layout control. Null hides it, where the
  /// viewer has nothing beside it to take room from.
  final PdfExpand? expand;

  /// The header's Full screen / Exit full screen control. Null hides it.
  final PdfFullScreen? fullScreen;

  /// Takes focus as the viewer shows, so its keys work without a click. It
  /// does nothing while another node in the viewer's focus scope holds
  /// focus. A viewer in a route of its own needs it, because focus starts
  /// on the route, above the viewer.
  final bool autofocus;

  @override
  State<PdfViewerPane> createState() => _PdfViewerPaneState();
}

sealed class _Phase {
  const _Phase();
}

/// Fetching the bytes. [progress] is null while the response is awaited.
final class _Fetching extends _Phase {
  const _Fetching([this.progress]);

  /// The bytes received, and the size they are measured against when one is
  /// known.
  final ({int received, int? total})? progress;
}

final class _Ready extends _Phase {
  const _Ready({this.bytes, this.uri});

  final Uint8List? bytes;
  final Uri? uri;
}

final class _TooLarge extends _Phase {
  const _TooLarge(this.sizeBytes);

  /// Null when the bytes received passed the cap and no stated size did.
  final int? sizeBytes;
}

enum _FailureKind {
  gone,
  badAddress,
  retryable,
  timedOut,
  external,
  notPdf,
  protected,
}

final class _Failed extends _Phase {
  const _Failed(this.kind);

  final _FailureKind kind;
}

class _PdfViewerPaneState extends State<PdfViewerPane> {
  _Phase _phase = const _Fetching();

  /// Bumped on every load, so a retry builds a fresh document view and an
  /// earlier load's document callbacks are dropped.
  var _generation = 0;

  /// The current load's token. It is cancelled once the load is unwanted: on
  /// the next load, on dispose, or at the size cap. The cancel aborts the
  /// download, and the load drops whatever its fetch reports afterwards.
  CancelToken _fetchCancel = CancelToken();
  PdfDocumentController? _document;
  var _passwordTries = 0;
  var _searching = false;

  /// The failure last dismissed from the notice, hidden by identity while
  /// this viewer lives. Each failed attempt is a new instance, so the next
  /// failure shows; dismissing another file's failure, or reopening the
  /// viewer, shows this one again.
  DownloadFailed? _dismissedFailure;

  /// The file, by cache key, whose download this viewer was last asked to
  /// start. It is set from that ask until the attempt ends, no download of
  /// the file runs and no save shows. While Download is in More, the notice
  /// says that download runs and that it saved. A dismissed notice clears it
  /// sooner.
  String? _downloadStartedFor;
  final _query = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'PDF search');
  final _paneFocus = FocusNode(debugLabel: 'PDF viewer');

  /// The scope's last focused node as the pane deactivates, kept only when it
  /// is the pane or inside it. A popping route takes focus off its content
  /// before the pane leaves it. A route claims focus as the pane moves into
  /// it. Either way [activate] asks for this node back, except in the cases
  /// it lists.
  FocusNode? _focusBeforeMove;

  /// The View menu's options. Only cited pages starts off, so a citation
  /// opens on the whole document. Once on, it goes off when the reader turns
  /// it off, or when a search match or a Contents heading on a hidden page
  /// shows every page.
  var _onlyCited = false;
  var _showContext = false;
  var _showIndexed = false;

  /// The indexed text, once fetched, and the fetch while it runs; kept
  /// across a reload of the same document.
  List<PdfTextBlock>? _blocks;
  Future<List<PdfTextBlock>?>? _fetchingBlocks;

  /// Set when a fetch of the blocks failed, so neither a status change nor
  /// reading the contents tries again; turning on *Show indexed text*
  /// still does.
  var _blocksFailed = false;

  /// Set once [_logScansWithoutParagraphs] has logged, so a status change
  /// doesn't log it again.
  var _loggedScansWithoutParagraphs = false;

  /// Stops watching the open document's status.
  void Function()? _stopWatching;

  /// The document's table of contents, once read; null while it is read,
  /// and when the document has none.
  PdfToc? _toc;

  /// Whether the open document's table of contents is still being read.
  var _readingContents = false;

  /// Whether the table of contents shows beside the document, which it
  /// does only where the pane is wide enough; narrower, it opens in a
  /// sheet.
  var _contentsOpen = false;

  /// Whether the pane is wide enough for the contents beside the document,
  /// as last laid out.
  var _wide = false;

  /// False while [initState] runs, where the first load's opening phase is
  /// assigned rather than set: there is no build yet to schedule.
  var _initialized = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _initialized = true;
  }

  void _setPhase(_Phase phase) {
    if (_initialized) {
      setState(() => _phase = phase);
    } else {
      _phase = phase;
    }
  }

  @override
  void didUpdateWidget(PdfViewerPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source.cacheKey != widget.source.cacheKey) {
      _closeSearch();
      _onlyCited = false;
      _showIndexed = false;
      _blocks = null;
      _fetchingBlocks = null;
      _blocksFailed = false;
      _loggedScansWithoutParagraphs = false;
      _toc = null;
      _readingContents = false;
      _contentsOpen = false;
      unawaited(_load());
    } else {
      final document = _document;
      if (document == null) return;
      final reopened = oldWidget.openCount != widget.openCount;
      if (reopened || oldWidget.initialPage != widget.initialPage) {
        unawaited(document.goToPage(widget.initialPage));
      }
      final passageChanged = oldWidget.passage != widget.passage;
      final citedChanged = !_sameSet(oldWidget.citedPages, widget.citedPages);
      if (passageChanged || citedChanged) {
        if (citedChanged) _logCitedPagesOffDocument();
        document.showOnlyPages(_pagesToShow);
        if (passageChanged) _logPassageOffDocument();
      }
      if (passageChanged || reopened) {
        unawaited(document.showPassage(_passageToShow));
      }
    }
  }

  static bool _sameSet(Set<int>? a, Set<int>? b) => a == null
      ? b == null
      : b != null && a.length == b.length && a.containsAll(b);

  /// The citations' pages, and the pages of what is marked of the passage
  /// ([_passageToShow]) in case its boxes say more than the citation did;
  /// null when none were cited.
  Set<int>? get _citedPagesAsked {
    final cited = widget.citedPages;
    if (cited == null || cited.isEmpty) return null;
    return {...cited, ...?_passageToShow?.pages};
  }

  /// The pages *Only cited pages* shows: those of [_citedPagesAsked] the
  /// document has; null when none were cited or it has none of them.
  Set<int>? get _citedPagesShown =>
      pagesInDocument(_citedPagesAsked, pageCount: _pageCount);

  /// Logs the pages the citations name that the document lacks — the index
  /// and the file disagree, and those pages cannot show. The passage's own
  /// pages are [_logPassageOffDocument]'s.
  void _logCitedPagesOffDocument() {
    final requested = widget.citedPages;
    if (requested == null || requested.isEmpty) return;
    final kept =
        pagesInDocument(requested, pageCount: _pageCount) ?? const <int>{};
    if (kept.length == requested.length) return;
    _logger.warning(
      'Cited pages fall outside the document',
      attributes: {
        'source': widget.source.cacheKey,
        'requested': requested.toList()..sort(),
        'kept': kept.toList()..sort(),
        'pageCount': _pageCount,
      },
    );
  }

  /// The pages to show; null shows all.
  Set<int>? get _pagesToShow => _onlyCited ? _citedPagesShown : null;

  int get _pageCount => _document?.status.value.pageCount ?? 0;

  /// The passage as marked: its boxes on pages the document has, without
  /// its context unless *Show context* is on — or unless context is all it
  /// has there.
  PdfPassage? get _passageToShow {
    final passage = _passageInDocument;
    if (passage == null || _showContext || passage.anchor.isEmpty) {
      return passage;
    }
    return PdfPassage(anchor: passage.anchor);
  }

  /// The passage's boxes on pages the document has; null when none are.
  PdfPassage? get _passageInDocument => widget.passage?.inDocument(_pageCount);

  /// *Show context* for [passage]: a toggle when the document has both its
  /// anchor and some of its context; otherwise fixed at what is marked,
  /// saying why.
  _ViewOption _contextOption(PdfPassage passage) =>
      switch ((passage.anchor.isEmpty, passage.context.isEmpty)) {
        (false, false) => (
            label: 'Show context',
            checked: _showContext,
            note: null,
            onToggle: _toggleContext,
          ),
        (false, true) => (
            label: 'Show context',
            checked: false,
            note: 'This passage has no context',
            onToggle: null,
          ),
        // A passage in the document has a box, so with no anchor it has
        // context, which is marked alone.
        (true, _) => (
            label: 'Show context',
            checked: true,
            note: 'Only the context could be marked',
            onToggle: null,
          ),
      };

  /// Logs the pages of the passage's boxes the document lacks — the index
  /// and the file disagree, and those boxes go unmarked.
  void _logPassageOffDocument() {
    final pages = widget.passage?.pages;
    if (pages == null) return;
    final missing = pages.difference(
      pagesInDocument(pages, pageCount: _pageCount) ?? const <int>{},
    );
    if (missing.isEmpty) return;
    _logger.warning(
      'Passage boxes fall on pages the document lacks',
      attributes: {
        'source': widget.source.cacheKey,
        'pages': missing.toList()..sort(),
        'pageCount': _pageCount,
      },
    );
  }

  /// Logs, once every page is checked for text of its own, that none of the
  /// indexed text lies on the pages without it: there is no paragraph to
  /// tap there, so their scanned text can't be read.
  void _logScansWithoutParagraphs() {
    final blocks = _blocks;
    final status = _document?.status.value;
    if (_loggedScansWithoutParagraphs ||
        blocks == null ||
        status == null ||
        !status.checkedEveryPage) {
      return;
    }
    final textless = status.textlessPages;
    if (textless.isEmpty || _anyOnPages(blocks, textless)) return;
    _loggedScansWithoutParagraphs = true;
    _logger.warning(
      'No indexed text lies on the pages without text',
      attributes: {
        'source': widget.source.cacheKey,
        'textlessPages': textless.toList()..sort(),
        'blocks': blocks.length,
      },
    );
  }

  /// Applies everything the pane decides to a document just opened, and
  /// follows its status from then on.
  void _onDocumentReady(PdfDocumentController document) {
    // Choosing the cited pages to show needs the document's page count.
    assert(
      document.status.value.pageCount != null,
      'The document view reports its page count before onReady.',
    );
    widget.onPageCount?.call(_pageCount);
    _stopWatching?.call();
    Set<int>? shown;
    _stopWatching = effect(() {
      final status = document.status.value;
      untracked(() {
        // Pages hidden a moment ago all show now, though the pane would
        // still hide some: a search match or a Contents heading on a
        // hidden page showed them.
        if (shown != null && status.onlyPages == null && _pagesToShow != null) {
          setState(() => _onlyCited = false);
        }
        shown = status.onlyPages;
        if (status.textlessPages.isNotEmpty &&
            _blocks == null &&
            !_blocksFailed) {
          // Fetched unasked, so a failure is only logged: the scanned
          // pages stay as they are, and turning on Show indexed text tries
          // again and says when that fails.
          unawaited(_loadBlocks());
        }
        _logScansWithoutParagraphs();
      });
    });
    _logCitedPagesOffDocument();
    document.showOnlyPages(_pagesToShow);
    _logPassageOffDocument();
    final passage = _passageToShow;
    if (passage != null) unawaited(document.showPassage(passage));
    final blocks = _blocks;
    if (blocks != null) document.showTextBlocks(blocks, framed: _showIndexed);
    unawaited(_loadContents(document));
  }

  /// Marks the contents as being read while [_readContents] runs, however
  /// it ends. A document that has replaced this one by then stays marked
  /// for its own read.
  Future<void> _loadContents(PdfDocumentController document) async {
    setState(() => _readingContents = true);
    try {
      await _readContents(document);
    } finally {
      if (mounted && identical(_document, document)) {
        setState(() => _readingContents = false);
      }
    }
  }

  /// Reads the document's table of contents: its outline; else the
  /// headings it tags; else, for an indexed document, the headings its
  /// indexed text shows. An outline or tags that can't be read count as
  /// none.
  Future<void> _readContents(PdfDocumentController document) async {
    var entries = const <PdfTocEntry>[];
    try {
      entries = await document.loadOutline();
    } on Object catch (error, stackTrace) {
      _logContentsFailure('Reading the PDF outline failed', error, stackTrace);
    }
    if (!mounted || !identical(_document, document)) return;
    if (entries.isNotEmpty) {
      setState(
        () => _toc = PdfToc(source: PdfTocSource.outline, entries: entries),
      );
      return;
    }
    var tagged = const <PdfTocEntry>[];
    try {
      tagged = await document.loadTaggedHeadings();
    } on Object catch (error, stackTrace) {
      _logContentsFailure(
        'Reading the PDF structure tags failed',
        error,
        stackTrace,
      );
    }
    if (!mounted || !identical(_document, document)) return;
    if (tagged.isNotEmpty) {
      setState(() => _toc = PdfToc(source: PdfTocSource.tags, entries: tagged));
      return;
    }
    if (widget.loadIndexedText == null || _blocksFailed) return;
    // Fetched unasked, so a failure is only logged, by the fetch.
    final blocks = await _loadBlocks();
    if (blocks == null || !mounted || !identical(_document, document)) return;
    final inferred = inferHeadings(_blocksInDocument(blocks));
    if (inferred.isEmpty) return;
    setState(
      () => _toc = PdfToc(source: PdfTocSource.inferred, entries: inferred),
    );
  }

  /// [blocks] on pages the document has, logging the pages of the rest: the
  /// index and the file disagree, and a heading there would lead to no page.
  List<PdfTextBlock> _blocksInDocument(List<PdfTextBlock> blocks) {
    final pageCount = _pageCount;
    bool inDocument(int page) => pageInDocument(page, pageCount: pageCount);
    final missing = {
      for (final block in blocks)
        if (!inDocument(block.box.page)) block.box.page,
    };
    if (missing.isEmpty) return blocks;
    _logger.warning(
      'Indexed text falls on pages the document lacks',
      attributes: {
        'source': widget.source.cacheKey,
        'pages': missing.toList()..sort(),
        'pageCount': pageCount,
      },
    );
    return [
      for (final block in blocks)
        if (inDocument(block.box.page)) block,
    ];
  }

  void _logContentsFailure(
    String message,
    Object error,
    StackTrace stackTrace,
  ) {
    // Its Exceptions are pdfrx's: fixed text, plus, on the web, the PDFium
    // worker's error and its stack: HTTP statuses and reason phrases, byte
    // counts, page indexes, handles, PDFium error names and the worker
    // script's URL, nothing from the file. Anything else, an Error above
    // all, may hold text written by whoever threw it, so describeFailure
    // reduces it to what can't be a secret.
    final isException = error is Exception;
    _logger.warning(
      message,
      error: isException ? error : null,
      stackTrace: stackTrace,
      attributes: {
        'source': widget.source.cacheKey,
        if (!isException) 'failure': describeFailure(error),
      },
    );
  }

  void _toggleContents() {
    final toc = _toc;
    final document = _document;
    if (toc == null || document == null) return;
    if (_wide) {
      setState(() => _contentsOpen = !_contentsOpen);
      return;
    }
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (sheetContext) => FractionallySizedBox(
          heightFactor: 0.7,
          child: PdfTocPanel(
            toc: toc,
            status: document.status,
            onSelect: (entry) {
              Navigator.of(sheetContext).pop();
              unawaited(document.goToEntry(entry));
            },
          ),
        ),
      ),
    );
  }

  @override
  void deactivate() {
    final last = _paneFocus.enclosingScope?.focusedChild;
    _focusBeforeMove = last == _paneFocus ||
            (last != null && _paneFocus.descendants.contains(last))
        ? last
        : null;
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    final focused = _focusBeforeMove;
    if (focused == null) return;
    // Asked for even while the node still reads as focused: the route's
    // claim is pending, and this request replaces it. A node disposed
    // during the move never takes focus. A pane under another route asks for
    // nothing, so it never takes focus from that route. The pane's own node
    // yields to a node outside the pane that the new place remembers, such
    // as the composer. A presented route autofocuses the pane's own node, and
    // restoring it beside the chat would take focus from the composer.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !(ModalRoute.isCurrentOf(context) ?? true)) return;
      final remembered = _paneFocus.enclosingScope?.focusedChild;
      if (focused == _paneFocus &&
          remembered != null &&
          remembered != _paneFocus &&
          !_paneFocus.descendants.contains(remembered)) {
        return;
      }
      final selection = _query.selection;
      focused.requestFocus();
      // On the web and desktop, a single-line field selects its whole text
      // as it takes focus. The move is not the reader's doing, so the search
      // field gets back the selection it had.
      FocusManager.instance.applyFocusChangesIfNeeded();
      if (_searchFocus.hasPrimaryFocus) _query.selection = selection;
    });
  }

  @override
  void dispose() {
    _fetchCancel.cancel();
    _stopWatching?.call();
    _query.dispose();
    _searchFocus.dispose();
    _paneFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    _generation++;
    _fetchCancel.cancel();
    final fetchCancel = _fetchCancel = CancelToken();
    final source = widget.source;
    _document = null;
    _passwordTries = 0;
    switch (source.load) {
      case PdfLoadUri(:final uri):
        _setPhase(_Ready(uri: uri));
      case PdfLoadBytes(:final fetch):
        final listed = source.sizeBytes;
        if (listed != null && listed > pdfViewerSizeCapBytes) {
          _setPhase(_TooLarge(listed));
          return;
        }
        _setPhase(const _Fetching());
        final Uint8List bytes;
        try {
          bytes = await fetch(
            (received, total) {
              if (fetchCancel.isCancelled) return;
              if (total != null && total > pdfViewerSizeCapBytes) {
                fetchCancel.cancel();
                _setPhase(_TooLarge(total));
              } else if (received > pdfViewerSizeCapBytes) {
                fetchCancel.cancel();
                _setPhase(const _TooLarge(null));
              } else {
                _setPhase(
                  _Fetching(
                    (received: received, total: total ?? source.sizeBytes),
                  ),
                );
              }
            },
            fetchCancel,
          );
        } on Object catch (error, stackTrace) {
          if (fetchCancel.isCancelled) return;
          logPdfFetchFailure(
            'Fetching a PDF failed',
            error,
            stackTrace,
            attributes: {'source': source.cacheKey},
          );
          _setPhase(
            _Failed(
              switch (error) {
                NotFoundException() => _FailureKind.gone,
                NetworkException(isTimeout: true) => _FailureKind.timedOut,
                // The API client refuses an address it cannot request — an
                // empty ID, or a file name or path with a segment it will not
                // send — before sending anything; asking again cannot help. A
                // RangeError is an ArgumentError too, but means a bug, not an
                // address, so it takes the default.
                RangeError() => _FailureKind.retryable,
                ArgumentError() => _FailureKind.badAddress,
                _ => _FailureKind.retryable,
              },
            ),
          );
          return;
        }
        if (fetchCancel.isCancelled) return;
        _setPhase(
          bytes.length > pdfViewerSizeCapBytes
              ? _TooLarge(bytes.length)
              : _Ready(bytes: bytes),
        );
    }
  }

  Future<String?> _askPassword() async {
    if (_passwordTries >= _passwordAttempts || !mounted) return null;
    _passwordTries++;
    _logger.info(
      'PDF asked for a password',
      attributes: {'source': widget.source.cacheKey, 'try': _passwordTries},
    );
    return showPdfPasswordDialog(
      context,
      documentTitle: widget.source.title,
      retry: _passwordTries > 1,
    );
  }

  void _onLoadFailed(int generation, Object error, StackTrace? stackTrace) {
    if (!mounted || generation != _generation) return;
    final phase = _phase;
    final bytes = phase is _Ready ? phase.bytes : null;
    final kind = _passwordTries > 0
        ? _FailureKind.protected
        : bytes == null
            ? _FailureKind.external
            : _FailureKind.notPdf;
    if (bytes == null) {
      // A load from a link can fail with the link in its text; only the
      // shape of the failure is kept, beside the link reduced to its host
      // and path.
      final uri = phase is _Ready ? phase.uri : null;
      _logger.warning(
        'Opening a linked PDF failed',
        stackTrace: stackTrace,
        attributes: {
          'failure': describeFailure(error),
          if (uri != null) 'url': reducedUrl(uri.toString()),
        },
      );
    } else {
      // PDFium's errors name a stage and an error code, nothing from the
      // file.
      _logger.warning(
        'Opening a fetched PDF failed',
        error: error,
        stackTrace: stackTrace,
        attributes: {
          'source': widget.source.cacheKey,
          'bytes': bytes.length,
          'passwordTries': _passwordTries,
        },
      );
    }
    setState(() => _phase = _Failed(kind));
  }

  Future<void> _askAbout() async {
    final document = _document;
    final onAskAbout = widget.onAskAbout;
    if (document == null || onAskAbout == null) return;
    final selection = await document.takeSelection();
    if (!mounted || selection == null) return;
    onAskAbout(selection);
  }

  /// The indexed text: kept once fetched, the fetch shared while it runs.
  /// Null when it can't be had; saying so is left to the caller.
  Future<List<PdfTextBlock>?> _loadBlocks() {
    final held = _blocks;
    if (held != null) return Future.value(held);
    return _fetchingBlocks ??= _fetchBlocks();
  }

  Future<List<PdfTextBlock>?> _fetchBlocks() async {
    final load = widget.loadIndexedText;
    if (load == null) return null;
    final cacheKey = widget.source.cacheKey;
    final List<PdfTextBlock> blocks;
    try {
      blocks = await load();
    } on CancelledException {
      return null;
    } on Object catch (error, stackTrace) {
      logPdfFetchFailure(
        'Fetching the indexed text failed',
        error,
        stackTrace,
        attributes: {'source': cacheKey},
      );
      if (!mounted || widget.source.cacheKey != cacheKey) return null;
      _blocksFailed = true;
      return null;
    } finally {
      if (widget.source.cacheKey == cacheKey) _fetchingBlocks = null;
    }
    // The pane closed, or opened another document, while the fetch ran:
    // nothing here shows these blocks.
    if (!mounted || widget.source.cacheKey != cacheKey) return null;
    setState(() => _blocks = blocks);
    _document?.showTextBlocks(blocks, framed: _showIndexed);
    _logScansWithoutParagraphs();
    return blocks;
  }

  void _toggleOnlyCited() {
    setState(() => _onlyCited = !_onlyCited);
    _document?.showOnlyPages(_pagesToShow);
  }

  void _toggleContext() {
    setState(() => _showContext = !_showContext);
    final document = _document;
    if (document != null) {
      document.showOnlyPages(_pagesToShow);
      unawaited(document.showPassage(_passageToShow, reveal: false));
    }
  }

  Future<void> _toggleIndexed() async {
    final showing = !_showIndexed;
    setState(() => _showIndexed = showing);
    if (!showing) {
      _document?.showTextBlocks(_blocks, framed: false);
      return;
    }
    final cacheKey = widget.source.cacheKey;
    final blocks = await _loadBlocks();
    // Another document opened meanwhile reset the option; this result was
    // for the one before.
    if (!mounted || widget.source.cacheKey != cacheKey) return;
    if (blocks == null) {
      setState(() => _showIndexed = false);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text("Couldn't load the indexed text.")),
      );
      return;
    }
    _document?.showTextBlocks(blocks, framed: _showIndexed);
  }

  /// Whether the header offers View. Once the document opens, it does while
  /// the document has options. Before that, it does while the document is
  /// fetched or opening and cited pages, a passage or indexed text is given.
  /// It does not while the page says why the document did not open.
  bool get _offersView => switch ((_document, _phase)) {
        (final document?, _) => _viewOptions(document).isNotEmpty,
        (null, _TooLarge() || _Failed()) => false,
        (null, _Fetching() || _Ready()) => _citedPagesAsked != null ||
            widget.passage != null ||
            widget.loadIndexedText != null,
      };

  /// The View menu's entries for what the document offers. Only cited
  /// pages shows fixed off, with a note, when the document has none of the
  /// cited pages.
  List<_ViewOption> _viewOptions(PdfDocumentController document) => [
        if (_citedPagesAsked != null)
          (
            label: 'Only cited pages',
            checked: document.status.value.onlyPages != null,
            note: _citedPagesShown == null
                ? 'None of the cited pages is in this document'
                : null,
            onToggle: _citedPagesShown == null ? null : _toggleOnlyCited,
          ),
        if (_passageInDocument case final passage?) _contextOption(passage),
        if (widget.loadIndexedText != null)
          (
            label: 'Show indexed text',
            checked: _showIndexed,
            note: null,
            onToggle: () => unawaited(_toggleIndexed()),
          ),
      ];

  Future<void> _openTextBlock(PdfTextBlock block) async {
    final document = _document;
    final blocks = _blocks;
    if (document == null || blocks == null) return;
    document.showTextBlocks(blocks, selected: block, framed: _showIndexed);
    final onAskAbout = widget.onAskAbout;
    final asked = await showModalBottomSheet<PdfSelectedText>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => _OcrTextSheet(
        block: block,
        canAsk: onAskAbout != null,
      ),
    );
    if (!mounted) return;
    if (identical(_document, document)) {
      document.showTextBlocks(blocks, framed: _showIndexed);
    }
    if (asked != null) onAskAbout?.call(asked);
  }

  void _openExternally() {
    final load = widget.source.load;
    if (load is PdfLoadUri) unawaited(launchMarkdownLink(load.uri.toString()));
  }

  void _toggleSearch() => _searching ? _closeSearch() : _openSearch();

  /// Opens the search with the field focused. When it is open already, the
  /// field takes focus with its query selected, so typing replaces it.
  void _openSearch() {
    if (_searching) {
      _searchFocus.requestFocus();
      _query.selection =
          TextSelection(baseOffset: 0, extentOffset: _query.text.length);
      return;
    }
    setState(() => _searching = true);
    // Asked for rather than autofocused. Autofocus yields to whatever already
    // holds focus in the scope, such as the composer beside the chat.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searching) _searchFocus.requestFocus();
    });
  }

  /// Clears the query and closes the search. The cited passage stays marked.
  void _closeSearch() {
    if (!_searching) return;
    _query.clear();
    _document?.search('');
    setState(() => _searching = false);
  }

  /// Download, where there is one and the file can be fetched at all. Its
  /// start marks the file in [_downloadStartedFor] until the attempt ends
  /// and the state lets a download start again. So a start that finds a
  /// download running keeps the mark until that download ends and its
  /// save goes.
  PdfDownload? get _download => switch ((_phase, widget.download)) {
        (_Failed(kind: _FailureKind.gone || _FailureKind.badAddress), _) ||
        (_, null) =>
          null,
        (_, final download?) => PdfDownload(
            state: download.state,
            start: (context) async {
              final cacheKey = widget.source.cacheKey;
              setState(() => _downloadStartedFor = cacheKey);
              await download.start(context);
              await _startable(download.state);
              if (mounted && _downloadStartedFor == cacheKey) {
                setState(() => _downloadStartedFor = null);
              }
            },
          ),
      };

  /// The header's controls that move into More when it is narrow.
  Set<PdfHeaderControl> get _headerControls => {
        if (_offersView) PdfHeaderControl.view,
        if (_download != null) PdfHeaderControl.download,
        PdfHeaderControl.search,
        if (widget.fullScreen != null) PdfHeaderControl.fullScreen,
        if (widget.expand != null) PdfHeaderControl.expand,
      };

  /// Whether the page itself offers Download, with a failure's reason under
  /// it, so the notice above the document would say it twice.
  bool get _pageOffersDownload => switch (_phase) {
        _TooLarge() ||
        _Failed(kind: _FailureKind.notPdf || _FailureKind.protected) =>
          true,
        _ => false,
      };

  bool get _canOpenExternally => widget.source.load is PdfLoadUri;

  @override
  Widget build(BuildContext context) {
    final document = _document;
    final controls = _headerControls;
    // The key handler runs only while focus is inside the pane. On the web,
    // a handled key never reaches the browser's own find. The pane is never
    // a Tab stop. It adds no semantics. Focus's semantics node absorbs the
    // labels of children without a node of their own.
    return Focus(
      focusNode: _paneFocus,
      autofocus: widget.autofocus,
      skipTraversal: true,
      includeSemantics: false,
      onKeyEvent: (node, event) {
        final document = _document;
        if (document == null) return KeyEventResult.ignored;
        final keyboard = HardwareKeyboard.instance;
        if (_findShortcut.accepts(event, keyboard)) {
          _openSearch();
          return KeyEventResult.handled;
        }
        if (_searching && _findNext.accepts(event, keyboard)) {
          unawaited(document.nextMatch());
          return KeyEventResult.handled;
        }
        if (_searching && _findPrevious.accepts(event, keyboard)) {
          unawaited(document.previousMatch());
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      // A press on a spot in the pane that takes no focus of its own puts
      // focus in the pane on release, so its keys work. A text field that
      // still holds focus keeps it. On the desktop and the web a press
      // outside a text field unfocuses it first. In the iOS and Android apps
      // a finger tap does not.
      child: Listener(
        onPointerUp: (_) {
          final primary = FocusManager.instance.primaryFocus;
          final inTextField =
              primary?.context?.findAncestorWidgetOfExactType<EditableText>() !=
                  null;
          if (!_paneFocus.hasFocus && !inTextField) _paneFocus.requestFocus();
        },
        child: LayoutBuilder(
          builder: (context, constraints) {
            final layout = layOutPdfHeader(
              width: constraints.maxWidth,
              buttonWidth: pdfHeaderButtonWidth(Theme.of(context)),
              controls: controls,
              moreHasOwnEntries: _canOpenExternally,
            );
            return _content(context, document, controls, layout);
          },
        ),
      ),
    );
  }

  static SingleActivator get _findShortcut =>
      _platformShortcut(LogicalKeyboardKey.keyF);
  static SingleActivator get _findNext =>
      _platformShortcut(LogicalKeyboardKey.keyG);
  static SingleActivator get _findPrevious =>
      _platformShortcut(LogicalKeyboardKey.keyG, shift: true);

  /// [key] with Cmd on Apple platforms and with Ctrl elsewhere. Ctrl+F on a
  /// Mac moves the caret in a text field.
  static SingleActivator _platformShortcut(
    LogicalKeyboardKey key, {
    bool shift = false,
  }) =>
      switch (defaultTargetPlatform) {
        TargetPlatform.macOS ||
        TargetPlatform.iOS =>
          SingleActivator(key, meta: true, shift: shift),
        _ => SingleActivator(key, control: true, shift: shift),
      };

  Widget _content(
    BuildContext context,
    PdfDocumentController? document,
    Set<PdfHeaderControl> controls,
    ({Set<PdfHeaderControl> shown, bool more}) layout,
  ) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Header(
            controls: controls,
            shown: layout.shown,
            more: layout.more,
            source: widget.source,
            status: document?.status,
            searching: _searching,
            canSearch: document != null,
            onContents: _toc == null ? null : _toggleContents,
            // The contents can only be read once the document opens, so
            // the wait for it counts as reading them.
            readingContents: _readingContents ||
                (document == null &&
                    switch (_phase) {
                      _Fetching() || _Ready() => true,
                      _TooLarge() || _Failed() => false,
                    }),
            contentsOpen: _contentsOpen && _wide,
            onSearch: _toggleSearch,
            viewOptions: document == null ? null : () => _viewOptions(document),
            onZoomIn: document == null ? null : () => document.zoomIn(),
            onZoomOut: document == null ? null : () => document.zoomOut(),
            download: _download,
            onOpenExternally: _canOpenExternally ? _openExternally : null,
            expand: widget.expand,
            fullScreen: widget.fullScreen,
            onClose: widget.onClose,
          ),
          if (_blocks case final blocks? when document != null)
            Watch((context) {
              final textless = document.status.value.textlessPages;
              return _anyOnPages(blocks, textless)
                  ? const _OcrHint()
                  : const SizedBox.shrink();
            }),
          if (_searching && document != null)
            _SearchBar(
              query: _query,
              focusNode: _searchFocus,
              document: document,
              onClose: _closeSearch,
            ),
          if (_download case final download? when !_pageOffersDownload)
            _DownloadNotice(
              key: ValueKey(widget.source.cacheKey),
              download: download,
              fileName: widget.source.title,
              dismissedFailure: _dismissedFailure,
              onDismissFailure: (failure) =>
                  setState(() => _dismissedFailure = failure),
              showsProgress: _downloadStartedFor == widget.source.cacheKey &&
                  !layout.shown.contains(PdfHeaderControl.download),
              onDismissProgress: () =>
                  setState(() => _downloadStartedFor = null),
            ),
          if (widget.banner case final banner?) ...[
            const Divider(height: 1),
            banner,
          ],
          const Divider(height: 1),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                _wide = constraints.maxWidth >= SoliplexBreakpoints.tablet;
                final toc = _toc;
                // Keyed, so the document keeps its place in the tree, and
                // its state, as the contents open and close beside it.
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (toc != null &&
                        document != null &&
                        _contentsOpen &&
                        _wide) ...[
                      SizedBox(
                        key: const ValueKey('pdf-contents'),
                        width: PdfViewerPane.contentsWidth,
                        child: PdfTocPanel(
                          toc: toc,
                          status: document.status,
                          onSelect: (entry) =>
                              unawaited(document.goToEntry(entry)),
                          onClose: () => setState(() => _contentsOpen = false),
                        ),
                      ),
                      const VerticalDivider(
                        key: ValueKey('pdf-contents-divider'),
                        width: 1,
                      ),
                    ],
                    Expanded(
                      key: const ValueKey('pdf-body'),
                      // The progress bar lies over the view's top rather
                      // than above it, so nothing moves when it shows. It
                      // comes after the body, so it paints over it.
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _buildBody(context),
                          if (document != null)
                            Positioned(
                              top: 0,
                              left: 0,
                              right: 0,
                              child: _ScrollProgress(status: document.status),
                            ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final title = widget.source.title;
    return switch (_phase) {
      _Fetching(:final progress) =>
        _FetchProgress(title: title, progress: progress),
      _TooLarge(:final sizeBytes) => _Message(
          leading: const Icon(Icons.picture_as_pdf_outlined),
          title: 'Too large to open here',
          detail: sizeBytes == null
              ? '$title is larger than '
                  '${formatFileSize(pdfViewerSizeCapBytes)}, the most the '
                  'viewer opens.'
              : '$title is ${formatFileSize(sizeBytes)}. The viewer opens '
                  'files up to ${formatFileSize(pdfViewerSizeCapBytes)}.',
          actions: [
            if (_download case final download?)
              _DownloadButton(
                key: ValueKey(widget.source.cacheKey),
                download: download,
              ),
          ],
        ),
      _Failed(:final kind) => _buildFailure(kind),
      _Ready(:final bytes, :final uri) => _buildDocument(bytes, uri),
    };
  }

  Widget _buildFailure(_FailureKind kind) {
    final title = widget.source.title;
    final (heading, detail) = switch (kind) {
      _FailureKind.gone => switch (widget.source.whenGone) {
          (:final heading, :final detail) => (heading, detail),
          null => (
              'This file is no longer available',
              '$title was removed or renamed.',
            ),
        },
      _FailureKind.badAddress => (
          "Couldn't open $title",
          "Its address isn't one this app can request.",
        ),
      _FailureKind.retryable => (
          "Couldn't load $title",
          'Check the connection and try again.',
        ),
      _FailureKind.timedOut => (
          "Couldn't load $title",
          'The download took too long.',
        ),
      _FailureKind.external => (
          "Couldn't open this PDF here",
          'Its server may not allow opening it from this app. It can still '
              'be opened in the browser.',
        ),
      _FailureKind.notPdf => (
          "Couldn't open $title",
          'The file may be damaged, or not a PDF.',
        ),
      _FailureKind.protected => (
          '$title is password-protected',
          'It could not be opened without its password.',
        ),
    };
    final offersRetry = switch (kind) {
      _FailureKind.retryable || _FailureKind.timedOut => true,
      _FailureKind.gone ||
      _FailureKind.badAddress ||
      _FailureKind.external ||
      _FailureKind.notPdf ||
      _FailureKind.protected =>
        false,
    };
    return _Message(
      leading: Icon(Icons.error_outline, color: context.danger),
      title: heading,
      detail: detail,
      actions: [
        if (offersRetry)
          SoliplexButton.filled(
            onPressed: () => unawaited(_load()),
            icon: const Icon(Icons.refresh),
            child: const Text('Retry'),
          ),
        if (kind == _FailureKind.protected)
          SoliplexButton.outlined(
            onPressed: () => unawaited(_load()),
            child: const Text('Try again'),
          ),
        if (kind == _FailureKind.external && _canOpenExternally)
          SoliplexButton.filled(
            onPressed: _openExternally,
            icon: const Icon(Icons.open_in_new),
            child: const Text('Open in browser'),
          ),
        if (kind == _FailureKind.notPdf || kind == _FailureKind.protected)
          if (_download case final download?)
            // Unkeyed: opening another file always replaces this page, so no
            // other file's download reaches this button.
            _DownloadButton(download: download),
      ],
    );
  }

  Widget _buildDocument(Uint8List? bytes, Uri? uri) {
    final generation = _generation;
    final view = widget.documentViewFactory(
      PdfDocumentViewRequest(
        bytes: bytes,
        uri: uri,
        sourceName: widget.source.cacheKey,
        initialPage: widget.initialPage,
        passwordProvider: _askPassword,
        onReady: (document) {
          if (mounted && generation == _generation) {
            setState(() => _document = document);
            _onDocumentReady(document);
          }
        },
        onLoadFailed: (error, stackTrace) =>
            _onLoadFailed(generation, error, stackTrace),
        onAskAbout: widget.onAskAbout == null ? null : _askAbout,
        onTextBlockTap: (block) => unawaited(_openTextBlock(block)),
      ),
    );
    final document = _document;
    return Stack(
      children: [
        KeyedSubtree(key: ValueKey(generation), child: view),
        // The viewer paints nothing until it has parsed and laid out the
        // document. A linked document must also download first. A message
        // stays over it until then.
        if (document == null)
          Positioned.fill(
            child: ColoredBox(
              color: Theme.of(context).colorScheme.surface,
              child: _Message(
                leading: const CircularProgressIndicator(),
                title: uri != null
                    ? 'Opening ${widget.source.title}…'
                    : 'Preparing pages…',
              ),
            ),
          ),
        // Offered for as long as text is selected, so the action is there
        // without the context menu — which a mouse opens only on a right
        // click.
        if (document != null && widget.onAskAbout != null)
          Positioned(
            left: 0,
            right: 0,
            bottom: SoliplexSpacing.s4,
            child: Watch(
              (context) => document.status.value.hasSelection
                  ? Center(
                      child: SoliplexButton.filled(
                        onPressed: () => unawaited(_askAbout()),
                        icon: const Icon(Icons.format_quote),
                        child: const Text('Ask about this'),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
      ],
    );
  }
}

/// One entry of the View menu: [note], if any, says why it is as it is, and
/// a null [onToggle] fixes it.
typedef _ViewOption = ({
  String label,
  bool checked,
  String? note,
  VoidCallback? onToggle,
});

/// Whether any of [blocks] lies on one of [pages].
bool _anyOnPages(List<PdfTextBlock> blocks, Set<int> pages) =>
    blocks.any((block) => pages.contains(block.box.page));

/// Says that the scanned pages' text is OCR, and how to reach it: nothing
/// on the page shows it, and a drag selects nothing there.
class _OcrHint extends StatelessWidget {
  const _OcrHint();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        SoliplexSpacing.s3,
        0,
        SoliplexSpacing.s3,
        SoliplexSpacing.s2,
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Icon(
            Icons.document_scanner_outlined,
            size: SoliplexSpacing.s4,
            color: color,
          ),
          const SizedBox(width: SoliplexSpacing.s1),
          Flexible(
            child: Text(
              'Scanned pages: tap a paragraph to read, copy or ask about its '
              'text',
              style: theme.textTheme.bodySmall?.copyWith(color: color),
              textAlign: TextAlign.end,
            ),
          ),
        ],
      ),
    );
  }
}

/// A bar along the top of the view, filled as far as the view has scrolled
/// down the pages shown. Nothing shows while they all fit in the view.
class _ScrollProgress extends StatelessWidget {
  const _ScrollProgress({required this.status});

  final ReadonlySignal<PdfViewStatus> status;

  @override
  Widget build(BuildContext context) => Watch((context) {
        final progress = status.value.scrollProgress;
        if (progress == null) return const SizedBox.shrink();
        return IgnorePointer(
          child: Semantics(
            label: 'Reading progress',
            value: '${(progress * 100).round()}%',
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: FractionallySizedBox(
                widthFactor: progress,
                child: SizedBox(
                  height: SoliplexSpacing.s1,
                  child: ColoredBox(
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
            ),
          ),
        );
      });
}

extension on PdfExpand {
  /// The icon and label of the control.
  ({IconData icon, String label}) get _affordance => reset
      ? (icon: Icons.close_fullscreen, label: 'Reset layout')
      : (icon: Icons.open_in_full, label: 'Expand viewer');
}

extension on PdfFullScreen {
  /// The icon and label of the control.
  ({IconData icon, String label}) get _affordance => exit
      ? (icon: Icons.fullscreen_exit, label: 'Exit full screen')
      : (icon: Icons.fullscreen, label: 'Full screen');
}

/// A More menu entry: [label] beside [icon], disabled when [action] is null.
PopupMenuItem<VoidCallback?> _menuEntry(
  String label,
  IconData icon,
  VoidCallback? action,
) =>
    PopupMenuItem(
      value: action,
      enabled: action != null,
      child: ListTile(leading: Icon(icon), title: Text(label)),
    );

/// Download's entry in More, as [download] stands when the menu opens.
PopupMenuItem<VoidCallback?> _downloadEntry(
  BuildContext context,
  PdfDownload download,
) {
  final state = download.state();
  final (icon, label) = state.affordance;
  return _menuEntry(
    label,
    icon,
    state.canStart ? () => unawaited(download.start(context)) : null,
  );
}

/// The View menu's entries, one checkable item per option.
List<PopupMenuEntry<VoidCallback?>> _viewEntries(List<_ViewOption> options) => [
      for (final option in options)
        CheckedPopupMenuItem(
          value: option.onToggle,
          enabled: option.onToggle != null,
          checked: option.checked,
          child: switch (option.note) {
            null => Text(option.label),
            final note => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(option.label),
                  // Takes the entry's colour, greyed when fixed,
                  // where bodySmall would bring its own.
                  Builder(
                    builder: (context) => Text(
                      note,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: DefaultTextStyle.of(context).style.color,
                          ),
                    ),
                  ),
                ],
              ),
          },
        ),
    ];

class _Header extends StatelessWidget {
  const _Header({
    required this.controls,
    required this.shown,
    required this.more,
    required this.source,
    required this.status,
    required this.searching,
    required this.canSearch,
    required this.onSearch,
    required this.onContents,
    required this.readingContents,
    required this.contentsOpen,
    required this.viewOptions,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.download,
    required this.onOpenExternally,
    required this.expand,
    required this.fullScreen,
    required this.onClose,
  });

  /// The controls that move into More when the header is narrow, as
  /// `layOutPdfHeader` was given them.
  final Set<PdfHeaderControl> controls;

  /// Which of [controls] the header shows. The rest are in More.
  final Set<PdfHeaderControl> shown;

  /// Whether More shows.
  final bool more;

  final PdfViewerSource source;
  final ReadonlySignal<PdfViewStatus>? status;
  final bool searching;
  final bool canSearch;
  final VoidCallback onSearch;

  /// Opens or closes the table of contents; null hides its button, while
  /// the contents are read ([readingContents]) or when the document has
  /// none.
  final VoidCallback? onContents;

  /// Whether the contents are still being read: while they are and
  /// [onContents] is null, a disabled, shimmering contents icon holds the
  /// button's place; once read with none found, the file icon does.
  final bool readingContents;
  final bool contentsOpen;

  /// The View menu's entries, read as it opens. Null disables the View
  /// button and leaves View out of More.
  final List<_ViewOption> Function()? viewOptions;

  /// Null disables the Zoom in button, which stays in place.
  final VoidCallback? onZoomIn;

  /// Null disables the Zoom out button, which stays in place.
  final VoidCallback? onZoomOut;
  final PdfDownload? download;
  final VoidCallback? onOpenExternally;
  final PdfExpand? expand;
  final PdfFullScreen? fullScreen;
  final VoidCallback onClose;

  String get _searchLabel => searching ? 'Close search' : 'Search in document';

  @override
  Widget build(BuildContext context) {
    final buttons = _buttons(context);
    assert(
      setEquals(buttons.keys.toSet(), controls),
      'The header has a button for each of its controls: '
      '${buttons.keys} for $controls.',
    );
    return _row(context, buttons);
  }

  /// The buttons of the collapsible controls this header has.
  Map<PdfHeaderControl, Widget> _buttons(BuildContext context) => {
        if (controls.contains(PdfHeaderControl.view))
          PdfHeaderControl.view: PopupMenuButton<VoidCallback?>(
            tooltip: 'View',
            icon: const Icon(Icons.tune),
            enabled: viewOptions != null,
            onSelected: (toggle) => toggle?.call(),
            itemBuilder: (_) => _viewEntries(viewOptions?.call() ?? const []),
          ),
        if (download case final download?)
          PdfHeaderControl.download: _HeaderDownload(
            key: ValueKey(source.cacheKey),
            download: download,
          ),
        PdfHeaderControl.search: IconButton(
          tooltip: _searchLabel,
          isSelected: searching,
          icon: const Icon(Icons.search),
          onPressed: canSearch ? onSearch : null,
        ),
        if (fullScreen case final fullScreen?)
          PdfHeaderControl.fullScreen: IconButton(
            tooltip: fullScreen._affordance.label,
            icon: Icon(fullScreen._affordance.icon),
            onPressed: fullScreen.onPressed,
          ),
        if (expand case final expand?)
          PdfHeaderControl.expand: IconButton(
            tooltip: expand._affordance.label,
            icon: Icon(expand._affordance.icon),
            onPressed: expand.onPressed,
          ),
      };

  /// More's entries, read as the menu opens: the [collapsed] controls in
  /// header order, then its own.
  List<PopupMenuEntry<VoidCallback?>> _moreEntries(
    BuildContext context,
    Set<PdfHeaderControl> collapsed,
  ) {
    final entries = [
      for (final control in PdfHeaderControl.values.reversed)
        if (collapsed.contains(control)) ..._entriesFor(context, control),
    ];
    return [
      ...entries,
      if (onOpenExternally case final open?) ...[
        if (entries.isNotEmpty) const PopupMenuDivider(),
        _menuEntry('Open in browser', Icons.open_in_new, open),
      ],
    ];
  }

  /// [control]'s entries in More. The View menu's are listed under a
  /// heading, and only while [viewOptions] is set. Every other control
  /// always has an entry. View moves first, and `layOutPdfHeader` moves at
  /// least one other control with it unless More has entries of its own.
  /// So More is never empty.
  List<PopupMenuEntry<VoidCallback?>> _entriesFor(
    BuildContext context,
    PdfHeaderControl control,
  ) =>
      switch (control) {
        PdfHeaderControl.view => [
            if (viewOptions case final options?) ...[
              PopupMenuItem(
                enabled: false,
                child: Text(
                  'View',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
              ..._viewEntries(options()),
            ],
          ],
        PdfHeaderControl.download => [
            if (download case final download?)
              _downloadEntry(context, download),
          ],
        PdfHeaderControl.search => [
            _menuEntry(_searchLabel, Icons.search, canSearch ? onSearch : null),
          ],
        PdfHeaderControl.fullScreen => [
            if (fullScreen case final fullScreen?)
              _menuEntry(
                fullScreen._affordance.label,
                fullScreen._affordance.icon,
                fullScreen.onPressed,
              ),
          ],
        PdfHeaderControl.expand => [
            if (expand case final expand?)
              _menuEntry(
                expand._affordance.label,
                expand._affordance.icon,
                expand.onPressed,
              ),
          ],
      };

  Widget _row(BuildContext context, Map<PdfHeaderControl, Widget> buttons) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final status = this.status;
    return Padding(
      padding: pdfHeaderPadding,
      child: Row(
        children: [
          // The contents take the file icon's place, where a reader's
          // outline button usually sits.
          if (onContents case final toggle?)
            IconButton(
              tooltip: contentsOpen ? 'Close contents' : 'Contents',
              isSelected: contentsOpen,
              icon: const Icon(Icons.toc),
              onPressed: toggle,
            )
          else if (readingContents)
            IconButton(
              tooltip: 'Reading contents',
              icon: SoliplexShimmerText(
                baseColor: theme.disabledColor,
                // The sweep paints through the icon's alpha, so the icon is
                // kept opaque: the disabled button's dimmed icon colour
                // would dim the sweep a second time.
                child: Icon(Icons.toc, color: theme.colorScheme.onSurface),
              ),
              onPressed: null,
            )
          else ...[
            Icon(
              Icons.picture_as_pdf_outlined,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: SoliplexSpacing.s2),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Tooltip(
                        message: source.title,
                        // The title's own text already names it to a
                        // screen reader.
                        excludeFromSemantics: true,
                        // Selectable, as the app's other viewer titles are.
                        child: SelectableContent(
                          child: Text(
                            source.title,
                            style: theme.textTheme.titleSmall,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ),
                    CopyButton(
                      text: source.title,
                      tooltip: 'Copy file name',
                      iconSize: pdfHeaderCopyIconSize,
                    ),
                  ],
                ),
                if (status == null)
                  Text(
                    source.origin,
                    style: muted,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )
                else
                  Watch((context) {
                    final s = status.value;
                    final page = s.pageNumber;
                    final count = s.pageCount;
                    final shown = s.onlyPages?.length;
                    return Text(
                      [
                        source.origin,
                        if (page != null && count != null)
                          'Page $page of $count',
                        if (shown != null)
                          '$shown cited ${shown == 1 ? 'page' : 'pages'} shown',
                      ].join(' · '),
                      style: muted,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    );
                  }),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Zoom out',
            icon: const Icon(Icons.zoom_out),
            onPressed: onZoomOut,
          ),
          IconButton(
            tooltip: 'Zoom in',
            icon: const Icon(Icons.zoom_in),
            onPressed: onZoomIn,
          ),
          // In reverse of the order they move into More, so the next one to
          // move is the last of them.
          for (final control in PdfHeaderControl.values.reversed)
            if (buttons[control] case final button?
                when shown.contains(control))
              button,
          if (more)
            PopupMenuButton<VoidCallback?>(
              tooltip: 'More',
              icon: const Icon(Icons.more_vert),
              onSelected: (action) => action?.call(),
              itemBuilder: (_) => _moreEntries(
                context,
                controls.difference(shown),
              ),
            ),
          IconButton(
            tooltip: 'Close',
            icon: const Icon(Icons.close),
            onPressed: onClose,
          ),
        ],
      ),
    );
  }
}

/// Finds text in the document. Enter or F3 steps to the next match and,
/// with Shift, to the previous one. Escape closes the search.
class _SearchBar extends StatelessWidget {
  const _SearchBar({
    required this.query,
    required this.focusNode,
    required this.document,
    required this.onClose,
  });

  final TextEditingController query;
  final FocusNode focusNode;
  final PdfDocumentController document;
  final VoidCallback onClose;

  void _step({required bool back}) =>
      unawaited(back ? document.previousMatch() : document.nextMatch());

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Escape reaches the search as the app's DismissIntent, which the field
    // forwards up the tree when it has no toolbar showing.
    return Actions(
      actions: {
        DismissIntent: CallbackAction<DismissIntent>(
          onInvoke: (_) {
            onClose();
            return null;
          },
        ),
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.f3): () =>
              _step(back: false),
          const SingleActivator(LogicalKeyboardKey.f3, shift: true): () =>
              _step(back: true),
        },
        child: _searchRow(theme),
      ),
    );
  }

  Widget _searchRow(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        SoliplexSpacing.s3,
        0,
        SoliplexSpacing.s1,
        SoliplexSpacing.s2,
      ),
      child: Row(
        children: [
          Expanded(
            child: SoliplexInput(
              controller: query,
              focusNode: focusNode,
              hintText: 'Search in document',
              leadingIcon: const Icon(Icons.search),
              onChanged: document.search,
              textInputAction: TextInputAction.search,
              // Keeps the field focused, so the next Enter steps again.
              onEditingComplete: () =>
                  _step(back: HardwareKeyboard.instance.isShiftPressed),
            ),
          ),
          const SizedBox(width: SoliplexSpacing.s2),
          // Rebuilt by the query as well as the document: "No matches"
          // depends on whether anything has been typed.
          ListenableBuilder(
            listenable: query,
            builder: (context, _) => Watch((context) {
              final s = document.status.value;
              final hasMatches = s.matchCount > 0;
              final current = s.currentMatch;
              final String label;
              if (hasMatches && current != null) {
                label = '${current + 1} of ${s.matchCount}';
              } else if (hasMatches) {
                label = '${s.matchCount} match${s.matchCount == 1 ? '' : 'es'}';
              } else if (s.searching) {
                label = 'Searching…';
              } else if (query.text.trim().isEmpty) {
                label = '';
              } else {
                label = 'No matches';
              }
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Semantics(
                    container: true,
                    liveRegion: true,
                    label: current == null
                        ? null
                        : 'Match ${current + 1} of ${s.matchCount}',
                    excludeSemantics: current != null,
                    child: Text(label, style: theme.textTheme.labelMedium),
                  ),
                  IconButton(
                    tooltip: 'Previous match',
                    icon: const Icon(Icons.keyboard_arrow_up),
                    onPressed: hasMatches
                        ? () => unawaited(document.previousMatch())
                        : null,
                  ),
                  IconButton(
                    tooltip: 'Next match',
                    icon: const Icon(Icons.keyboard_arrow_down),
                    onPressed: hasMatches
                        ? () => unawaited(document.nextMatch())
                        : null,
                  ),
                ],
              );
            }),
          ),
        ],
      ),
    );
  }
}

/// Shown while the bytes are fetched. A spinner shows until the response
/// starts. A bar fills while a known size above zero bounds the bytes
/// received. Otherwise the bytes are counted beside a spinner.
class _FetchProgress extends StatelessWidget {
  const _FetchProgress({required this.title, required this.progress});

  final String title;
  final ({int received, int? total})? progress;

  @override
  Widget build(BuildContext context) {
    const spinner = CircularProgressIndicator();
    final progress = this.progress;
    if (progress == null) {
      return const _Message(leading: spinner, title: 'Waiting for the server…');
    }
    final (:received, :total) = progress;
    if (total == null || total == 0 || received > total) {
      return _Message(
        leading: spinner,
        title: 'Downloading ${formatFileSize(received)}…',
      );
    }
    return _Message(
      leading: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: SoliplexBreakpoints.mobile),
        child: LinearProgressIndicator(
          value: received / total,
          semanticsLabel: 'Downloading $title',
        ),
      ),
      title: 'Downloading',
      detail: '${formatFileSize(received)} of ${formatFileSize(total)}',
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({
    required this.leading,
    required this.title,
    this.detail,
    this.actions = const [],
  });

  final Widget leading;
  final String title;
  final String? detail;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(SoliplexSpacing.s6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            leading,
            const SizedBox(height: SoliplexSpacing.s3),
            Text(
              title,
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            if (detail case final detail?) ...[
              const SizedBox(height: SoliplexSpacing.s2),
              Text(
                detail,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
            ],
            if (actions.isNotEmpty) ...[
              const SizedBox(height: SoliplexSpacing.s4),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: SoliplexSpacing.s2,
                runSpacing: SoliplexSpacing.s2,
                children: actions,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The header's Download, among its actions: the download's outcome shows in
/// its icon, as a file row's does.
///
/// Keyed by the open file: another file's download can read another signal,
/// and a `Watch` rebuilt with a builder that reads a different signal shows
/// its value once but stays subscribed to the signals it last tracked.
class _HeaderDownload extends StatelessWidget {
  const _HeaderDownload({super.key, required this.download});

  final PdfDownload download;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Watch((context) {
      final state = download.state();
      final (icon, label) = state.affordance;
      return IconButton(
        // A spinner in the icon's place; the tooltip already names it to a
        // screen reader.
        icon: state is DownloadRunning
            ? ExcludeSemantics(child: ProgressRing(label: label))
            : Icon(icon, color: state.outcomeColor(colorScheme)),
        tooltip: label,
        onPressed:
            state.canStart ? () => unawaited(download.start(context)) : null,
      );
    });
  }
}

/// Above the document, under the header (and the search bar while it is
/// open), what became of the download.
///
/// A failure shows why, with a retry. The header's icon shows a failure, but
/// says why only in its tooltip. It shows until the download starts again,
/// is cleared or is dismissed.
///
/// With [showsProgress], it also says the download runs and that it saved.
/// That notice shows while the state reads running or saved, until it is
/// dismissed. Download is in More then, so its icon is not in the header
/// to say so.
///
/// It does not show where the page offers its own Download.
///
/// Announced to a screen reader. Keyed by the open file, for the reason
/// [_HeaderDownload] gives.
class _DownloadNotice extends StatelessWidget {
  const _DownloadNotice({
    super.key,
    required this.download,
    required this.fileName,
    required this.dismissedFailure,
    required this.onDismissFailure,
    required this.showsProgress,
    required this.onDismissProgress,
  });

  final PdfDownload download;
  final String fileName;
  final DownloadFailed? dismissedFailure;
  final ValueChanged<DownloadFailed> onDismissFailure;
  final bool showsProgress;
  final VoidCallback onDismissProgress;

  @override
  Widget build(BuildContext context) {
    return Watch((context) {
      final state = download.state();
      final colorScheme = Theme.of(context).colorScheme;
      final colors = SoliplexTheme.of(context).colors;
      final pill = switch (state) {
        DownloadFailed() when !identical(state, dismissedFailure) => NoticePill(
            icon: Icons.error_outline,
            background: colorScheme.errorContainer,
            foreground: colorScheme.onErrorContainer,
            message: 'Download failed: ${state.reason}',
            actionLabel: 'Retry',
            onAction: () => unawaited(download.start(context)),
            onDismiss: () => onDismissFailure(state),
          ),
        DownloadRunning() when showsProgress => NoticePill(
            icon: Icons.downloading,
            background: colorScheme.secondaryContainer,
            foreground: colorScheme.onSecondaryContainer,
            message: 'Downloading $fileName',
            onDismiss: onDismissProgress,
          ),
        DownloadSaved() when showsProgress => NoticePill(
            icon: Icons.check_circle_outline,
            background: colors.successContainer,
            foreground: colors.onSuccessContainer,
            message: 'Saved $fileName',
            onDismiss: onDismissProgress,
          ),
        DownloadIdle() ||
        DownloadFailed() ||
        DownloadRunning() ||
        DownloadSaved() =>
          null,
      };
      if (pill == null) return const SizedBox.shrink();
      return Semantics(
        liveRegion: true,
        child: Align(alignment: Alignment.centerLeft, child: pill),
      );
    });
  }
}

/// A labelled Download in the viewer's body, loading while the download
/// runs, and under it why a failed one failed. Keyed by the open file where
/// another file can replace it in place, for the reason [_HeaderDownload]
/// gives.
class _DownloadButton extends StatelessWidget {
  const _DownloadButton({super.key, required this.download});

  final PdfDownload download;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Watch((context) {
      final state = download.state();
      final (icon, label) = state.buttonAffordance;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SoliplexButton.outlined(
            onPressed: state.canStart
                ? () => unawaited(download.start(context))
                : null,
            isLoading: state is DownloadRunning,
            icon: Icon(icon),
            child: Text(label),
          ),
          // Always laid out, empty but for a failure, so the message around
          // it, centred, does not move when a reason comes and goes.
          const SizedBox(height: SoliplexSpacing.s2),
          Text(
            switch (state) {
              DownloadFailed(:final reason) => reason,
              DownloadIdle() || DownloadRunning() || DownloadSaved() => '',
            },
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.error),
            textAlign: TextAlign.center,
          ),
        ],
      );
    });
  }
}

/// A block of OCR text, to read, select part of, copy, or ask about. Pops
/// with the text to ask about, when asked.
class _OcrTextSheet extends StatefulWidget {
  const _OcrTextSheet({required this.block, required this.canAsk});

  final PdfTextBlock block;
  final bool canAsk;

  @override
  State<_OcrTextSheet> createState() => _OcrTextSheetState();
}

class _OcrTextSheetState extends State<_OcrTextSheet> {
  var _selection = '';

  /// The selection, or the whole block when nothing is selected, whitespace
  /// collapsed as a selection on the page is.
  String get _text =>
      (_selection.trim().isEmpty ? widget.block.text : _selection)
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();

  Future<void> _copy() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    await Clipboard.setData(ClipboardData(text: _text));
    messenger?.showSnackBar(const SnackBar(content: Text('Copied.')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final page = widget.block.box.page;
    final text = widget.block.text;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          SoliplexSpacing.s4,
          0,
          SoliplexSpacing.s4,
          SoliplexSpacing.s4,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('OCR text, p. $page', style: theme.textTheme.titleSmall),
            Text(
              'Read from the scan; it may contain recognition errors.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: SoliplexSpacing.s3),
            Flexible(
              child: SingleChildScrollView(
                child: SelectableText(
                  text,
                  style: theme.textTheme.bodyMedium,
                  onSelectionChanged: (selection, _) => setState(
                    () => _selection =
                        selection.isCollapsed ? '' : selection.textInside(text),
                  ),
                ),
              ),
            ),
            const SizedBox(height: SoliplexSpacing.s4),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: SoliplexSpacing.s2,
              runSpacing: SoliplexSpacing.s2,
              children: [
                SoliplexButton.outlined(
                  onPressed: () => unawaited(_copy()),
                  icon: const Icon(Icons.copy_outlined),
                  child: Text(
                      _selection.trim().isEmpty ? 'Copy' : 'Copy selection'),
                ),
                if (widget.canAsk)
                  SoliplexButton.filled(
                    onPressed: () => Navigator.of(context).pop(
                      PdfSelectedText(text: _text, pageNumber: page),
                    ),
                    icon: const Icon(Icons.format_quote),
                    child: const Text('Ask about this'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
