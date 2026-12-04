import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:soliplex_frontend/src/shared/pdf/only_pages_layout.dart';

/// A page with a size and nothing else: all a layout reads.
class _Page implements PdfPage {
  _Page(this.width, this.height);

  @override
  final double width;

  @override
  final double height;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final pages = [
    _Page(600, 800),
    _Page(600, 700),
    _Page(600, 900),
    _Page(600, 500),
    _Page(600, 600),
  ];
  const viewport = Size(800, 1000);

  PdfPageLayout resolve(PdfPageLayoutStrategy strategy, List<PdfPage> of) =>
      strategy.resolve(PdfPageLayoutContext(pages: of, viewport: viewport));

  test('lays out the pages shown as the default layout lays them out alone',
      () {
    final only = resolve(const OnlyPagesLayout({2, 4}), pages);
    final alone = resolve(const SequentialPagesLayout(), [pages[1], pages[3]]);

    expect(only.pageLayouts, hasLength(5));
    expect(only.pageLayouts[1], alone.pageLayouts[0]);
    expect(only.pageLayouts[3], alone.pageLayouts[1]);
    expect(only.documentSize, alone.documentSize);
    expect(only.margin, alone.margin);
  });

  test('flattens each hidden page where the next shown page starts', () {
    final only = resolve(const OnlyPagesLayout({2, 4}), pages);
    final second = only.pageLayouts[1];
    final fourth = only.pageLayouts[3];

    expect(only.pageLayouts[0].height, 0);
    expect(only.pageLayouts[0].top, second.top);
    expect(only.pageLayouts[2].height, 0);
    expect(only.pageLayouts[2].top, fourth.top);
  });

  test('flattens the hidden pages past the last shown one at its end', () {
    final only = resolve(const OnlyPagesLayout({2, 4}), pages);

    expect(only.pageLayouts[4].height, 0);
    expect(only.pageLayouts[4].top, only.pageLayouts[3].bottom);
  });

  test('shows every page when none of those named exists', () {
    final only = resolve(const OnlyPagesLayout({9}), pages);
    final all = resolve(const SequentialPagesLayout(), pages);

    expect(only.pageLayouts, all.pageLayouts);
  });

  test('compares by the pages it shows', () {
    expect(const OnlyPagesLayout({1, 3}), const OnlyPagesLayout({3, 1}));
    expect(
      const OnlyPagesLayout({1, 3}).hashCode,
      const OnlyPagesLayout({3, 1}).hashCode,
    );
    expect(const OnlyPagesLayout({1, 3}), isNot(const OnlyPagesLayout({1})));
  });

  group('zoomKeepingWidthFit', () {
    // Width fits for one document in a view 900 and 620 px wide.
    const wide = 900 / 612;
    const narrow = 620 / 612;

    test('fits a narrower width when the page fit the width before', () {
      expect(
        zoomKeepingWidthFit(
          currentZoom: wide,
          oldWidthFit: wide,
          newWidthFit: narrow,
        ),
        narrow,
      );
    });

    test('fits a wider width when the page fit the width before', () {
      expect(
        zoomKeepingWidthFit(
          currentZoom: narrow,
          oldWidthFit: narrow,
          newWidthFit: wide,
        ),
        wide,
      );
    });

    test('narrowing and widening again returns to the starting zoom', () {
      final narrowed = zoomKeepingWidthFit(
        currentZoom: wide,
        oldWidthFit: wide,
        newWidthFit: narrow,
      )!;
      // The view reports its zoom back off its matrix, a rounding error
      // away from the zoom it was given.
      final reported = narrowed * (1 + 1e-9);
      expect(
        zoomKeepingWidthFit(
          currentZoom: reported,
          oldWidthFit: narrow,
          newWidthFit: wide,
        ),
        wide,
      );
    });

    test('leaves the zoom alone when only the height changed', () {
      expect(
        zoomKeepingWidthFit(
          currentZoom: wide,
          oldWidthFit: wide,
          newWidthFit: wide,
        ),
        isNull,
      );
    });

    test('leaves a zoom above the width fit alone', () {
      expect(
        zoomKeepingWidthFit(
          currentZoom: wide * 1.5,
          oldWidthFit: wide,
          newWidthFit: narrow,
        ),
        isNull,
      );
    });

    test('leaves a zoom below the width fit alone, as fit whole page is', () {
      expect(
        zoomKeepingWidthFit(
          currentZoom: wide * 0.6,
          oldWidthFit: wide,
          newWidthFit: narrow,
        ),
        isNull,
      );
    });
  });

