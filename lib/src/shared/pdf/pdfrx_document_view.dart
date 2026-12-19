import 'dart:async';
import 'dart:math' show min;

import 'package:collection/collection.dart' show IterableExtension;
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, HardwareKeyboard, LogicalKeyboardKey;
import 'package:pdfrx/pdfrx.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_design/soliplex_design.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../browser_menu.dart'
    if (dart.library.js_interop) '../browser_menu_web.dart';
import '../markdown/launch_markdown_link.dart';
import '../no_browser_menu.dart';
import 'only_pages_layout.dart';
import 'paper_highlight_painter.dart';
import 'indexed_badge.dart';
import 'pdf_document_view.dart';
import 'pdf_runtime.dart' if (dart.library.js_interop) 'pdf_runtime_web.dart';
import 'pdf_toc.dart';
import 'text_block_targets.dart';
import 'textless_pages.dart';

final _logger = LogManager.instance.getLogger('soliplex_frontend.pdf_viewer');

/// The [PdfDocumentViewFactory] the app uses: pdfrx over PDFium.
///
/// Kept to translation between pdfrx and [PdfDocumentController]; anything
/// with a decision in it lives in the pane, where tests reach it through a
/// fake.
Widget pdfrxDocumentView(PdfDocumentViewRequest request) =>
    PdfrxDocumentView(request: request);

class PdfrxDocumentView extends StatefulWidget {
  const PdfrxDocumentView({super.key, required this.request});

  final PdfDocumentViewRequest request;

  @override
  State<PdfrxDocumentView> createState() => _PdfrxDocumentViewState();
}

