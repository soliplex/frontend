import 'package:flutter/painting.dart';

/// Highlight colours for marks drawn on a document page: a text selection, a
/// search match, a cited passage.
///
/// Fixed rather than themed. A page is paper — white, with dark ink — in the
/// light and the dark theme alike, so a colour picked from the app's palette
/// would sit on the wrong background in one of them. Each value states the
/// blend mode it was measured with; painting it any other way voids its
/// contrast:
///
/// - text under any mark stays at WCAG AA (4.5:1) or better against the
///   marked paper;
/// - a mark that has to be found on the page by its shape alone reaches 3:1
///   against white and against any fill it crosses: a selection handle, a
///   citation's bar, a search match's outline, the current match's marker.
///
/// The tests in `test/tokens/paper_highlights_test.dart` hold every value to
/// those bars.
abstract final class PaperHighlights {
  /// A text selection outside any citation: blue at 30%, painted with normal
  /// blending over the page, ink included. On paper it comes close to
  /// [citationAnchor]. The anchor's bars tell the two apart.
  ///
  /// Selection handles are drawn from the same hue, opaque, with a white
  /// outline. The blue clears 3:1 on paper and on every fill, and the
  /// outline clears it on a selection inverted inside a citation.
  static const selection = Color(0x4D0947AB);

  /// A text selection inside a citation, painted with [BlendMode.difference]:
  /// black ink turns white, and paper under a citation tint turns dark, so
  /// it never reads as the blue [citationAnchor]. The amber
  /// [searchCurrentMatch] turns blue.
  static const selectionInCitation = Color(0xFFFFFFFF);

  /// The context around a cited passage: the rest of what the model read.
  /// Opaque. Painted with [BlendMode.multiply], so ink stays dark and paper
  /// takes exactly this colour.
  static const citationContext = Color(0xFFF0F9F1);

  /// A cited passage's anchor. Opaque. Painted with [BlendMode.multiply].
  static const citationAnchor = Color(0xFFC6DAFB);

  /// The bar left of each column of a cited passage, beside every box, with
  /// normal blending.
  static const citationBar = Color(0xFF15803D);

  /// The bar between [citationBar] and the text, beside the anchor's boxes
  /// only, with normal blending.
  static const citationAnchorBar = Color(0xFF1A4E9C);

  /// The outline round every search match but the current one, with normal
  /// blending and no fill, so a match shows over any citation.
  static const searchMatchOutline = Color(0xFF6B21A8);

  /// The current search match. Opaque. Painted with [BlendMode.multiply] over
  /// paper alone, with no citation tint under it, and outlined with
  /// [searchCurrentMatchOutline].
  static const searchCurrentMatch = Color(0xFFF6C453);

  /// The thick outline round the current search match and its marker in the
  /// left margin, with normal blending.
  static const searchCurrentMatchOutline = Color(0xFF3B0764);

  /// A match that is not the current one — another search hit, another cited
  /// passage. Opaque; painted with [BlendMode.multiply], so ink stays dark
  /// and paper takes exactly this colour.
  static const match = Color(0xFFFDE68A);

  /// The current match. Opaque; painted with [BlendMode.multiply], like
  /// [match], and outlined with [activeMatchOutline].
  static const activeMatch = Color(0xFFFCD34D);

  /// The context around a cited passage: the rest of what the model read,
  /// drawn fainter than the passage itself ([activeMatch] and its outline).
  /// Opaque; painted with [BlendMode.multiply]. Paler than [match], so a
  /// search hit still stands out inside it.
  static const context = Color(0xFFFEF3C7);

  /// The outline that sets the current match apart from paper and from the
  /// other matches, stroked 2 logical pixels wide with normal blending. The
  /// fills alone are too pale to find by shape against white.
  static const activeMatchOutline = Color(0xFFB45309);
}
