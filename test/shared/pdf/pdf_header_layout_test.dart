import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_header_layout.dart';

const _all = {
  PdfHeaderControl.view,
  PdfHeaderControl.download,
  PdfHeaderControl.search,
  PdfHeaderControl.fullScreen,
  PdfHeaderControl.expand,
};

const _noView = {
  PdfHeaderControl.download,
  PdfHeaderControl.search,
  PdfHeaderControl.fullScreen,
  PdfHeaderControl.expand,
};

const _phone = {
  PdfHeaderControl.view,
  PdfHeaderControl.download,
  PdfHeaderControl.search,
};

void _expectLayout(
  double width, {
  required double buttonWidth,
  required Set<PdfHeaderControl> controls,
  bool moreHasOwnEntries = false,
  required Set<PdfHeaderControl> shown,
  required bool more,
}) {
  final layout = layOutPdfHeader(
    width: width,
    buttonWidth: buttonWidth,
    controls: controls,
    moreHasOwnEntries: moreHasOwnEntries,
  );
  expect(layout.shown, shown, reason: 'shown at $width');
  expect(layout.more, more, reason: 'more at $width');
}

void main() {
  // Each threshold width, and one pixel under it.
  for (final (density, button, file, link, noView, phone) in [
    (
      'touch',
      48.0,
      (all: 592.0, threeLeft: 544.0, twoLeft: 496.0, oneLeft: 448.0),
      (all: 640.0, allButView: 592.0),
      (all: 544.0),
      (all: 496.0, search: 448.0),
    ),
    (
      'desktop',
      40.0,
      (all: 520.0, threeLeft: 480.0, twoLeft: 440.0, oneLeft: 400.0),
      (all: 560.0, allButView: 520.0),
      (all: 480.0),
      (all: 440.0, search: 400.0),
    ),
  ]) {
    group('$density density ($button px buttons)', () {
      group('a fetched file', () {
        void check(double width, Set<PdfHeaderControl> shown, bool more) =>
            _expectLayout(
              width,
              buttonWidth: button,
              controls: _all,
              shown: shown,
              more: more,
            );

        test('shows everything, without More, from ${file.all}', () {
          check(file.all, _all, false);
        });

        test('moves View and Download into More together under ${file.all}',
            () {
          const threeLeft = {
            PdfHeaderControl.search,
            PdfHeaderControl.fullScreen,
            PdfHeaderControl.expand,
          };
          check(file.all - 1, threeLeft, true);
          check(file.threeLeft, threeLeft, true);
        });

        test('moves Search into More under ${file.threeLeft}', () {
          const twoLeft = {
            PdfHeaderControl.fullScreen,
            PdfHeaderControl.expand,
          };
          check(file.threeLeft - 1, twoLeft, true);
          check(file.twoLeft, twoLeft, true);
        });

        test('moves Full screen into More under ${file.twoLeft}', () {
          check(file.twoLeft - 1, {PdfHeaderControl.expand}, true);
          check(file.oneLeft, {PdfHeaderControl.expand}, true);
        });

        test('moves Expand into More under ${file.oneLeft}', () {
          check(file.oneLeft - 1, {}, true);
        });
      });

      group('a link, whose More always shows', () {
        void check(double width, Set<PdfHeaderControl> shown) => _expectLayout(
              width,
              buttonWidth: button,
              controls: _all,
              moreHasOwnEntries: true,
              shown: shown,
              more: true,
            );

        test('shows everything beside More from ${link.all}', () {
          check(link.all, _all);
        });

        test('moves View into More under ${link.all}', () {
          const allButView = {
            PdfHeaderControl.download,
            PdfHeaderControl.search,
            PdfHeaderControl.fullScreen,
            PdfHeaderControl.expand,
          };
          check(link.all - 1, allButView);
          check(link.allButView, allButView);
        });

        test('moves Download into More under ${link.allButView}', () {
          const threeLeft = {
            PdfHeaderControl.search,
            PdfHeaderControl.fullScreen,
            PdfHeaderControl.expand,
          };
          check(link.allButView - 1, threeLeft);
          check(file.threeLeft, threeLeft);
        });

        test('moves Search, Full screen, then Expand, into More', () {
          check(file.threeLeft - 1, {
            PdfHeaderControl.fullScreen,
            PdfHeaderControl.expand,
          });
          check(file.twoLeft, {
            PdfHeaderControl.fullScreen,
            PdfHeaderControl.expand,
          });
          check(file.twoLeft - 1, {PdfHeaderControl.expand});
          check(file.oneLeft, {PdfHeaderControl.expand});
          check(file.oneLeft - 1, {});
        });
      });

      group('a fetched file without View (no citations, no indexed text)', () {
        void check(double width, Set<PdfHeaderControl> shown, bool more) =>
            _expectLayout(
              width,
              buttonWidth: button,
              controls: _noView,
              shown: shown,
              more: more,
            );

        test('shows everything, without More, from ${noView.all}', () {
          check(noView.all, _noView, false);
        });

        test(
            'moves Download and Search into More together under '
            '${noView.all}', () {
          const twoLeft = {
            PdfHeaderControl.fullScreen,
            PdfHeaderControl.expand,
          };
          check(noView.all - 1, twoLeft, true);
          check(file.twoLeft, twoLeft, true);
        });

        test('moves Expand into More under ${file.oneLeft}', () {
          check(file.oneLeft - 1, {}, true);
        });
      });

      group('a phone page', () {
        void check(double width, Set<PdfHeaderControl> shown, bool more) =>
            _expectLayout(
              width,
              buttonWidth: button,
              controls: _phone,
              shown: shown,
              more: more,
            );

        test('shows everything, without More, from ${phone.all}', () {
          check(phone.all, _phone, false);
        });

        test('keeps Search alone under ${phone.all}', () {
          check(phone.all - 1, {PdfHeaderControl.search}, true);
          check(phone.search, {PdfHeaderControl.search}, true);
        });

        test('moves Search into More under ${phone.search}', () {
          check(phone.search - 1, {}, true);
        });
      });
    });
  }

  test('moves controls in PdfHeaderControl order, whatever order given', () {
    _expectLayout(
      543,
      buttonWidth: 48,
      controls: {
        PdfHeaderControl.expand,
        PdfHeaderControl.fullScreen,
        PdfHeaderControl.search,
        PdfHeaderControl.download,
        PdfHeaderControl.view,
      },
      shown: {PdfHeaderControl.fullScreen, PdfHeaderControl.expand},
      more: true,
    );
  });
}