class _PdfrxDocumentViewState extends State<PdfrxDocumentView>
    implements PdfDocumentController {
  final _viewer = PdfViewerController();
  late final PdfTextSearcher _searcher;
  late final VoidCallback _stopListening;
  final _status = signal(const PdfViewStatus());

  /// Completes as the view goes, ending its walk of the document's tags.
  final _disposed = Completer<void>();
  PdfPassage? _passage;

  /// The passage's lines on each page, from [lineAround], with the page text
  /// they were read from. They are in the page's own coordinates, so zoom
  /// and scroll leave them as they are.
  final _passageLines =
      <int, ({PdfPageText text, Map<PdfPassageBox, PdfRect> lines})>{};

  /// The blocks of indexed text, by the page they are on.
  Map<int, List<PdfTextBlock>>? _textBlocks;
  PdfTextBlock? _selectedBlock;
  var _framed = false;
  Set<int>? _onlyPages;

  /// Where the view lands once the pages shown change; see
  /// [KeepPlaceSizeDelegateProvider].
  final _place = PdfPlaceAfterRelayout();
  var _reportedReady = false;

  /// The last jump to a heading, while it lands and while the view stays
  /// where it left it.
  PdfTocJump? _jumpedTo;

  /// How many Contents jumps have started, so a jump can tell whether
  /// another started since, while its page was being shown or while it
  /// landed. [_jumpedTo] can't tell: jumps to equal entries are equal.
  var _jumps = 0;

  /// The page a paging key last went to, until the view comes to rest; the
  /// next press steps on from it, as pdfrx's own paging does.
  int? _pagedTo;

  /// Whether the document allows copying its text; where it doesn't, its
  /// text can't be selected either, since a selection could go nowhere.
  var _copyAllowed = true;
  var _reportedFailure = false;

  @override
  ReadonlySignal<PdfViewStatus> get status => _status;

  @override
  void initState() {
    super.initState();
    ensurePdfRuntime();
    _searcher = PdfTextSearcher(_viewer);
    _stopListening = _searcher.addListener(_onSearchChanged);
    _viewer.addListener(_onViewChanged);
  }

  @override
  void dispose() {
    _disposed.complete();
    _viewer.removeListener(_onViewChanged);
    _stopListening();
    _searcher.dispose();
    _status.dispose();
    super.dispose();
  }

  /// pdfrx reports page changes and selections from inside layout, where a
  /// signal write would mark the pane's watchers dirty mid-frame; those wait
  /// for the frame to finish.
  void _update(PdfViewStatus Function(PdfViewStatus) change) {
    void apply() {
      if (mounted) _status.value = change(_status.value);
    }

    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => apply());
    } else {
      apply();
    }
  }

  /// pdfrx reports a page change only when the page changes; the reader
  /// moves within one on every pan, zoom and jump.
  void _onViewChanged() => _readPosition(settled: false);

  /// pdfrx calls this once the view comes to rest, also after an animation
  /// another move cancelled. A paging key's target ([_pagedTo]) is dropped
  /// here, not when its jump returns: a cancelled jump returns after the
  /// press that cancelled it, and would drop that press's target.
  void _onViewSettled() {
    _pagedTo = null;
    _readPosition(settled: true);
  }

  /// Reads the page being read, and the reading position, off the view;
  /// pdfrx's own current page can name a page out of view, or a hidden one.
  void _readPosition({required bool settled}) {
    if (!_viewer.isReady) return;
    final layout = _viewer.layout;
    final read = readView(
      pageLayouts: layout.pageLayouts,
      pageHeights: [for (final page in _viewer.document.pages) page.height],
      view: _viewer.visibleRect,
      documentHeight: layout.documentSize.height,
      lineBelowTop: _readingLineBelowTop,
      jumpedTo: _jumpedTo,
      settled: settled,
    );
    _jumpedTo = read.jump;
    _update(read.update);
  }

  void _onSearchChanged() => _update(
        (s) => s.copyWith(
          searching: _searcher.isSearching,
          matchCount: _searcher.matches.length,
          currentMatch: () =>
              _searcher.matches.isEmpty ? null : _searcher.currentIndex,
        ),
      );

  @override
  Future<void> goToPage(int pageNumber) => _goToPlace(pageNumber, null);

  @override
  Future<void> zoomIn() => _viewer.zoomUp();

  @override
  Future<void> zoomOut() => _viewer.zoomDown();

  @override
  void search(String query) {
    final pattern = query.trim();
    if (pattern.isEmpty) {
      _searcher.resetTextSearch();
    } else {
      // With pages hidden, the first match may be on one of them: going to
      // it waits for the reader to ask, since it shows every page.
      _searcher.startTextSearch(pattern, goToFirstMatch: _onlyPages == null);
    }
  }

  @override
  Future<void> nextMatch() => _goToMatch(nextMatchIndex);

  @override
  Future<void> previousMatch() => _goToMatch(previousMatchIndex);

  /// Goes to the match [pick] chooses, showing every page first when it is
  /// on a hidden one.
  Future<void> _goToMatch(int Function(int? current, int count) pick) async {
    final matches = _searcher.matches;
    if (matches.isEmpty) return;
    final index = pick(_searcher.currentIndex, matches.length);
    if (!await _reveal(matches[index].pageNumber)) return;
    await _searcher.goToMatchOfIndex(index);
  }

  /// Shows every page when [page] is hidden, and waits for them to lay out;
  /// false when the view went away meanwhile.
  Future<bool> _reveal(int page) async {
    final only = _onlyPages;
    if (only == null || only.contains(page)) return true;
    showOnlyPages(null);
    await SchedulerBinding.instance.endOfFrame;
    return mounted;
  }

  /// Steps the paging keys between the pages shown, as [pagingStep] says:
  /// with pages hidden, pdfrx's own paging would step through them one
  /// press at a time while the view stands still, and onto the last page
  /// it lands at that page's end. A step starts from the page a paging key
  /// last went to while the view still moves, else from [_pageOnLine]. Also takes what [takesSelectAll] says, and Cmd/Ctrl+C, to copy
  /// as [_copySelection] does. Null leaves every other key to pdfrx.
  bool? _onKey(
    PdfViewerKeyHandlerParams params,
    LogicalKeyboardKey key,
    bool isRealKeyPress,
  ) {
    final keyboard = HardwareKeyboard.instance;
    final commandPressed = keyboard.isMetaPressed || keyboard.isControlPressed;
    if (takesSelectAll(
      key,
      commandPressed: commandPressed,
      copyAllowed: _copyAllowed,
    )) {
      return true;
    }
    if (commandPressed && key == LogicalKeyboardKey.keyC) {
      unawaited(_copySelection());
      return true;
    }
    if (!_viewer.isReady) return null;
    final from = _pagedTo ?? _pageOnLine;
    if (from == null) return null;
    final step = pagingStep(
      key,
      shiftPressed: keyboard.isShiftPressed,
      shown: _onlyPages,
      pageCount: _viewer.pageCount,
      from: from,
    );
    if (step == null) return null;
    _pagedTo = step.page;
    // A step to the last page shown's bottom edge stops at the document's
    // end, that edge just above the view's bottom, not on the reading line:
    // the page ends the document.
    unawaited(
      _goToPlace(
        step.page,
        step.top,
        duration: const Duration(milliseconds: 100),
      ),
    );
    return true;
  }

  @override
  Future<List<PdfTocEntry>> loadOutline() async {
    if (!_viewer.isReady) return const [];
    // Read before the wait: the view may close while the outline is read,
    // and pdfrx then has no page count to give.
    final pageCount = _viewer.pageCount;
    // Through useDocument, which keeps the document open while it reads.
    final outline = await _viewer.useDocument((d) => d.loadOutline());
    return tocEntriesFromOutline(
      outline ?? const [],
      pageCount: pageCount,
      source: widget.request.sourceName,
    );
  }

  @override
  Future<List<PdfTocEntry>> loadTaggedHeadings() async {
    if (!_viewer.isReady) return const [];
    final headings = await _viewer.useDocument(
      (document) => taggedHeadings(document, stop: _disposed.future),
    );
    return nestHeadings(headings ?? const []);
  }

  @override
  Future<void> goToEntry(PdfTocEntry entry) async {
    final jump = ++_jumps;
    // Nowhere to go once the view is gone, its document is not open, or a
    // later jump started while this one's page was being shown.
    if (!await _reveal(entry.page) || jump != _jumps || !_viewer.isReady) {
      return;
    }
    // Recorded before the move's first frame, as its frames pass other
    // headings.
    _jumpedTo = (entry: entry, view: null);
    _onViewChanged();
    var went = false;
    try {
      went = await _goToPlace(entry.page, entry.top);
    } finally {
      // Unless a later jump has started, a move that throws, or that
      // another move cancels, leaves no jump standing.
      if (mounted && jump == _jumps) {
        _jumpedTo = went ? (entry: entry, view: _viewer.visibleRect) : null;
        _onViewChanged();
      }
    }
  }

  /// Puts the place at [left] and [top] on [page], in points from the left
  /// and bottom edges of the page as shown, turned by its rotation, at the
  /// start of the reading line, at the current zoom: the view's top-left
  /// corner goes the reading line's depth above and left of it. pdfrx keeps
  /// that corner on the page, so a place nearer the page's top or left edge
  /// than that goes with the edge at the view's. A null [top] is the page's
  /// top, a null [left] its left edge. A page outside the document is the
  /// nearest one in it: a citation's page can name a page the file lacks.
  /// False when another move cancelled it.
  ///
  /// Async, so a failure reaches the caller as the returned future's error,
  /// as pdfrx's own moves' do, never as a throw where it is called.
  Future<bool> _goToPlace(
    int page,
    double? top, {
    double? left,
    Duration duration = const Duration(milliseconds: 200),
  }) async {
    final dest = readingLineDest(
      page,
      top,
      left: left,
      pages: _viewer.document.pages,
      pageLayouts: _viewer.layout.pageLayouts,
      lineBelowTop: _readingLineBelowTop,
    );
    return _viewer.goToDest(dest, duration: duration);
  }

  /// The page under the reading line, null when none shows. At the
  /// document's end it is not the page being read
  /// ([PdfViewStatus.pageNumber]), which is the one under the view's bottom
  /// edge. With several pages in view there, Page Up from the page at the
  /// bottom would go to the top of a page that can't rise, and the view
  /// would not move.
  int? get _pageOnLine => _viewer.isReady
      ? pageAtLine(
          _viewer.layout.pageLayouts,
          _viewer.visibleRect.top + _readingLineBelowTop,
        )
      : null;

  double get _readingLineBelowTop =>
      readingLineBelowTop(_viewer.viewSize, zoom: _viewer.currentZoom);

  /// Copies the selected text, its pages joined as [copyPageTexts] joins
  /// them: pdfrx's own copy runs the last word of one page into the first
  /// of the next. Whether it was copied. With nothing selected, or copying
  /// forbidden, it does nothing and says nothing, as Cmd/Ctrl+C does
  /// anywhere.
  Future<bool> _copySelection() async {
    final selection = _viewer.textSelectionDelegate;
    if (!selection.hasSelectedText || !selection.isCopyAllowed) return false;
    return copyPageTexts(
      () async => [
        for (final range in await selection.getSelectedTextRanges()) range.text,
      ],
      source: widget.request.sourceName,
    );
  }

  @override
  Future<PdfSelectedText?> takeSelection() async {
    final selection = _viewer.textSelectionDelegate;
    if (!selection.hasSelectedText) return null;
    final ranges = await selection.getSelectedTextRanges();
    if (ranges.isEmpty) return null;
    final text = joinPageTexts([for (final range in ranges) range.text])
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    await selection.clearTextSelection();
    _update((s) => s.copyWith(hasSelection: false));
    if (text.isEmpty) return null;
    return PdfSelectedText(text: text, pageNumber: ranges.first.pageNumber);
  }

  @override
  Future<void> showPassage(PdfPassage? passage, {bool reveal = true}) async {
    _passage = passage;
    _passageLines.clear();
    _viewer.invalidate();
    if (!reveal) return;
    // Pages shown or hidden a moment ago are laid out in the coming frame,
    // landing where they keep the reader's place; the passage goes after.
    if (_place.pending != null) {
      await SchedulerBinding.instance.endOfFrame;
      if (!mounted || !identical(_passage, passage)) return;
    }
    if (passage == null) return;
    final place = passagePlace(passage, _viewer.document.pages);
    if (place == null) return;
    // A move a later one cancels needs no word: the reader, or the app, has
    // moved on.
    await _goToPlace(place.page, place.top, left: place.left);
  }

  /// Where to land once [shown] are the pages shown: [_pageOnLine], at the
  /// same point, if it still shows; else the top of the nearest page that
  /// does. Null before the document has laid out, or when no page shows.
  PdfPlace? _placeOnceShown(Set<int>? shown) {
    final page = _pageOnLine;
    if (page == null) return null;
    return placeOnceShown(
      pageLayouts: _viewer.layout.pageLayouts,
      view: _viewer.visibleRect,
      page: page,
      lineBelowTop: _readingLineBelowTop,
      shownAfter: shown,
    );
  }

  /// The pages with paragraphs of indexed text, for the menu's note on a
  /// page without text of its own ([textMenuFor]).
  Set<int> get _paragraphPages => widget.request.onTextBlockTap == null
      ? const {}
      : {...?_textBlocks?.keys};

  /// The page shown under [local], a point in the viewer; null between
  /// pages and off them.
  int? _pageShownAt(Offset local) {
    if (!_viewer.isReady) return null;
    return pageShownAt(
      _viewer.layout.pageLayouts,
      _viewer.localToDocument(local),
    );
  }

  /// The passage's context and anchor boxes on [page]. Empty without one.
  ({List<Rect> context, List<Rect> anchor}) _passageOn(
    PdfPage page,
    Rect pageRect,
  ) {
    final passage = _passage;
    List<Rect> onPage(List<PdfPassageBox>? boxes) => [
          for (final box in boxes ?? const <PdfPassageBox>[])
            if (box.page == page.pageNumber)
              _pdfRect(box).toRectInDocument(page: page, pageRect: pageRect),
        ];
    return (
      context: onPage(passage?.context),
      anchor: onPage(passage?.anchor),
    );
  }

  /// Each passage box on [page], placed by [pageRect], with its line of
  /// text from [lineAround]: the box itself while the page's text is not
  /// loaded. A page whose text is not loaded keeps its bars beside the
  /// boxes.
  Map<Rect, Rect> _passageLinesOn(PdfPage page, Rect pageRect) {
    final passage = _passage;
    if (passage == null) return const {};
    // pdfrx loads the text of every page it paints while text can be
    // selected, and repaints once a visible page's text arrives.
    final text =
        PdfPageTextCache.forDocument(page.document).get(page.pageNumber);
    final boxes = [
      for (final box in [...passage.context, ...passage.anchor])
        if (box.page == page.pageNumber) box,
    ];
    var lines = const <PdfPassageBox, PdfRect>{};
    if (text != null) {
      final cached = _passageLines[page.pageNumber];
      if (identical(cached?.text, text)) {
        lines = cached!.lines;
      } else {
        lines = {for (final box in boxes) box: lineAround(_pdfRect(box), text)};
        _passageLines[page.pageNumber] = (text: text, lines: lines);
      }
    }
    Rect place(PdfRect rect) =>
        rect.toRectInDocument(page: page, pageRect: pageRect);
    return {
      for (final box in boxes)
        place(_pdfRect(box)): place(lines[box] ?? _pdfRect(box)),
    };
  }

  void _paintPassage(Canvas canvas, Rect pageRect, PdfPage page) {
    final (:context, :anchor) = _passageOn(page, pageRect);
    if (context.isEmpty && anchor.isEmpty) return;
    final lines = _passageLinesOn(page, pageRect);
    paintPaperPassage(
      canvas,
      zoom: _viewer.currentZoom,
      context: context,
      anchor: anchor,
      untinted: _currentMatchOn(page, pageRect),
      lineOf: (box) => lines[box]!,
    );
  }

  @override
  void showTextBlocks(
    List<PdfTextBlock>? blocks, {
    PdfTextBlock? selected,
    bool framed = false,
  }) {
    if (!mounted) return;
    setState(() {
      _textBlocks = blocks?.groupListsBy((block) => block.box.page);
      _selectedBlock = blocks == null ? null : selected;
      _framed = framed;
    });
    _viewer.invalidate();
  }

  @override
  void showOnlyPages(Set<int>? pages) {
    if (!mounted || setEquals(pages, _onlyPages)) return;
    final shown = pages == null ? null : Set<int>.unmodifiable(pages);
    _place.pending = _placeOnceShown(shown);
    // A paging key's target belongs to the pages shown before.
    _pagedTo = null;
    // Taken as the pages are laid out again, in this frame; dropped after
    // it if they weren't, so a later relayout doesn't use it.
    SchedulerBinding.instance
        .addPostFrameCallback((_) => _place.pending = null);
    setState(() => _onlyPages = shown);
    _update((s) => s.copyWith(onlyPages: () => shown));
  }

  /// Brackets every block on [page] when framed, and marks the chosen one.
  void _paintTextBlocks(Canvas canvas, Rect pageRect, PdfPage page) {
    final blocks = _textBlocks;
    if (blocks == null) return;
    Rect place(PdfTextBlock block) =>
        _pdfRect(block.box).toRectInDocument(page: page, pageRect: pageRect);
    final selected = _selectedBlock;
    final onPage = selected != null && selected.box.page == page.pageNumber;
    if (!_framed && !onPage) return;
    paintPaperTextBlocks(
      canvas,
      zoom: _viewer.currentZoom,
      blocks: _framed ? [...?blocks[page.pageNumber]?.map(place)] : const [],
      selected: onPage ? place(selected) : null,
    );
  }

  List<Widget> _pageOverlays(
    BuildContext context,
    Rect pageRect,
    PdfPage page,
  ) =>
      [
        ..._textBlockTargets(pageRect, page),
        if (showsIndexedBadge(
          _textBlocks,
          framed: _framed,
          page: page.pageNumber,
        ))
          const Positioned(
            left: SoliplexSpacing.s2,
            top: SoliplexSpacing.s2,
            child: IndexedBadge(),
          ),
      ];

  /// The tap targets of the blocks on [page], placed by [textBlockTargets]
  /// relative to the page's top-left corner as shown, or none. The viewer
  /// still pans and zooms over them.
  List<Widget> _textBlockTargets(Rect pageRect, PdfPage page) {
    final onTap = widget.request.onTextBlockTap;
    final onPage = _textBlocks?[page.pageNumber];
    if (onTap == null || onPage == null) return const [];
    // The targets are measured as the painter measures the brackets: at the
    // page's size in the document, where strokes and gaps are divided by
    // the zoom. Then they are scaled to the page as shown.
    final pageInDocument = _viewer.layout.pageLayouts[page.pageNumber - 1];
    final scale = pageRect.width / pageInDocument.width;
    final blockRects = [
      for (final block in onPage)
        _pdfRect(block.box).toRect(
          page: page,
          scaledPageSize: pageInDocument.size,
        ),
    ];
    final targets = textBlockTargets(
      blockRects,
      zoom: _viewer.currentZoom,
      framed: _framed,
      textless: _status.value.textlessPages.contains(page.pageNumber),
    );
    if (targets.isEmpty) return const [];
    Rect shown(Rect rect) => Rect.fromLTRB(
          rect.left * scale,
          rect.top * scale,
          rect.right * scale,
          rect.bottom * scale,
        );
    return [
      Positioned.fill(
        child: TextBlockTargets(
          blocks: onPage,
          blockRects: [for (final rect in blockRects) shown(rect)],
          targets: [for (final target in targets) shown(target)],
          onTap: onTap,
        ),
      ),
    ];
  }

  /// The rectangles of the search match at [index], on [page], placed in
  /// the document by [pageRect].
  List<Rect> _matchRects(int index, PdfPage page, Rect pageRect) => [
        for (final fragment
            in _searcher.matches[index].enumerateFragmentBoundingRects())
          fragment.bounds.toRectInDocument(page: page, pageRect: pageRect),
      ];

  /// The current search match's rectangles on [page]. Empty when it is on
  /// another page or there is none.
  List<Rect> _currentMatchOn(PdfPage page, Rect pageRect) {
    final index = _searcher.currentIndex;
    if (index == null ||
        _searcher.matches[index].pageNumber != page.pageNumber) {
      return const [];
    }
    return _matchRects(index, page, pageRect);
  }

  void _paintSelection(Canvas canvas, Rect pageRect, PdfPage page) {
    final ends = _viewer.textSelectionDelegate.textSelectionPointRange;
    if (ends == null) return;
    final range = selectionOnPage(
      ends,
      page.pageNumber,
      // pdfrx loads the text of every page it paints while text can be
      // selected, and repaints once a visible page's text arrives.
      wholePageText: () =>
          PdfPageTextCache.forDocument(page.document).get(page.pageNumber),
    );
    if (range == null) return;
    final (:context, :anchor) = _passageOn(page, pageRect);
    paintPaperSelection(
      canvas,
      selected: [
        for (final fragment in range.enumerateFragmentBoundingRects())
          fragment.bounds.toRectInDocument(page: page, pageRect: pageRect),
      ],
      cited: [...context, ...anchor],
    );
  }

  void _paintMatches(Canvas canvas, Rect pageRect, PdfPage page) {
    final range = _searcher.getMatchesRangeForPage(page.pageNumber);
    if (range == null) return;
    paintPaperMatches(
      canvas,
      zoom: _viewer.currentZoom,
      page: pageRect,
      others: [
        for (var i = range.start; i < range.end; i++)
          if (i != _searcher.currentIndex) _matchRects(i, page, pageRect),
      ],
      current: _currentMatchOn(page, pageRect),
    );
  }

  void _onViewerReady(PdfDocument document, PdfViewerController viewer) {
    // The cached lines belong to the last document's text.
    _passageLines.clear();
    final copyAllowed = document.permissions?.allowsCopying != false;
    if (copyAllowed != _copyAllowed) setState(() => _copyAllowed = copyAllowed);
    _update((s) => s.copyWith(pageCount: document.pages.length));
    _onViewChanged();
    if (_reportedReady) return;
    _reportedReady = true;
    // pdfrx's own opening jump names no edge, which on the last page lands
    // at its end.
    unawaited(
      _goToPlace(widget.request.initialPage, null, duration: Duration.zero),
    );
    widget.request.onReady(this);
    unawaited(_findTextlessPages(document));
  }

  /// Reports the pages without text of their own as they are found, then
  /// that every page is checked: the check ends early only when the view
  /// goes, its document with it.
  Future<void> _findTextlessPages(PdfDocument document) async {
    await findTextlessPages(
      document,
      source: widget.request.sourceName,
      stopped: () => !mounted,
      report: _onTextlessPages,
    );
    if (mounted) _update((s) => s.copyWith(checkedEveryPage: true));
  }

  /// A page found textless after the blocks arrived takes their tap
  /// targets; pdfrx builds those only when the viewer updates.
  void _onTextlessPages(Set<int> pages) {
    _update((s) => s.copyWith(textlessPages: pages));
    if (_textBlocks != null) _viewer.invalidate();
  }

  /// pdfrx builds its error banner from inside the viewer's build; the
  /// failure reaches the pane after the frame, once.
  Widget _onLoadError(Object error, StackTrace? stackTrace) {
    if (!_reportedFailure) {
      _reportedFailure = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.request.onLoadFailed(error, stackTrace);
      });
    }
    return const SizedBox.shrink();
  }

  /// Opens [link]'s URL, or goes to its destination. A destination to no
  /// page of the document leads nowhere, and is logged; a link with neither
  /// leads nowhere. A destination is measured on the page as stored,
  /// unturned, so on a page with a rotation it misses its place.
  void _onLinkTap(PdfLink link) {
    final url = link.url;
    if (url != null) {
      unawaited(launchMarkdownLink(url.toString()));
    } else if (link.dest case final dest?
        when linkDestInDocument(
          dest,
          pageCount: _viewer.pageCount,
          source: widget.request.sourceName,
        )) {
      final place = destPlace(dest);
      unawaited(_goToPlace(dest.pageNumber, place.top, left: place.left));
    }
  }

  Widget? _buildTextMenu(
    BuildContext context,
    PdfViewerContextMenuBuilderParams params,
  ) {
    final onAskAbout = widget.request.onAskAbout;
    final selection = params.textSelectionDelegate;
    final status = _status.value;
    final menu = textMenuFor(
      hasSelection: selection.hasSelectedText,
      overSelection: params.contextMenuFor == PdfViewerPart.selectedText,
      canAskAbout: onAskAbout != null,
      selectingAll: selection.isSelectingAllText,
      copyAllowed: selection.isCopyAllowed,
      // A menu over the selection acts on it wherever it shows; any other
      // offers what acts where it shows, at anchorA: the press, except on
      // desktop and the web after a word was long-pressed, when pdfrx puts
      // it at the selection's end.
      pressedPage: _pageShownAt(params.anchorA),
      textlessPages: status.textlessPages,
      pageCount: status.pageCount ?? 0,
      paragraphPages: _paragraphPages,
    );
    if (menu == null) return null;
    return Align(
      alignment: Alignment.topLeft,
      child: PdfTextMenu(
        anchors: TextSelectionToolbarAnchors(
          primaryAnchor: params.anchorA,
          secondaryAnchor: params.anchorB,
        ),
        note: menu.note,
        items: [
          for (final item in menu.items)
            switch (item) {
              PdfMenuItem.askAbout => ContextMenuButtonItem(
                  label: 'Ask about this',
                  onPressed: () {
                    params.dismissContextMenu();
                    onAskAbout?.call();
                  },
                ),
              PdfMenuItem.copy => ContextMenuButtonItem(
                  // A failed copy keeps the selection, and the menu, for
                  // another try.
                  onPressed: () async {
                    if (await _copySelection()) {
                      await selection.clearTextSelection();
                    }
                  },
                  type: ContextMenuButtonType.copy,
                ),
              PdfMenuItem.selectAll => ContextMenuButtonItem(
                  onPressed: () => selection.selectAllText(),
                  type: ContextMenuButtonType.selectAll,
                ),
            },
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final request = widget.request;
    final params = PdfViewerParams(
      backgroundColor: theme.colorScheme.surfaceContainerLow,
      sizeDelegateProvider: KeepPlaceSizeDelegateProvider(_place),
      layoutStrategy: switch (_onlyPages) {
        final pages? => OnlyPagesLayout(pages),
        null => const SequentialPagesLayout(),
      },
      onViewerReady: _onViewerReady,
      onKey: _onKey,
      onAnimationEnd: _onViewSettled,
      // The passage first, so a search match shows on top of it.
      // The selection last, so it covers the marks under it: it tints them,
      // or inverts them inside a citation.
      pagePaintCallbacks: [
        _paintPassage,
        _paintTextBlocks,
        _paintMatches,
        _paintSelection,
      ],
      pageOverlaysBuilder: _pageOverlays,
      textSelectionParams: PdfTextSelectionParams(
        enabled: _copyAllowed,
        buildSelectionHandle: selectionHandle,
        onTextSelectionChange: (selection) => _update(
          (s) => s.copyWith(hasSelection: selection.hasSelectedText),
        ),
      ),
      buildContextMenu: _buildTextMenu,
      errorBannerBuilder: (context, error, stackTrace, _) =>
          _onLoadError(error, stackTrace),
      // Links stay unmarked: only citations, search matches, indexed text
      // and a selection mark the page.
      linkHandlerParams: PdfLinkHandlerParams(
        onLinkTap: _onLinkTap,
        linkColor: Colors.transparent,
      ),
    );

    final bytes = request.bytes;
    final viewer = bytes != null
        ? PdfViewer.data(
            bytes,
            sourceName: request.sourceName,
            passwordProvider: request.passwordProvider,
            controller: _viewer,
            initialPageNumber: request.initialPage,
            params: params,
          )
        : PdfViewer.uri(
            request.uri!,
            passwordProvider: request.passwordProvider,
            controller: _viewer,
            initialPageNumber: request.initialPage,
            params: params,
          );

    // pdfrx's own selection fill is clear, so only [_paintSelection] shows.
    return Theme(
      data: theme.copyWith(
        textSelectionTheme: theme.textSelectionTheme.copyWith(
          selectionColor: Colors.transparent,
        ),
      ),
      // On the web the browser's own menu would open over the view's:
      // pdfrx blocks it only while the viewer has the keyboard focus.
      child: NoBrowserMenu(blockBrowserMenu: blockBrowserMenu, child: viewer),
    );
  }
}

/// Where to go for [passage] in a document of [pages]: its first page, and
/// the top-left corner of its boxes there — its anchor's, or with no anchor
/// its context's — in points from the left and bottom edges of that page as
/// shown, turned by its rotation. The boxes are measured on the page as
/// stored, unturned. Null when it has no boxes.
@visibleForTesting
({int page, double left, double top})? passagePlace(
  PdfPassage passage,
  List<PdfPage> pages,
) {
  final page = passage.firstPage;
  if (page == null) return null;
  final boxes = passage.anchor.isEmpty ? passage.context : passage.anchor;
  final pdfPage = pages[page - 1];
  final rect = boxes
      .where((box) => box.page == page)
      .map(_pdfRect)
      .reduce((a, b) => a.merge(b))
      .rotate(pdfPage.rotation.index, pdfPage);
  return (page: page, left: rect.left, top: rect.top);
}

/// A box as pdfrx's rect, its edges ordered whichever way they came.
PdfRect _pdfRect(PdfPassageBox box) => PdfRect(
      box.left < box.right ? box.left : box.right,
      box.top > box.bottom ? box.top : box.bottom,
      box.left < box.right ? box.right : box.left,
      box.top > box.bottom ? box.bottom : box.top,
    );

/// [nodes] as table of contents entries, for a document of [pageCount]
/// pages. A node that leads nowhere — no destination, one to no page of the
/// document, or no title — is left out, its children taking its place.
/// PDFium gives a destination it can't resolve as page 0. The pages of
/// destinations to no page of the document are logged with [source].
@visibleForTesting
List<PdfTocEntry> tocEntriesFromOutline(
  List<PdfOutlineNode> nodes, {
  required int pageCount,
  required String source,
}) {
  final missing = <int>{};
  final entries = _outlineEntries(nodes, pageCount, missing);
  if (missing.isNotEmpty) {
    _logger.warning(
      'PDF outline entries lead to pages the document lacks',
      attributes: {
        'source': source,
        'pages': missing.toList()..sort(),
        'pageCount': pageCount,
      },
    );
  }
  return entries;
}

/// [tocEntriesFromOutline]'s entries, adding to [missing] the pages of
/// destinations to no page of the document.
List<PdfTocEntry> _outlineEntries(
  List<PdfOutlineNode> nodes,
  int pageCount,
  Set<int> missing,
) {
  final entries = <PdfTocEntry>[];
  for (final node in nodes) {
    final children = _outlineEntries(node.children, pageCount, missing);
    final dest = node.dest;
    final title = node.title.trim();
    if (dest == null || title.isEmpty) {
      entries.addAll(children);
    } else if (!pageInDocument(dest.pageNumber, pageCount: pageCount)) {
      missing.add(dest.pageNumber);
      entries.addAll(children);
    } else {
      entries.add(
        PdfTocEntry(
          title: title,
          page: dest.pageNumber,
          top: destPlace(dest).top,
          children: children,
        ),
      );
    }
  }
  return entries;
}

/// The headings [document]'s pages tag H1–H6, in logical order, page by
/// page. A heading whose text can't be told for certain is left out. One
/// whose text is known but whose place on its page isn't is kept, with no
/// height. PDFium lists only elements that own content on the page, so
/// a heading none of whose content is there never appears.
///
/// All or nothing: throws when a page's tags can't be read, since Contents
/// with holes could mislead. None for an untagged document. None once
/// [stop] completes, unless the last page was already being read. If pdfrx
/// closes the document, none when the next page hasn't loaded yet;
/// otherwise it throws.
@visibleForTesting
Future<List<PdfLeveledHeading>> taggedHeadings(
  PdfDocument document, {
  required Future<void> stop,
}) async {
  var stopped = false;
  unawaited(stop.then((_) => stopped = true));
  final found = <PdfLeveledHeading>[];
  for (final listed in document.pages) {
    // pdfrx loads pages only while its view is open, and the document stays
    // open while this reads it: without [stop], a page left unloaded would
    // be waited for, and the document held, for good.
    final page = await listed.waitForLoaded(cancelLoading: stop);
    if (stopped || page == null) return const [];
    final tree = await page.loadStructTree();
    // PDFium's implementation, not its documented contract, gives no tree
    // only for a document not marked as tagged (`CPDF_StructTree::LoadPage`
    // checks `/MarkInfo /Marked`), so the first page answers for the rest.
    if (tree == null) return const [];
    found.addAll(taggedHeadingsOn(tree));
  }
  return found;
}

/// The headings [tree]'s page tags H1–H6, each titled by its ActualText,
/// else its text, run onto one line; one with neither is left out.
@visibleForTesting
List<PdfLeveledHeading> taggedHeadingsOn(PdfPageStructTree tree) {
  final found = <PdfLeveledHeading>[];
  for (final heading in tree.headings) {
    final title =
        switch (heading.actualText?.replaceAll(RegExp(r'\s+'), ' ').trim()) {
      final text? when text.isNotEmpty => text,
      _ => heading.displayText,
    };
    if (title == null || title.isEmpty) continue;
    found.add((
      level: heading.headingLevel!,
      title: title,
      page: tree.pageNumber,
      top: heading.firstContentRect?.top,
    ));
  }
  return found;
}

/// Whether [dest], a link's destination, names a page of a document of
/// [pageCount] pages; when it doesn't, logs its page with [source]. PDFium
/// gives a destination it can't resolve as page 0.
@visibleForTesting
bool linkDestInDocument(
  PdfDest dest, {
  required int pageCount,
  required String source,
}) {
  if (pageInDocument(dest.pageNumber, pageCount: pageCount)) return true;
  _logger.warning(
    'PDF link leads to a page the document lacks',
    attributes: {
      'source': source,
      'page': dest.pageNumber,
      'pageCount': pageCount,
    },
  );
  return false;
}

/// How far down a document [documentHeight] tall [view] has scrolled,
/// from 0 at its top to 1 at its end; null while all of it fits in the
/// view, when there is nowhere to scroll.
@visibleForTesting
double? scrollProgressIn({required Rect view, required double documentHeight}) {
  final travel = documentHeight - view.height;
  if (travel <= 0) return null;
  return (view.top / travel).clamp(0.0, 1.0);
}

/// How far below the view's top the reading line runs: where a jump puts
/// its place, and where the reader's position is read. 48 logical pixels,
/// never more than a quarter of the view's shorter side, given in the
/// layout's units, which the view's [zoom] scales.
@visibleForTesting
double readingLineBelowTop(Size viewSize, {required double zoom}) =>
    min(SoliplexSpacing.s6 * 2, viewSize.shortestSide / 4) / zoom;

/// The XYZ destination that puts the place at [left] and [top] on [page] at
/// the start of the reading line, [lineBelowTop] layout units below the
/// view's top and as far in from its left, keeping the zoom. [left] and
/// [top] are in points from the left and bottom edges of the page as
/// shown; a null [top] is the page's top, a null [left] its left edge. A
/// page outside [pages] is the nearest one in it. [pageLayouts] give each
/// page's scale, its width: a hidden page has no height.
@visibleForTesting
PdfDest readingLineDest(
  int page,
  double? top, {
  required double? left,
  required List<PdfPage> pages,
  required List<Rect> pageLayouts,
  required double lineBelowTop,
}) {
  final number = page.clamp(1, pages.length);
  final pdfPage = pages[number - 1];
  // The line's depth in points: PDF y runs up the page.
  final inset = lineBelowTop * pdfPage.width / pageLayouts[number - 1].width;
  return PdfDest(number, PdfDestCommand.xyz, [
    (left ?? 0) - inset,
    (top ?? pdfPage.height) + inset,
    null,
  ]);
}

/// Where on its page [dest] points, in points from the page's left and
/// bottom edges: each null where its command names none.
@visibleForTesting
({double? left, double? top}) destPlace(PdfDest dest) {
  final params = dest.params ?? const [];
  double? at(int i) => i < params.length ? params[i] : null;
  return switch (dest.command) {
    PdfDestCommand.xyz => (left: at(0), top: at(1)),
    PdfDestCommand.fitH || PdfDestCommand.fitBH => (left: null, top: at(0)),
    PdfDestCommand.fitV || PdfDestCommand.fitBV => (left: at(0), top: null),
    // Left, bottom, right, top.
    PdfDestCommand.fitR => (left: at(0), top: at(3)),
    PdfDestCommand.fit || PdfDestCommand.fitB || PdfDestCommand.unknown => (
        left: null,
        top: null
      ),
  };
}

/// How close, in layout units, the view must come to the document's start
/// or end to be there.
const _documentEdgeWithin = 1.0;

/// A jump to a Contents [entry], and the view it left; [view] is null while
/// the jump is still landing.
typedef PdfTocJump = ({PdfTocEntry entry, Rect? view});

/// Where the reader is, seen through [view] of a document [documentHeight]
/// tall, laid out as [pageLayouts], each page [pageHeights] points tall: see
/// [PdfViewStatus.readingPosition]; and whether [jumpedTo] still stands.
///
/// The reading line, [lineBelowTop] layout units below [view]'s top, is read
/// on its page ([pageAtLine]), at that page's top when the line falls in
/// the gap above it. At the document's end the view's bottom edge stands in
/// for the line. The position is null when no page shows. The jump stands while it is landing and while [view] is the one it
/// left. A jump the view has [settled] before it landed was cancelled.
@visibleForTesting
({PdfReadingPosition? position, PdfTocJump? jump}) readingPositionIn({
  required List<Rect> pageLayouts,
  required List<double> pageHeights,
  required Rect view,
  required double documentHeight,
  required double lineBelowTop,
  required PdfTocJump? jumpedTo,
  required bool settled,
}) {
  final landing = jumpedTo?.view == null && !settled;
  final jump =
      jumpedTo != null && (landing || jumpedTo.view == view) ? jumpedTo : null;
  final atEnd = view.top > _documentEdgeWithin &&
      view.bottom >= documentHeight - _documentEdgeWithin;
  final edge = atEnd ? view.bottom : view.top + lineBelowTop;
  final page = pageAtLine(pageLayouts, edge);
  if (page == null) return (position: null, jump: jump);
  final rect = pageLayouts[page - 1];
  final height = pageHeights[page - 1];
  final down = ((edge - rect.top) / rect.height).clamp(0.0, 1.0);
  return (position: (page: page, top: height - down * height), jump: jump);
}

/// The page shown under [line], a depth in the layout: the first page
/// shown that reaches below it, which is the one below when [line] falls in
/// a gap, or the last page shown when [line] is past them all. Null when no
/// page shows.
@visibleForTesting
int? pageAtLine(List<Rect> pageLayouts, double line) {
  int? last;
  for (var i = 0; i < pageLayouts.length; i++) {
    final rect = pageLayouts[i];
    if (rect.height <= 0) continue;
    if (rect.bottom > line) return i + 1;
    last = i + 1;
  }
  return last;
}

/// What [view] of the document says of the reader, as the change to make
/// to the view's status: the reading position, its page as the page being
/// read, and the jump that stands ([readingPositionIn], whose arguments
/// these are), and how far the view has scrolled ([scrollProgressIn]). Also
/// the jump to keep for the next view.
@visibleForTesting
({PdfViewStatus Function(PdfViewStatus) update, PdfTocJump? jump}) readView({
  required List<Rect> pageLayouts,
  required List<double> pageHeights,
  required Rect view,
  required double documentHeight,
  required double lineBelowTop,
  required PdfTocJump? jumpedTo,
  required bool settled,
}) {
  final (:position, :jump) = readingPositionIn(
    pageLayouts: pageLayouts,
    pageHeights: pageHeights,
    view: view,
    documentHeight: documentHeight,
    lineBelowTop: lineBelowTop,
    jumpedTo: jumpedTo,
    settled: settled,
  );
  final progress = scrollProgressIn(view: view, documentHeight: documentHeight);
  return (
    update: (status) => status.copyWith(
          pageNumber: position?.page,
          readingPosition: position,
          jumpedTo: () => jump?.entry,
          scrollProgress: () => progress,
        ),
    jump: jump,
  );
}

/// The match after [current] of [count]: the first when none is chosen,
/// and after the last, the first again.
@visibleForTesting
int nextMatchIndex(int? current, int count) =>
    current == null ? 0 : (current + 1) % count;

/// The match before [current] of [count]: the last when none is chosen,
/// and before the first, the last again.
@visibleForTesting
int previousMatchIndex(int? current, int count) =>
    current == null ? count - 1 : (current - 1 + count) % count;

/// What the text menu can offer.
enum PdfMenuItem { askAbout, copy, selectAll }

/// The text menu pressed on [pressedPage] (null: off the pages), offering
/// only what does something visible there.
///
/// Where there is no text to select, it is a note alone: on any page when
/// none of the [pageCount] pages has text, and on [pressedPage] when it is
/// one of the [textlessPages], since each item would act only on other
/// pages' text, out of sight. The note tells how to read [pressedPage] when
/// it is one of the [paragraphPages]. A menu [overSelection] never says
/// there is no text: it acts on the selection, which a page counted
/// textless can hold (a stray page number on a scan). A document that
/// doesn't [copyAllowed] has no text to select either, and says so.
///
/// Otherwise: *Ask about this* over a selection when [canAskAbout], *Copy*
/// over a selection, and *Select all* unless everything is being selected.
/// Null with nothing to offer.
@visibleForTesting
({String? note, List<PdfMenuItem> items})? textMenuFor({
  required bool hasSelection,
  required bool overSelection,
  required bool canAskAbout,
  required bool selectingAll,
  required bool copyAllowed,
  required int? pressedPage,
  required Set<int> textlessPages,
  required int pageCount,
  required Set<int> paragraphPages,
}) {
  final String? noText;
  if (overSelection) {
    noText = null;
  } else if (pageCount > 0 && textlessPages.length >= pageCount) {
    noText = 'There is no text to select.';
  } else if (textlessPages.contains(pressedPage)) {
    noText = 'This page has no text to select.';
  } else {
    noText = null;
  }
  if (noText != null) {
    return (
      note: paragraphPages.contains(pressedPage)
          ? '$noText Tap a paragraph to read its scanned text.'
          : noText,
      items: const [],
    );
  }
  if (!copyAllowed) {
    return (note: "This PDF doesn't allow copying its text.", items: const []);
  }
  final items = [
    if (hasSelection && canAskAbout) PdfMenuItem.askAbout,
    if (hasSelection) PdfMenuItem.copy,
    if (!selectingAll) PdfMenuItem.selectAll,
  ];
  return items.isEmpty ? null : (note: null, items: items);
}

/// The text menu: the platform's toolbar with [note] first, as text
/// rather than a disabled button — the macOS toolbar draws a disabled
/// button as an enabled one — then [items].
class PdfTextMenu extends StatelessWidget {
  const PdfTextMenu({
    super.key,
    required this.anchors,
    required this.note,
    required this.items,
  });

  final TextSelectionToolbarAnchors anchors;
  final String? note;
  final List<ContextMenuButtonItem> items;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final note = this.note;
    return AdaptiveTextSelectionToolbar(
      anchors: anchors,
      children: [
        if (note != null)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: SoliplexSpacing.s2,
              vertical: SoliplexSpacing.s1,
            ),
            child: Text(
              note,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ...AdaptiveTextSelectionToolbar.getAdaptiveButtons(context, items),
      ],
    );
  }
}

/// Where a paging [key] goes from page [from] among the pages [shown] (null:
/// all [pageCount]): a page, and a height on it in points from its bottom
/// edge, null for its top. Page Down and Space go to the top of the
/// next page shown, Page Up and Shift+Space to the top of the previous one.
/// Past the last page shown it stays on that page and goes to its bottom
/// edge; before the first, to its top. Null for any other key.
@visibleForTesting
({int page, double? top})? pagingStep(
  LogicalKeyboardKey key, {
  required bool shiftPressed,
  required Set<int>? shown,
  required int pageCount,
  required int from,
}) {
  final forward = switch (key) {
    LogicalKeyboardKey.pageDown => true,
    LogicalKeyboardKey.pageUp => false,
    LogicalKeyboardKey.space => !shiftPressed,
    _ => null,
  };
  if (forward == null) return null;
  final next = nextShownPage(
    shown ?? {for (var page = 1; page <= pageCount; page++) page},
    from: from,
    forward: forward,
  );
  if (next != null) return (page: next, top: null);
  return (page: from, top: forward ? 0 : null);
}

/// The selected text of each page in [pageTexts], with a line break
/// between pages.
@visibleForTesting
String joinPageTexts(List<String> pageTexts) => pageTexts.join('\n');

/// Puts the texts [readPages] gives on the clipboard, joined by
/// [joinPageTexts]; whether it did. A failure is logged with [source] and
/// the page count, never the text. On the web the browser can refuse the
/// write.
@visibleForTesting
Future<bool> copyPageTexts(
  Future<List<String>> Function() readPages, {
  required String source,
}) async {
  int? pageCount;
  try {
    final pages = await readPages();
    pageCount = pages.length;
    await Clipboard.setData(ClipboardData(text: joinPageTexts(pages)));
    return true;
  } on Object catch (error, stackTrace) {
    _logger.warning(
      'Copying the PDF selection failed',
      stackTrace: stackTrace,
      attributes: {
        'source': source,
        if (pageCount != null) 'pages': pageCount,
        'failure': describeFailure(error),
      },
    );
    return false;
  }
}

/// Whether the view takes [key] from pdfrx as a select-all it must not
/// make: Cmd/Ctrl+A where the document forbids copying. pdfrx selects all
/// on it even with selection turned off, and paints none of it.
@visibleForTesting
bool takesSelectAll(
  LogicalKeyboardKey key, {
  required bool commandPressed,
  required bool copyAllowed,
}) =>
    !copyAllowed && commandPressed && key == LogicalKeyboardKey.keyA;

/// A selection handle's side, as pdfrx sizes it.
const _handleSize = 30.0;

/// Builds a selection handle for [anchor] in [state], as pdfrx's
/// [PdfTextSelectionParams.buildSelectionHandle] asks: raised, with a
/// shadow, except while dragged.
@visibleForTesting
Widget? selectionHandle(
  BuildContext context,
  PdfTextSelectionAnchor anchor,
  PdfViewerTextSelectionAnchorHandleState state,
) =>
    CustomPaint(
      size: const Size.square(_handleSize),
      painter: _SelectionHandlePainter(
        anchor.direction,
        anchor.type,
        raised: state != PdfViewerTextSelectionAnchorHandleState.dragging,
      ),
    );

/// Paints a selection handle in pdfrx's shape for its text [direction] and
/// end, opaque in [PaperHighlights.selection]'s blue with a white outline:
/// the blue shows on paper and on every fill, the outline on a selection
/// inverted inside a citation. A [raised] handle casts a shadow, as
/// pdfrx's do until dragged.
class _SelectionHandlePainter extends CustomPainter {
  const _SelectionHandlePainter(
    this.direction,
    this.end, {
    required this.raised,
  });

  final PdfTextDirection direction;
  final PdfTextSelectionAnchorType end;
  final bool raised;

  @override
  void paint(Canvas canvas, Size size) {
    const s = _handleSize;
    final corners = switch ((direction, end)) {
      (PdfTextDirection.ltr, PdfTextSelectionAnchorType.a) => const [
          Offset(s, 0),
          Offset(s, s),
          Offset(0, s),
        ],
      (PdfTextDirection.ltr, PdfTextSelectionAnchorType.b) => const [
          Offset.zero,
          Offset(s, 0),
          Offset(0, s),
        ],
      (
        PdfTextDirection.rtl || PdfTextDirection.vrtl,
        PdfTextSelectionAnchorType.a
      ) =>
        const [Offset(0, s), Offset(s, s), Offset.zero],
      (
        PdfTextDirection.rtl || PdfTextDirection.vrtl,
        PdfTextSelectionAnchorType.b
      ) =>
        const [Offset.zero, Offset(s, 0), Offset(s, s)],
      (PdfTextDirection.unknown, _) => const [
          Offset.zero,
          Offset(s, 0),
          Offset(s, s),
          Offset(0, s),
        ],
    };
    final shape = Path()..addPolygon(corners, true);
    if (raised) canvas.drawShadow(shape, Colors.black, 4, true);
    canvas
      ..drawPath(
        shape,
        Paint()..color = PaperHighlights.selection.withValues(alpha: 1),
      )
      ..drawPath(
        shape,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = _handleOutlineWidth
          ..color = Colors.white,
      );
  }

  @override
  bool shouldRepaint(_SelectionHandlePainter oldDelegate) =>
      oldDelegate.direction != direction ||
      oldDelegate.end != end ||
      oldDelegate.raised != raised;
}

/// The white edge round a selection handle.
const _handleOutlineWidth = 1.5;

/// [box] reaching left to where its line of text starts in [text]: back
/// from its leftmost character through the words before it, up to a line
/// break, a character on another row or to its right, or a gap between two
/// characters wider than the later one is tall, such as a column's gutter.
/// [box] itself when no character of [text] other than a space lies in it.
@visibleForTesting
PdfRect lineAround(PdfRect box, PdfPageText text) {
  final rects = text.charRects;
  bool isSpace(int i) => text.fullText[i] == ' ';
  int? first;
  for (var i = 0; i < rects.length; i++) {
    if (isSpace(i)) continue;
    final r = rects[i];
    final x = (r.left + r.right) / 2;
    final y = (r.top + r.bottom) / 2;
    if (x < box.left || x > box.right || y < box.bottom || y > box.top) {
      continue;
    }
    if (first == null || r.left < rects[first].left) first = i;
  }
  if (first == null) return box;
  var start = rects[first];
  for (var i = first - 1; i >= 0; i--) {
    if (text.fullText[i] == '\n') break;
    // pdfrx gives a run of spaces a box reaching into the gap after the
    // character before it, so the gap is measured between characters.
    if (isSpace(i)) continue;
    final r = rects[i];
    final sameRow = r.top > start.bottom && r.bottom < start.top;
    if (!sameRow || r.left > start.left) break;
    if (start.left - r.right > start.height) break;
    start = r;
  }
  return PdfRect(min(start.left, box.left), box.top, box.right, box.bottom);
}

/// The part of the selection between [ends] that lies on [pageNumber]. Null
/// on a page outside it.
///
/// A page between the two ends is selected whole, from [wholePageText],
/// which is asked only for such a page. Null while that text is not loaded.
@visibleForTesting
PdfPageTextRange? selectionOnPage(
  PdfTextSelectionRange ends,
  int pageNumber, {
  required PdfPageText? Function() wholePageText,
}) {
  final (first, last) = ends.start.text.pageNumber <= ends.end.text.pageNumber
      ? (ends.start, ends.end)
      : (ends.end, ends.start);
  if (first.text.pageNumber == last.text.pageNumber) {
    return first.text.pageNumber == pageNumber
        ? first.text.getRangeFromAB(first.index, last.index)
        : null;
  }
  if (first.text.pageNumber == pageNumber) {
    return PdfPageTextRange(
      pageText: first.text,
      start: first.index,
      end: first.text.charRects.length,
    );
  }
  if (last.text.pageNumber == pageNumber) {
    return PdfPageTextRange(pageText: last.text, start: 0, end: last.index + 1);
  }
  if (pageNumber < first.text.pageNumber || last.text.pageNumber < pageNumber) {
    return null;
  }
  final text = wholePageText();
  return text == null
      ? null
      : PdfPageTextRange(pageText: text, start: 0, end: text.fullText.length);
}
