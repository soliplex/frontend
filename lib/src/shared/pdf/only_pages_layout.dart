import 'dart:async';

import 'package:flutter/foundation.dart' show immutable, setEquals;
import 'package:flutter/widgets.dart' show EdgeInsets, Offset, Rect, Size;
import 'package:pdfrx/pdfrx.dart';

/// Lays out only [pages] of a document, end to end as pdfrx's default
/// layout would lay out those pages alone, and hides the rest.
///
/// A hidden page keeps its place in the document, with no height, at the top
/// of the next page shown (or the bottom of the last): pdfrx paints and hits
/// nothing there, and a jump to it lands beside its neighbours. Pages keep
/// their numbers, so whatever is placed on a page by number still lands on
/// it.
@immutable
class OnlyPagesLayout extends PdfPageLayoutStrategy {
  const OnlyPagesLayout(this.pages);

  /// The 1-based numbers of the pages to show.
  final Set<int> pages;

  static const _sequential = SequentialPagesLayout();

  @override
  PdfPageLayout resolve(PdfPageLayoutContext context) {
    final all = context.pages;
    final shown = [
      for (var i = 0; i < all.length; i++)
        if (pages.contains(i + 1)) i,
    ];
    if (shown.isEmpty) return _sequential.resolve(context);

    final inner = _sequential.resolve(
      PdfPageLayoutContext(
        pages: [for (final i in shown) all[i]],
        viewport: context.viewport,
        boundaryMargin: context.boundaryMargin,
        paged: context.paged,
      ),
    );

    final rects = List<Rect?>.filled(all.length, null);
    for (var k = 0; k < shown.length; k++) {
      rects[shown[k]] = inner.pageLayouts[k];
    }
    // Each hidden page sits, flat, where the next shown page starts; past
    // the last shown page, where that one ends.
    Rect? next;
    for (var i = all.length - 1; i >= 0; i--) {
      final rect = rects[i];
      if (rect != null) {
        next = rect;
        continue;
      }
      final anchor = next;
      rects[i] = anchor != null
          ? Rect.fromLTWH(anchor.left, anchor.top, anchor.width, 0)
          : _after(inner.pageLayouts.last);
    }

    return PdfPageLayout(
      pageLayouts: [for (final rect in rects) rect!],
      documentSize: inner.documentSize,
      margin: inner.margin,
      fitMode: inner.fitMode,
      primaryAxis: inner.primaryAxis,
    );
  }

  static Rect _after(Rect last) =>
      Rect.fromLTWH(last.left, last.bottom, last.width, 0);

  @override
  bool operator ==(Object other) =>
      other is OnlyPagesLayout && setEquals(other.pages, pages);

  @override
  int get hashCode => Object.hashAllUnordered(pages);
}

/// Where the view should land once the pages shown change: a [page], and
/// the point of it to put at the view's top left, as a fraction of its
/// width and height.
typedef PdfPlace = ({int page, Offset fraction});

/// Where to land after the next change of pages shown; set just before
/// it, taken by the delegate as it lands there.
class PdfPlaceAfterRelayout {
  PdfPlace? pending;
}

/// pdfrx's default sizing, except where the pages shown change: there the
/// default keeps its place by the page in view as a fraction of its height,
/// which a hidden page — of no height — can't give: hiding the page in view
/// lands at the top of the next page shown, or the bottom of the last; and a
/// hidden page in view, with no neighbour under the view's top left, divides
/// by its zero height and sends the view out of the document. Instead the
/// view goes to [place]'s pending place, at the zoom it was at, raised to
/// the new minimum if below it.
///
/// When the view alone changes size, a page that fit the view's width fits
/// the new width, as [zoomKeepingWidthFit] says; the default would keep its
/// size, clipping it in a narrower view. Any other zoom is the default's.
/// The width fit is pdfrx's cover scale, the zoom it opens at: the larger
/// of the width and height fits, the width's for any document taller, for
/// its width, than the view.
@immutable
class KeepPlaceSizeDelegateProvider extends PdfViewerSizeDelegateProvider {
  const KeepPlaceSizeDelegateProvider(this.place);

  final PdfPlaceAfterRelayout place;

  static const _default = PdfViewerSizeDelegateProviderLegacy();

  @override
  PdfViewerSizeDelegate create() =>
      _KeepPlaceSizeDelegate(_default.create(), place);

  @override
  bool operator ==(Object other) =>
      other is KeepPlaceSizeDelegateProvider && identical(other.place, place);