  group('placeAfter', () {
    const fraction = Offset(0.25, 0.5);

    test('keeps the place on a page that still shows', () {
      expect(
        placeAfter(page: 3, fraction: fraction, shownAfter: {2, 3}),
        (page: 3, fraction: fraction),
      );
      expect(
        placeAfter(page: 3, fraction: fraction, shownAfter: null),
        (page: 3, fraction: fraction),
      );
    });

    test('goes to the top of the nearest page shown, the earlier on a tie', () {
      expect(
        placeAfter(page: 1, fraction: fraction, shownAfter: {4, 9}),
        (page: 4, fraction: const Offset(0.25, 0)),
      );
      expect(
        placeAfter(page: 6, fraction: fraction, shownAfter: {8, 4}),
        (page: 4, fraction: const Offset(0.25, 0)),
      );
      expect(
        placeAfter(page: 7, fraction: fraction, shownAfter: {2, 8}),
        (page: 8, fraction: const Offset(0.25, 0)),
      );
    });
  });

  group('pageShownFor', () {
    final layouts = resolve(const OnlyPagesLayout({2, 4}), pages).pageLayouts;

    test('is the page itself when it shows', () {
      expect(pageShownFor(layouts, 2), 2);
      expect(pageShownFor(layouts, 4), 4);
    });

    test('is the page a hidden one lies flat on', () {
      expect(pageShownFor(layouts, 1), 2);
      expect(pageShownFor(layouts, 3), 4);
      expect(pageShownFor(layouts, 5), 4, reason: 'past the last shown');
    });

    test('is the page itself when every page shows', () {
      final all = resolve(const SequentialPagesLayout(), pages).pageLayouts;
      expect(pageShownFor(all, 5), 5);
    });
  });

  group('placeOnceShown', () {
    final layouts = resolve(const OnlyPagesLayout({2, 4}), pages).pageLayouts;
    final second = layouts[1];
    final fourth = layouts[3];

    /// The view, its top left at [fraction] of [page].
    Rect viewAt(Rect page, Offset fraction) => Rect.fromLTWH(
          page.left + fraction.dx * page.width,
          page.top + fraction.dy * page.height,
          400,
          300,
        );

    test('places by the page in view', () {
      expect(
        placeOnceShown(
          pageLayouts: layouts,
          view: viewAt(fourth, const Offset(0.25, 0.5)),
          shownAfter: null,
        ),
        (page: 4, fraction: const Offset(0.25, 0.5)),
      );
    });

    test('places by the page with more of its height in view than the next',
        () {
      // pdfrx's own current page can be one further down, or a hidden one
      // picked by scroll position over every page.
      final view = Rect.fromLTWH(
        second.left,
        second.top + 0.6 * second.height,
        400,
        400,
      );
      expect(view.overlaps(fourth), isTrue, reason: 'page 4 partly in view');

      expect(
        placeOnceShown(pageLayouts: layouts, view: view, shownAfter: null),
        (page: 2, fraction: const Offset(0, 0.6)),
      );
    });

    test('places by the next page shown when the top is in a gap', () {
      final gapTop = (second.bottom + fourth.top) / 2;
      final place = placeOnceShown(
        pageLayouts: layouts,
        view: Rect.fromLTWH(fourth.left, gapTop, 400, 300),
        shownAfter: null,
      );

      expect(place?.page, 4);
      expect(place!.fraction.dy, lessThan(0));
    });

    test('places by the last page shown when the top is past it', () {
      expect(
        placeOnceShown(
          pageLayouts: layouts,
          view: viewAt(fourth, const Offset(0, 1.5)),
          shownAfter: null,
        )?.page,
        4,
      );
    });

    test('places by the page read, not a sliver of the one above it', () {
      final all = resolve(const SequentialPagesLayout(), pages).pageLayouts;
      final view = Rect.fromLTWH(all[3].left, all[2].bottom - 1, 400, 300);

      final place = placeOnceShown(
        pageLayouts: all,
        view: view,
        shownAfter: {2, 4},
      );

      expect(place?.page, 4);
      expect(place!.fraction.dy, (view.top - all[3].top) / all[3].height);
    });

    test('goes to the nearest page shown when the page read is hidden', () {
      final all = resolve(const SequentialPagesLayout(), pages).pageLayouts;

      expect(
        placeOnceShown(
          pageLayouts: all,
          view: viewAt(all[2], const Offset(0.25, 0.5)),
          shownAfter: {1, 4},
        ),
        (page: 4, fraction: const Offset(0.25, 0)),
      );
    });
  });

