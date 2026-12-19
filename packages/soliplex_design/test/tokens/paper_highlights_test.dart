import 'dart:math';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_design/soliplex_design.dart';
import 'package:soliplex_design/src/brand/contrast.dart';

const _paper = Color(0xFFFFFFFF);
const _ink = Color(0xFF000000);

/// Body text set in dark grey rather than black, the lighter ink a page is
/// likely to carry.
const _greyInk = Color(0xFF333333);

/// [color] multiplied onto [base], channel by channel, as
/// [BlendMode.multiply] composites an opaque source.
Color _multiply(Color color, Color base) => Color.from(
      alpha: 1,
      red: color.r * base.r,
      green: color.g * base.g,
      blue: color.b * base.b,
    );

/// [PaperHighlights.selectionInCitation] over [base], as
/// [BlendMode.difference] composites an opaque source.
Color _inCitationSelection(Color base) {
  const source = PaperHighlights.selectionInCitation;
  return Color.from(
    alpha: 1,
    red: (source.r - base.r).abs(),
    green: (source.g - base.g).abs(),
    blue: (source.b - base.b).abs(),
  );
}

/// The CIE 1976 colour difference between [a] and [b]. Around 2 is the
/// least a reader sees side by side. Under 10, two tints apart on a page
/// read as the same colour.
double _deltaE(Color a, Color b) {
  List<double> lab(Color c) {
    double lin(double v) =>
        v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4).toDouble();
    double f(double t) =>
        t > 0.008856 ? pow(t, 1 / 3).toDouble() : 7.787 * t + 16 / 116;
    final (r, g, b) = (lin(c.r), lin(c.g), lin(c.b));
    final x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047;
    final y = 0.2126 * r + 0.7152 * g + 0.0722 * b;
    final z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883;
    return [116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z))];
  }

  final (p, q) = (lab(a), lab(b));
  return sqrt(
    pow(p[0] - q[0], 2) + pow(p[1] - q[1], 2) + pow(p[2] - q[2], 2),
  );
}

/// The fills a selection inside a citation can cover: the two citation
/// tints, and the current search match, which the tints leave out.
const List<Color> _citedFills = [
  PaperHighlights.citationContext,
  PaperHighlights.citationAnchor,
  PaperHighlights.searchCurrentMatch,
];

