import 'package:flutter/material.dart';
import 'package:soliplex_design/soliplex_design.dart';

/// The PDF viewer header's controls that move into More when the header is
/// narrow, declared in the order they move. The header shows them in
/// reverse, so the next one to move is the last of them in the row.
enum PdfHeaderControl { view, download, search, fullScreen, expand }

/// The PDF viewer header's padding around its row.
const pdfHeaderPadding = EdgeInsets.fromLTRB(
  SoliplexSpacing.s3,
  SoliplexSpacing.s2,
  SoliplexSpacing.s1,
  SoliplexSpacing.s2,
);

/// The size of the Copy file name icon beside the title.
const pdfHeaderCopyIconSize = 16.0;

/// The narrowest the title gets while any control is still in the header.
const pdfHeaderTitleFloor = 120.0;

/// The width [theme] gives the header's buttons: 48 px when it pads tap
/// targets, else 40. A Material 3 IconButton keeps that size whatever the
/// theme's visual density. Settings from [ThemeData.iconButtonTheme] and
/// an icon size other than 24 px are not read.
double pdfHeaderButtonWidth(ThemeData theme) =>
    theme.materialTapTargetSize == MaterialTapTargetSize.padded ? 48 : 40;

/// The Copy file name button: its icon and `CopyButton`'s padding.
const _copyWidth = pdfHeaderCopyIconSize + 2 * SoliplexSpacing.s1;

/// Which of [controls] the header shows at [width], and whether More shows.
///
/// The header always shows the leading slot, Copy file name, Zoom out,
/// Zoom in and Close. Each but Copy counts as [buttonWidth], as do
/// [controls] and More. The leading slot counts as a button even when it
/// holds the narrower file icon. Controls move into More in
/// [PdfHeaderControl] order until the title has [pdfHeaderTitleFloor], or
/// none is left. More shows when a control moves or [moreHasOwnEntries].
/// One moved control frees no width, as More takes its place. So without
/// [moreHasOwnEntries], a collapse moves at least two controls, or all.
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