  @override
  int get hashCode => identityHashCode(place);
}

class _KeepPlaceSizeDelegate implements PdfViewerSizeDelegate {
  _KeepPlaceSizeDelegate(this._inner, this._place);

  final PdfViewerSizeDelegate _inner;
  final PdfPlaceAfterRelayout _place;
  PdfViewerController? _controller;

  @override
  void init(PdfViewerController controller) {
    _controller = controller;
    _inner.init(controller);
  }

  @override
  void dispose() {
    _controller = null;
    _inner.dispose();
  }

  @override
  PdfViewerLayoutMetrics calculateMetrics({
    required Size viewSize,
    required PdfPageLayout? layout,
    required int? pageNumber,
    required double pageMargin,
    required EdgeInsets? boundaryMargin,
  }) =>
      _inner.calculateMetrics(
        viewSize: viewSize,
        layout: layout,
        pageNumber: _shownPage(layout, pageNumber),
        pageMargin: pageMargin,
        boundaryMargin: boundaryMargin,
      );

  /// The zoom limits are measured on [pageNumber], the page that was in
  /// view; a hidden one has no height to measure, so the page the view
  /// is about to land on — or the one it lies on — stands in for it.
  int? _shownPage(PdfPageLayout? layout, int? pageNumber) {
    if (layout == null || pageNumber == null) return pageNumber;
    final rects = layout.pageLayouts;
    bool inDocument(int page) => page >= 1 && page <= rects.length;
    if (!inDocument(pageNumber)) return pageNumber;
    final shown = pageShownFor(rects, pageNumber);
    if (shown == pageNumber) return pageNumber;
    final landing = _place.pending?.page;
    if (landing != null &&
        inDocument(landing) &&
        pageShownFor(rects, landing) == landing) {
      return landing;
    }
    return shown ?? pageNumber;
  }

  @override
  double get onePassRenderingScaleThreshold =>
      _inner.onePassRenderingScaleThreshold;

  @override
  void onLayoutInitialized({
    required PdfViewerLayoutSnapshot state,
    required int initialPageNumber,
    required double coverScale,
    required double? alternativeFitScale,
    required PdfPageLayout layout,
    required PdfDocument document,
  }) =>
      _inner.onLayoutInitialized(
        state: state,
        initialPageNumber: initialPageNumber,
        coverScale: coverScale,
        alternativeFitScale: alternativeFitScale,
        layout: layout,
        document: document,
      );

  @override
  void onLayoutUpdate({
    required PdfViewerLayoutSnapshot oldState,
    required PdfViewerLayoutSnapshot newState,
    required double currentZoom,
    required Rect oldVisibleRect,
    required int? anchorPageNumber,
    required bool isLayoutChanged,
    required bool isViewSizeChanged,
  }) {
    final controller = _controller;
    if (isViewSizeChanged && !isLayoutChanged && controller != null) {
      final widthFit = zoomKeepingWidthFit(
        currentZoom: currentZoom,
        oldWidthFit: oldState.coverScale,
        newWidthFit: newState.coverScale,
      );
      if (widthFit != null) {
        unawaited(
          controller.goToPosition(
            documentOffset: oldVisibleRect.topLeft,
            zoom: widthFit,
          ),
        );
        return;
      }
    }
    final place = _place.pending;
    final layout = newState.layout;
    if (place == null ||
        !isLayoutChanged ||
        isViewSizeChanged ||
        layout == null ||
        controller == null ||
        place.page < 1 ||
        place.page > layout.pageLayouts.length) {
      _inner.onLayoutUpdate(
        oldState: oldState,
        newState: newState,
        currentZoom: currentZoom,
        oldVisibleRect: oldVisibleRect,
        anchorPageNumber: anchorPageNumber,
        isLayoutChanged: isLayoutChanged,
        isViewSizeChanged: isViewSizeChanged,
      );
      return;
    }
    _place.pending = null;
    final rect = layout.pageLayouts[place.page - 1];
    final zoom =
        currentZoom < newState.minScale ? newState.minScale : currentZoom;
    unawaited(
      controller.goToPosition(
        documentOffset: Offset(
          rect.left + place.fraction.dx * rect.width,
          rect.top + place.fraction.dy * rect.height,
        ),
        zoom: zoom,
      ),
    );
  }
}