void main() {
  group('PaperHighlights', () {
    group('selection outside a citation, painted with normal blending', () {
      const selection = PaperHighlights.selection;

      test('keeps ink legible: AA against the selected paper', () {
        for (final ink in [_ink, _greyInk]) {
          expect(
            contrastRatio(
              Color.alphaBlend(selection, ink),
              Color.alphaBlend(selection, _paper),
            ),
            greaterThanOrEqualTo(4.5),
          );
        }
      });

      test('keeps ink legible over the current search match', () {
        const fill = PaperHighlights.searchCurrentMatch;
        for (final ink in [_ink, _greyInk]) {
          expect(
            contrastRatio(
              Color.alphaBlend(selection, _multiply(fill, ink)),
              Color.alphaBlend(selection, fill),
            ),
            greaterThanOrEqualTo(4.5),
          );
        }
      });

      test('shows plainly on paper and on the current search match', () {
        for (final under in [_paper, PaperHighlights.searchCurrentMatch]) {
          expect(
            _deltaE(Color.alphaBlend(selection, under), under),
            greaterThanOrEqualTo(20),
          );
        }
      });
    });

    group('selection inside a citation, painted with difference', () {
      test('keeps ink legible: AA against every fill it inverts', () {
        for (final fill in _citedFills) {
          for (final ink in [_ink, _greyInk]) {
            expect(
              contrastRatio(
                _inCitationSelection(_multiply(fill, ink)),
                _inCitationSelection(fill),
              ),
              greaterThanOrEqualTo(4.5),
            );
          }
        }
      });

      test('shows plainly on every fill it inverts', () {
        for (final fill in _citedFills) {
          expect(
            _deltaE(_inCitationSelection(fill), fill),
            greaterThanOrEqualTo(20),
          );
        }
      });
    });

    test('a selection inside a citation never reads as a citation', () {
      for (final fill in _citedFills) {
        final selection = _inCitationSelection(fill);
        for (final citation in [
          PaperHighlights.citationContext,
          PaperHighlights.citationAnchor,
        ]) {
          expect(_deltaE(selection, citation), greaterThanOrEqualTo(15));
        }
      }
    });

    group('selection handles', () {
      final handle = PaperHighlights.selection.withValues(alpha: 1);

      test('the opaque hue is findable on paper and on every fill', () {
        for (final under in [
          _paper,
          Color.alphaBlend(PaperHighlights.selection, _paper),
          ..._citedFills,
        ]) {
          expect(contrastRatio(handle, under), greaterThanOrEqualTo(3));
        }
      });

      test(
          'the white outline is findable on a selection inverted inside a '
          'citation', () {
        for (final fill in _citedFills) {
          expect(
            contrastRatio(_paper, _inCitationSelection(fill)),
            greaterThanOrEqualTo(3),
          );
        }
      });
    });

    group('fills, painted with multiply', () {
      for (final (name, fill) in [
        ('citationContext', PaperHighlights.citationContext),
        ('citationAnchor', PaperHighlights.citationAnchor),
        ('searchCurrentMatch', PaperHighlights.searchCurrentMatch),
      ]) {
        test('$name is opaque, which multiply assumes', () {
          expect(fill.a, 1);
        });

        test('$name keeps ink legible: AA against the marked paper', () {
          for (final ink in [_ink, _greyInk]) {
            expect(
              contrastRatio(_multiply(fill, ink), _multiply(fill, _paper)),
              greaterThanOrEqualTo(4.5),
            );
          }
        });
      }

      // The PDF viewer leaves the current match out of the citation tints,
      // so it always multiplies over paper.
      test('the current match stands out from paper and either citation tint',
          () {
        for (final around in [
          _paper,
          PaperHighlights.citationContext,
          PaperHighlights.citationAnchor,
        ]) {
          expect(
            _deltaE(PaperHighlights.searchCurrentMatch, around),
            greaterThanOrEqualTo(50),
          );
        }
      });

      test('citationContext is paler than citationAnchor', () {
        expect(
          PaperHighlights.citationContext.computeLuminance(),
          greaterThan(PaperHighlights.citationAnchor.computeLuminance()),
        );
      });
    });

    group('lines, painted with normal blending', () {
      for (final (name, line, backgrounds) in [
        (
          'citationBar',
          PaperHighlights.citationBar,
          [
            _paper,
            PaperHighlights.citationContext,
            PaperHighlights.citationAnchor,
          ],
        ),
        (
          'citationAnchorBar',
          PaperHighlights.citationAnchorBar,
          [
            _paper,
            PaperHighlights.citationContext,
            PaperHighlights.citationAnchor,
          ],
        ),
        (
          'searchMatchOutline',
          PaperHighlights.searchMatchOutline,
          [
            _paper,
            PaperHighlights.citationContext,
            PaperHighlights.citationAnchor,
          ],
        ),
        (
          'searchCurrentMatchOutline',
          PaperHighlights.searchCurrentMatchOutline,
          [
            _paper,
            PaperHighlights.citationContext,
            PaperHighlights.citationAnchor,
            PaperHighlights.searchCurrentMatch,
          ],
        ),
      ]) {
        test('$name is findable against everything it touches', () {
          for (final background in backgrounds) {
            expect(
              contrastRatio(line, background),
              greaterThanOrEqualTo(3),
            );
          }
        });
      }
    });

    // The PDF viewer paints the selection over the search outlines.
    group('search outlines under a selection', () {
      const matchOutline = PaperHighlights.searchMatchOutline;
      const currentOutline = PaperHighlights.searchCurrentMatchOutline;
      const current = PaperHighlights.searchCurrentMatch;

      test('stay findable under a selection outside a citation', () {
        Color selected(Color c) =>
            Color.alphaBlend(PaperHighlights.selection, c);
        for (final (line, under) in [
          (matchOutline, _paper),
          (currentOutline, _paper),
          (currentOutline, current),
        ]) {
          expect(
            contrastRatio(selected(line), selected(under)),
            greaterThanOrEqualTo(3),
          );
        }
      });

      test('stay findable under a selection inside a citation', () {
        for (final (line, under) in [
          (matchOutline, PaperHighlights.citationContext),
          (matchOutline, PaperHighlights.citationAnchor),
          (currentOutline, PaperHighlights.citationContext),
          (currentOutline, PaperHighlights.citationAnchor),
          (currentOutline, current),
        ]) {
          expect(
            contrastRatio(
              _inCitationSelection(line),
              _inCitationSelection(under),
            ),
            greaterThanOrEqualTo(3),
          );
        }
      });
    });

    // The PDF viewer paints a bracket over the citation tints, and the
    // current match and a selection over the bracket. A bracket crosses
    // them where a gutter is narrower than the bracket.
    group('brackets beside indexed text', () {
      const bracket = PaperHighlights.textBlockBracket;
      const current = PaperHighlights.searchCurrentMatch;

      test('are findable against paper and either citation tint', () {
        for (final background in [
          _paper,
          PaperHighlights.citationContext,
          PaperHighlights.citationAnchor,
        ]) {
          expect(
            contrastRatio(bracket, background),
            greaterThanOrEqualTo(3),
          );
        }
      });

      test('read as text on paper, as the indexed badge sets them', () {
        expect(contrastRatio(bracket, _paper), greaterThanOrEqualTo(4.5));
      });

      test('stay findable under the current match', () {
        expect(
          contrastRatio(_multiply(current, bracket), current),
          greaterThanOrEqualTo(3),
        );
      });

      test('stay findable under a selection outside a citation', () {
        Color selected(Color c) =>
            Color.alphaBlend(PaperHighlights.selection, c);
        for (final under in [_paper, current]) {
          expect(
            contrastRatio(selected(bracket), selected(under)),
            greaterThanOrEqualTo(3),
          );
        }
      });

      test('stay findable under a selection inside a citation', () {
        for (final under in _citedFills) {
          expect(
            contrastRatio(
              _inCitationSelection(bracket),
              _inCitationSelection(under),
            ),
            greaterThanOrEqualTo(3),
          );
        }
      });
    });
  });
}
