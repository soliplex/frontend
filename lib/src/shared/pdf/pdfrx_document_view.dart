import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart'
    show BrowserContextMenu, HardwareKeyboard, LogicalKeyboardKey;
import 'package:pdfrx/pdfrx.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_design/soliplex_design.dart';

import '../markdown/launch_markdown_link.dart';
import '../no_browser_menu.dart';
import 'only_pages_layout.dart';
import 'paper_highlight_painter.dart';
import 'pdf_document_view.dart';
import 'pdf_runtime.dart' if (dart.library.js_interop) 'pdf_runtime_web.dart';
import 'pdf_toc.dart';
import 'textless_pages.dart';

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
  PdfPassage? _passage;
  List<PdfTextBlock>? _textBlocks;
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

  /// The page a paging key last went to, until the view gets there; the
  /// next press steps on from it, as pdfrx's own paging does.
  int? _pagedTo;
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
  /// another move cancelled, whose jump then never lands.
  void _onViewSettled() => _readPosition(settled: true);

  void _readPosition({required bool settled}) {
    if (!_viewer.isReady) return;
    final layout = _viewer.layout;
    final (:position, :jump) = readingPositionIn(
      pageLayouts: layout.pageLayouts,
      pageHeights: [for (final page in _viewer.document.pages) page.height],
      view: _viewer.visibleRect,
      documentHeight: layout.documentSize.height,
      jumpedTo: _jumpedTo,
      settled: settled,
    );
    _jumpedTo = jump;
    if (position != null) {
      _update((s) => s.copyWith(readingPosition: position));
    }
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
  Future<void> goToPage(int pageNumber) =>
      _viewer.goToPage(pageNumber: pageNumber);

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

  /// Steps the paging keys between the pages shown, where pdfrx's own
  /// paging would step through hidden ones one press at a time; null
  /// leaves the key, and a step with no page shown that way, to pdfrx.
  bool? _onKey(
    PdfViewerKeyHandlerParams params,
    LogicalKeyboardKey key,
    bool isRealKeyPress,
  ) {
    final only = _onlyPages;
    if (only == null || !_viewer.isReady) return null;
    final forward = switch (key) {
      LogicalKeyboardKey.pageDown => true,
      LogicalKeyboardKey.pageUp => false,
      LogicalKeyboardKey.space => !HardwareKeyboard.instance.isShiftPressed,
      _ => null,
    };
    final from = _pagedTo ?? _shownPage(_viewer.pageNumber);
    if (forward == null || from == null) return null;
    final page = nextShownPage(only, from: from, forward: forward);
    if (page == null) return null;
    _pagedTo = page;
    unawaited(
      _viewer
          .goToPage(
        pageNumber: page,
        duration: const Duration(milliseconds: 100),
      )
          .whenComplete(() {
        if (_pagedTo == page) _pagedTo = null;
      }),
    );
    return true;
  }

  @override
  Future<List<PdfTocEntry>> loadOutline() async {
    if (!_viewer.isReady) return const [];
    // Through useDocument, which keeps the document open while it reads.
    final outline = await _viewer.useDocument((d) => d.loadOutline());
    return tocEntriesFromOutline(outline ?? const []);
  }

  @override
  Future<void> goToEntry(PdfTocEntry entry) async {
    if (!await _reveal(entry.page) || !_viewer.isReady) return;
    final top = entry.top;
    final at = (
      page: entry.page,
      top: top ?? _viewer.document.pages[entry.page - 1].height,
    );
    // Recorded before the animation, whose frames would otherwise mark the
    // headings it passes, and at the document's end the last ones.
    final landing = (at: at, view: null);
    _jumpedTo = landing;
    _onViewChanged();
    var went = true;
    if (top == null) {
      await _viewer.goToPage(pageNumber: entry.page);
    } else {
      // XYZ with no left and no zoom keeps both, and puts [top] at the
      // view's top edge, as a reader's outline does.
      went = await _viewer
          .goToDest(PdfDest(entry.page, PdfDestCommand.xyz, [null, top, null]));
    }
    if (!mounted || _jumpedTo != landing) return;
    _jumpedTo = went ? (at: at, view: _viewer.visibleRect) : null;
    _onViewChanged();
  }

  @override
  Future<PdfSelectionResult?> takeSelection() async {
    final selection = _viewer.textSelectionDelegate;
    if (!selection.hasSelectedText) return null;
    if (!selection.isCopyAllowed) return const PdfSelectionCopyForbidden();
    final ranges = await selection.getSelectedTextRanges();
    if (ranges.isEmpty) return null;
    final text = ranges
        .map((range) => range.text)
        .join(' ')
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
    _viewer.invalidate();
    if (!reveal) return;
    // Pages shown or hidden a moment ago are laid out in the coming frame,
    // landing where they keep the reader's place; the passage goes after.
    if (_place.pending != null) {
      await SchedulerBinding.instance.endOfFrame;
      if (!mounted || !identical(_passage, passage)) return;
    }
    final focus = _passageFocus();
    if (focus == null) return;
    // Zooms to fit the passage, as opening a citation should.
    await _viewer.goToRectInsidePage(
      pageNumber: focus.page,
      rect: focus.rect,
      anchor: PdfPageAnchor.center,
    );
  }

  /// Where the passage is: its first page's anchor, or that page's context
  /// when the anchor is elsewhere; null with no passage or no boxes.
  ({int page, PdfRect rect})? _passageFocus() {
    final passage = _passage;
    final page = passage?.firstPage;
    if (passage == null || page == null) return null;
    final onPage = [
      ...passage.anchor.where((box) => box.page == page),
      if (!passage.anchor.any((box) => box.page == page))
        ...passage.context.where((box) => box.page == page),
    ].map(_pdfRect);
    return (page: page, rect: onPage.reduce((a, b) => a.merge(b)));
  }

  /// Where to land once [shown] are the pages shown: the page in view, at
  /// the same point, if it still shows; else the nearest that does. Null
  /// before the document has laid out, or when no page shows.
  PdfPlace? _placeOnceShown(Set<int>? shown) {
    if (!_viewer.isReady) return null;
    return placeOnceShown(
      pageLayouts: _viewer.layout.pageLayouts,
      view: _viewer.visibleRect,
      shownAfter: shown,
    );
  }

  /// The page that shows where pdfrx's current [page] lies. pdfrx can name a
  /// hidden page: the target of a jump to one (End goes to the last page),
  /// or, with three or more pages fully in view, one picked by scroll
  /// position over every page.
  int? _shownPage(int? page) {
    if (page == null || !_viewer.isReady) return page;
    return pageShownFor(_viewer.layout.pageLayouts, page) ?? page;
  }

  /// The page shown under [local], a point in the viewer; null between
  /// pages and off them.
  int? _pageShownAt(Offset local) {
    if (!_viewer.isReady) return null;
    return pageShownAt(
      _viewer.layout.pageLayouts,
      _viewer.localToDocument(local),
    );
  }

  /// A box as pdfrx's rect, its edges ordered whichever way they came.
  static PdfRect _pdfRect(PdfPassageBox box) => PdfRect(
        box.left < box.right ? box.left : box.right,
        box.top > box.bottom ? box.top : box.bottom,
        box.left < box.right ? box.right : box.left,
        box.top > box.bottom ? box.bottom : box.top,
      );

  void _paintPassage(Canvas canvas, Rect pageRect, PdfPage page) {
    final passage = _passage;
    if (passage == null) return;
    Iterable<Rect> onPage(List<PdfPassageBox> boxes) =>
        boxes.where((box) => box.page == page.pageNumber).map(
              (box) => _pdfRect(box)
                  .toRectInDocument(page: page, pageRect: pageRect),
            );
    paintPaperPassage(
      canvas,
      context: onPage(passage.context),
      anchor: onPage(passage.anchor),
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
      _textBlocks = blocks;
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
    // Taken as the pages are laid out again, in this frame; dropped after
    // it if they weren't, so a later relayout doesn't use it.
    SchedulerBinding.instance
        .addPostFrameCallback((_) => _place.pending = null);
    setState(() => _onlyPages = shown);
    _update((s) => s.copyWith(onlyPages: () => shown));
  }

  /// The blocks to show on [page]: only where the page has no text of its
  /// own, since anywhere else the text can be selected as it is.
  Iterable<PdfTextBlock> _blocksOn(PdfPage page) {
    final blocks = _textBlocks;
    if (blocks == null ||
        !_status.value.textlessPages.contains(page.pageNumber)) {
      return const [];
    }
    return blocks.where((block) => block.box.page == page.pageNumber);
  }

  /// Frames every block on [page] when framed, and fills the chosen one.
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
      blocks: _framed
          ? blocks.where((b) => b.box.page == page.pageNumber).map(place)
          : const [],
      selected: onPage ? place(selected) : null,
    );
  }

  /// A tap target over each block, in the page's own coordinates; the
  /// viewer still pans and zooms over them.
  List<Widget> _textBlockTargets(
    BuildContext context,
    Rect pageRect,
    PdfPage page,
  ) {
    final onTap = widget.request.onTextBlockTap;
    if (onTap == null) return const [];
    return [
      for (final block in _blocksOn(page))
        Positioned.fromRect(
          rect: _pdfRect(block.box)
              .toRect(page: page, scaledPageSize: pageRect.size),
          child: Semantics(
            button: true,
            label: block.text,
            // The hand says the frame opens something, as a link would. It
            // wraps the region, as pdfrx's own link overlay does: the region
            // puts its child behind an IgnorePointer, where no hover reaches.
            // Translucent and not opaque, so pans and selection still pass.
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              hitTestBehavior: HitTestBehavior.translucent,
              opaque: false,
              child: PdfOverlayInteractionRegion(
                onTap: (_) {
                  onTap(block);
                  return true;
                },
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
    ];
  }

  void _paintMatches(Canvas canvas, Rect pageRect, PdfPage page) {
    final range = _searcher.getMatchesRangeForPage(page.pageNumber);
    if (range == null) return;
    final others = <Rect>[];
    final active = <Rect>[];
    for (var i = range.start; i < range.end; i++) {
      final rects = _searcher.matches[i].enumerateFragmentBoundingRects().map(
            (fragment) => fragment.bounds
                .toRectInDocument(page: page, pageRect: pageRect),
          );
      (i == _searcher.currentIndex ? active : others).addAll(rects);
    }
    paintPaperMatches(canvas, others: others, active: active);
  }

  void _onViewerReady(PdfDocument document, PdfViewerController viewer) {
    _update(
      (s) => s.copyWith(
        pageCount: document.pages.length,
        pageNumber: _shownPage(viewer.pageNumber),
      ),
    );
    _onViewChanged();
    if (_reportedReady) return;
    _reportedReady = true;
    widget.request.onReady(this);
    unawaited(
      findTextlessPages(
        document,
        source: widget.request.sourceName,
        stopped: () => !mounted,
        report: _onTextlessPages,
      ),
    );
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

  void _onLinkTap(PdfLink link) {
    final url = link.url;
    if (url != null) {
      unawaited(launchMarkdownLink(url.toString()));
    } else if (link.dest != null) {
      unawaited(_viewer.goToDest(link.dest));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final request = widget.request;
    final onAskAbout = request.onAskAbout;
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
      onPageChanged: (page) =>
          _update((s) => s.copyWith(pageNumber: _shownPage(page))),
      // The passage first, so a search match shows on top of it.
      pagePaintCallbacks: [_paintPassage, _paintTextBlocks, _paintMatches],
      pageOverlaysBuilder: _textBlockTargets,
      textSelectionParams: PdfTextSelectionParams(
        onTextSelectionChange: (selection) => _update(
          (s) => s.copyWith(hasSelection: selection.hasSelectedText),
        ),
      ),
      buildContextMenu: (context, params) {
        final selection = params.textSelectionDelegate;
        final status = _status.value;
        final menu = textMenuFor(
          [
            if (onAskAbout != null && selection.hasSelectedText)
              ContextMenuButtonItem(
                label: 'Ask about this',
                onPressed: () {
                  params.dismissContextMenu();
                  onAskAbout();
                },
              ),
            // The items pdfrx's own menu offers.
            if (params.isTextSelectionEnabled &&
                selection.isCopyAllowed &&
                selection.hasSelectedText)
              ContextMenuButtonItem(
                onPressed: () => selection.copyTextSelection(),
                type: ContextMenuButtonType.copy,
              ),
            if (params.isTextSelectionEnabled && !selection.isSelectingAllText)
              ContextMenuButtonItem(
                onPressed: () => selection.selectAllText(),
                type: ContextMenuButtonType.selectAll,
              ),
          ],
          pressedPage: _pageShownAt(params.anchorA),
          textlessPages: status.textlessPages,
          pageCount: status.pageCount ?? 0,
        );
        if (menu.note == null && menu.items.isEmpty) return null;
        return Align(
          alignment: Alignment.topLeft,
          child: PdfTextMenu(
            anchors: TextSelectionToolbarAnchors(
              primaryAnchor: params.anchorA,
              secondaryAnchor: params.anchorB,
            ),
            note: menu.note,
            items: menu.items,
          ),
        );
      },
      errorBannerBuilder: (context, error, stackTrace, _) =>
          _onLoadError(error, stackTrace),
      linkHandlerParams: PdfLinkHandlerParams(onLinkTap: _onLinkTap),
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

    // Selection is painted on paper, not on the app's surfaces, so it takes
    // the paper token rather than the theme's selection colour.
    return Theme(
      data: theme.copyWith(
        textSelectionTheme: theme.textSelectionTheme.copyWith(
          selectionColor: PaperHighlights.selection,
        ),
      ),
      // On the web the browser's own menu would open over the view's.
      child: kIsWeb
          ? NoBrowserMenu(setBrowserMenu: _setBrowserMenu, child: viewer)
          : viewer,
    );
  }

  /// A failure reaches the global handler, which logs it: the platform
  /// call carries no input.
  static void _setBrowserMenu(bool enabled) => unawaited(
        enabled
            ? BrowserContextMenu.enableContextMenu()
            : BrowserContextMenu.disableContextMenu(),
      );
}

/// [nodes] as table of contents entries. A node that leads nowhere — no
/// destination, or no title — is left out, its children taking its place.
@visibleForTesting
List<PdfTocEntry> tocEntriesFromOutline(List<PdfOutlineNode> nodes) => [
      for (final node in nodes)
        ...switch ((node.dest, node.title.trim())) {
          (final dest?, final title) when title.isNotEmpty => [
              PdfTocEntry(
                title: title,
                page: dest.pageNumber,
                top: _destTop(dest),
                children: tocEntriesFromOutline(node.children),
              ),
            ],
          _ => tocEntriesFromOutline(node.children),
        },
    ];

/// The height on its page [dest] points at, where its command names one.
double? _destTop(PdfDest dest) {
  final params = dest.params;
  return switch (dest.command) {
    PdfDestCommand.xyz when params != null && params.length >= 2 => params[1],
    PdfDestCommand.fitH ||
    PdfDestCommand.fitBH when params != null && params.isNotEmpty =>
      params[0],
    _ => null,
  };
}

/// How close, in layout units, the view must come to the document's start
/// or end to be there.
const _documentEdgeWithin = 1.0;

/// A jump to a heading: where it put the reader, and the view it left; null
/// while it is still landing.
typedef PdfTocJump = ({PdfReadingPosition at, Rect? view});

/// Where the reader is, seen through [view] of a document [documentHeight]
/// tall, laid out as [pageLayouts], each page [pageHeights] points tall: see
/// [PdfViewStatus.readingPosition]; and the jump to keep for the next view.
///
/// While [jumpedTo] is still landing, or [view] is still the one it left, the
/// reader is where they jumped: near the document's end the view stops short
/// of putting a heading at its top, and several jumps leave the same view. A
/// jump the view has [settled] before it landed was cancelled. Once the view
/// moves, the jump is dropped and the view's edge is read on the first page
/// shown that reaches below it, at that page's top when the edge falls in
/// the gap above it. The position is null when no page shows.
@visibleForTesting
({PdfReadingPosition? position, PdfTocJump? jump}) readingPositionIn({
  required List<Rect> pageLayouts,
  required List<double> pageHeights,
  required Rect view,
  required double documentHeight,
  required PdfTocJump? jumpedTo,
  required bool settled,
}) {
  final landing = jumpedTo?.view == null && !settled;
  if (jumpedTo != null && (landing || jumpedTo.view == view)) {
    return (position: jumpedTo.at, jump: jumpedTo);
  }
  final atEnd = view.top > _documentEdgeWithin &&
      view.bottom >= documentHeight - _documentEdgeWithin;
  final edge = atEnd ? view.bottom : view.top;
  PdfReadingPosition? last;
  for (var i = 0; i < pageLayouts.length; i++) {
    final rect = pageLayouts[i];
    if (rect.height <= 0) continue;
    final height = pageHeights[i];
    final down = ((edge - rect.top) / rect.height).clamp(0.0, 1.0);
    final position = (page: i + 1, top: height - down * height);
    if (rect.bottom > edge) return (position: position, jump: null);
    last = position;
  }
  return (position: last, jump: null);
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

/// The text menu for [items], pressed on [pressedPage] (null: off the
/// pages), with a note in place of *Select all* when there is no text to
/// select there: on any page when none of the [pageCount] pages has text,
/// and on [pressedPage] when it has none, since *Select all* would then
/// select only other pages' text, out of sight. [textlessPages] are the
/// pages found with no text.
@visibleForTesting
({String? note, List<ContextMenuButtonItem> items}) textMenuFor(
  List<ContextMenuButtonItem> items, {
  required int? pressedPage,
  required Set<int> textlessPages,
  required int pageCount,
}) {
  final note = pageCount > 0 && textlessPages.length >= pageCount
      ? 'There is no text to select'
      : pressedPage != null && textlessPages.contains(pressedPage)
          ? 'This page has no text to select'
          : null;
  if (note == null) return (note: null, items: items);
  return (
    note: note,
    items: [
      for (final item in items)
        if (item.type != ContextMenuButtonType.selectAll) item,
    ],
  );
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