  group('pageBeingRead', () {
    final all = resolve(const SequentialPagesLayout(), pages).pageLayouts;

    test('is the page with the most of its height in view', () {
      // A sliver of page 3 above most of page 4.
      final view = Rect.fromLTWH(all[3].left, all[2].bottom - 1, 400, 300);
      expect(pageBeingRead(all, view), 4);
    });

    test('is the first of the pages fully in view', () {
      final view = Rect.fromLTRB(
        all[0].left,
        all[0].bottom - 10,
        all[0].right,
        all[4].bottom + 10,
      );
      expect(pageBeingRead(all, view), 2);
    });

    test('skips hidden pages', () {
      final layouts = resolve(const OnlyPagesLayout({2, 4}), pages).pageLayouts;
      expect(pageBeingRead(layouts, layouts[3].deflate(10)), 4);
    });

    test('is the next page shown when none is in view', () {
      final layouts =
          resolve(const OnlyPagesLayout({2, 4, 5}), pages).pageLayouts;
      final gapTop = layouts[1].bottom + 1;
      final view = Rect.fromLTWH(layouts[3].left, gapTop, 400, 1);
      expect(pageBeingRead(layouts, view), 4);
    });

    test('is the last page shown when the view is past it', () {
      final layouts = resolve(const OnlyPagesLayout({2, 4}), pages).pageLayouts;
      expect(
          pageBeingRead(layouts, layouts[3].shift(const Offset(0, 2000))), 4);
    });

    test('is null with no page shown', () {
      expect(pageBeingRead(const [], Rect.largest), isNull);
    });
  });

  group('nextShownPage', () {
    const shown = {1, 4, 6};

    test('steps to the next page shown, over hidden ones', () {
      expect(nextShownPage(shown, from: 1, forward: true), 4);
      expect(nextShownPage(shown, from: 4, forward: true), 6);
    });

    test('steps back to the previous page shown, over hidden ones', () {
      expect(nextShownPage(shown, from: 6, forward: false), 4);
      expect(nextShownPage(shown, from: 4, forward: false), 1);
    });

    test('steps from a hidden page to the nearest shown that way', () {
      expect(nextShownPage(shown, from: 2, forward: true), 4);
      expect(nextShownPage(shown, from: 5, forward: false), 4);
    });

    test('is null with no page shown that way', () {
      expect(nextShownPage(shown, from: 6, forward: true), isNull);
      expect(nextShownPage(shown, from: 1, forward: false), isNull);
    });
  });

  group('pageShownAt', () {
    final layouts = resolve(const OnlyPagesLayout({2, 4}), pages).pageLayouts;

    test('names the shown page under the point', () {
      expect(pageShownAt(layouts, layouts[3].center), 4);
      expect(pageShownAt(layouts, layouts[1].topLeft), 2);
    });

    test('is null between pages and off them', () {
      final gap = Offset(
        layouts[3].center.dx,
        (layouts[1].bottom + layouts[3].top) / 2,
      );
      expect(pageShownAt(layouts, gap), isNull);
      expect(pageShownAt(layouts, const Offset(-1, -1)), isNull);
    });
  });
}
