import 'package:flutter/material.dart';
import 'package:soliplex_design/soliplex_design.dart';

/// The PDF viewer header's controls that move into More when the header is
/// narrow, declared in the order they move. The header shows them in
/// reverse, so the next one to move is the last of them in the row.
enum PdfHeaderControl { view, download, search, expand }

/// The PDF viewer header's padding around its row.
const pdfHeaderPadding = EdgeInsets.fromLTRB(
  SoliplexSpacing.s3,
  SoliplexSpacing.s2,
  SoliplexSpacing.s1,
  SoliplexSpacing.s2,
);

/// The size of the Copy file name icon beside the title.
const pdfHeaderCopyIconSize = 16.0;

/// The narrowest the title gets while a control can still move into More.
const pdfHeaderTitleFloor = 120.0;

/// The width [theme] gives the header's buttons: a padded tap target on
/// touch platforms, the compact desktop size elsewhere.
double pdfHeaderButtonWidth(ThemeData theme) =>
    theme.materialTapTargetSize == MaterialTapTargetSize.padded ? 48 : 40;

/// The Copy file name button: its icon and `CopyButton`'s padding.
const _copyWidth = pdfHeaderCopyIconSize + 2 * SoliplexSpacing.s1;

/// Which of [controls] the header shows at [width], and whether More shows.
///
/// The header always shows the leading slot, Copy file name, Zoom out,
/// Zoom in and Close. Each but Copy counts as [buttonWidth], as do
/// [controls] and More; the leading slot's file icon is narrower. Controls move into More in [PdfHeaderControl] order until the
/// title has [pdfHeaderTitleFloor], or none is left. More shows only with an
/// entry: a moved control, or one of its own ([moreHasOwnEntries]).
({Set<PdfHeaderControl> shown, bool more}) layOutPdfHeader({
  required double width,
  required double buttonWidth,
  required Set<PdfHeaderControl> controls,
  required bool moreHasOwnEntries,
}) {
  final fixed = pdfHeaderPadding.horizontal + _copyWidth + 4 * buttonWidth;
  bool fits(int shown, {required bool more}) =>
      width - fixed - (shown + (more ? 1 : 0)) * buttonWidth >=
      pdfHeaderTitleFloor;

  if (!moreHasOwnEntries && fits(controls.length, more: false)) {
    return (shown: controls, more: false);
  }
  final shown = [
    for (final control in PdfHeaderControl.values)
      if (controls.contains(control)) control,
  ];
  while (shown.isNotEmpty && !fits(shown.length, more: true)) {
    shown.removeAt(0);
  }
  return (
    shown: shown.toSet(),
    more: moreHasOwnEntries || shown.length < controls.length,
  );
}