/// The zoom that fits the view's new width, [newWidthFit], when
/// [currentZoom] fit the old one, [oldWidthFit]; null for any other zoom,
/// which pdfrx's default handles, and when the width fit is unchanged, which needs
/// no zoom. pdfrx doesn't say whether the reader chose a zoom,
/// so fitting the width stands for not having chosen one; the two differ
/// only at exactly the width fit. The zoom the view reports is read back
/// off its matrix, so it fits within a rounding error.
double? zoomKeepingWidthFit({
  required double currentZoom,
  required double oldWidthFit,
  required double newWidthFit,
}) {
  const tolerance = 1e-6;
  final fitsWidth =
      (currentZoom - oldWidthFit).abs() <= oldWidthFit * tolerance;
  return fitsWidth && newWidthFit != oldWidthFit ? newWidthFit : null;
}

/// The page that shows where [page], 1-based, lies in [pageLayouts]: the
/// page itself, or for a hidden one the page [OnlyPagesLayout] lays it flat
/// on — the next page shown, or the last when none follows. Null when no
/// page shows.
int? pageShownFor(List<Rect> pageLayouts, int page) {
  bool shows(int page) =>
      pageLayouts[page - 1].width > 0 && pageLayouts[page - 1].height > 0;
  for (var next = page; next <= pageLayouts.length; next++) {
    if (shows(next)) return next;
  }
  for (var previous = page - 1; previous >= 1; previous--) {
    if (shows(previous)) return previous;
  }
  return null;
}

/// The page shown under [point], 1-based, in [pageLayouts]; null between
/// pages and off them.
int? pageShownAt(List<Rect> pageLayouts, Offset point) {
  for (var page = 1; page <= pageLayouts.length; page++) {
    final rect = pageLayouts[page - 1];
    if (!rect.isEmpty && rect.contains(point)) {
      return page;
    }
  }
  return null;
}

/// The page being read through [view], 1-based, in [pageLayouts]: the page
/// shown with the largest share of its own height in view, the first on a
/// tie, so a sliver of a page above doesn't outweigh the page below it, and
/// of several pages fully in view the first is read. With no page shown in
/// view, the first shown below the view's top, or the last shown when none
/// is. Null when no page shows.
int? pageBeingRead(List<Rect> pageLayouts, Rect view) {
  int? read;
  var readShare = 0.0;
  int? below;
  int? last;
  for (var page = 1; page <= pageLayouts.length; page++) {
    final rect = pageLayouts[page - 1];
    if (rect.isEmpty) continue;
    last = page;
    if (rect.bottom > view.top) below ??= page;
    final share = rect.intersect(view).height / rect.height;
    if (share > readShare) {
      read = page;
      readShare = share;
    }
  }
  return read ?? below ?? last;
}

/// The page of [shown] nearest past [from] going [forward], or back; null
/// when none lies that way.
int? nextShownPage(Set<int> shown, {required int from, required bool forward}) {
  int? next;
  for (final page in shown) {
    final past = forward ? page > from : page < from;
    if (past && (next == null || (page - from).abs() < (next - from).abs())) {
      next = page;
    }
  }
  return next;
}

/// Where to land once [shownAfter] are the pages shown (null: every page),
/// with [view] over [pageLayouts]: see [placeAfter], placing by
/// [pageBeingRead]. Null when no page shows.
PdfPlace? placeOnceShown({
  required List<Rect> pageLayouts,
  required Rect view,
  required Set<int>? shownAfter,
}) {
  final shown = pageBeingRead(pageLayouts, view);
  if (shown == null) return null;
  final rect = pageLayouts[shown - 1];
  return placeAfter(
    page: shown,
    fraction: Offset(
      (view.left - rect.left) / rect.width,
      (view.top - rect.top) / rect.height,
    ),
    shownAfter: shownAfter,
  );
}

/// Where to land once [shownAfter] are the pages shown (null: every page),
/// with [page] in view and [fraction] of it at the view's top left: the same
/// point if that page still shows, else the top of the nearest page that
/// does — the earlier one on a tie.
PdfPlace placeAfter({
  required int page,
  required Offset fraction,
  required Set<int>? shownAfter,
}) {
  if (shownAfter == null || shownAfter.isEmpty || shownAfter.contains(page)) {
    return (page: page, fraction: fraction);
  }
  var nearest = shownAfter.first;
  for (final candidate in shownAfter) {
    final distance = (candidate - page).abs();
    final best = (nearest - page).abs();
    if (distance < best || (distance == best && candidate < nearest)) {
      nearest = candidate;
    }
  }
  return (page: nearest, fraction: Offset(fraction.dx, 0));
}
