import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsProperties;
import 'package:pdfrx/pdfrx.dart' show PdfOverlayInteractionRegion;

import 'pdf_document_view.dart';

/// The index of the target in [targets] under [point], or null off them.
/// Where targets overlap, the last wins.
int? textBlockAt(List<Rect> targets, Offset point) {
  final i = targets.lastIndexWhere((target) => target.contains(point));
  return i < 0 ? null : i;
}

/// One page's tap targets for its blocks of indexed text, each at
/// [targets] in the page as shown, for the block at the same index in
/// [blocks]. Over a target the cursor is a hand, and a tap opens the block.
///
/// A screen reader finds a button over each target. A target covers its
/// block's text only on a page without text of its own. On the web, once
/// accessibility is on, a click on a button runs its tap, and text under a
/// button can't be selected.
///
/// One interaction region serves the whole page, as one serves the whole
/// view for pdfrx's links: pdfrx rebuilds every page overlay on each scroll
/// and zoom frame, and each interaction region registers its place after
/// every build.
class TextBlockTargets extends StatelessWidget {
  const TextBlockTargets({
    required this.blocks,
    required this.targets,
    required this.onTap,
    super.key,
  }) : assert(
          targets.length == blocks.length,
          'targets line up with blocks by index',
        );

  final List<PdfTextBlock> blocks;
  final List<Rect> targets;
  final void Function(PdfTextBlock block) onTap;

  @override
  Widget build(BuildContext context) => CustomPaint(
        // The buttons come from a painter outside the region: the region
        // blocks the semantic actions of its child.
        painter: _TextBlockSemantics(
          blocks: blocks,
          buttons: targets,
          onTap: onTap,
          textDirection: Directionality.of(context),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            PdfOverlayInteractionRegion(
              // Links are tried first. A miss returns false, so the viewer
              // handles the tap as usual.
              onTap: (details) {
                final i = textBlockAt(targets, details.localPosition);
                if (i == null) return false;
                onTap(blocks[i]);
                return true;
              },
              child: const SizedBox.expand(),
            ),
            // The hand says the block opens something, as a link would. A
            // fixed cursor on each target follows the target as the page
            // moves under a still pointer. The region puts its child behind
            // an IgnorePointer, where no hover reaches, so these sit beside
            // it. Translucent and not opaque, so pans, selection and hover
            // still reach the page.
            for (final target in targets)
              Positioned.fromRect(
                rect: target,
                child: const MouseRegion(
                  cursor: SystemMouseCursors.click,
                  hitTestBehavior: HitTestBehavior.translucent,
                  opaque: false,
                ),
              ),
          ],
        ),
      );
}

/// Gives a screen reader a button at each of [buttons] that opens the
/// block at the same index in [blocks]. Paints nothing.
class _TextBlockSemantics extends CustomPainter {
  _TextBlockSemantics({
    required this.blocks,
    required this.buttons,
    required this.onTap,
    required this.textDirection,
  });

  final List<PdfTextBlock> blocks;
  final List<Rect> buttons;
  final void Function(PdfTextBlock block) onTap;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {}

  // A painter is hit everywhere by default. It would then take every
  // pointer from the page under it.
  @override
  bool hitTest(Offset position) => false;

  @override
  SemanticsBuilderCallback get semanticsBuilder => (_) => [
        for (final (i, button) in buttons.indexed)
          CustomPainterSemantics(
            rect: button,
            properties: SemanticsProperties(
              button: true,
              label: blocks[i].text,
              textDirection: textDirection,
              onTap: () => onTap(blocks[i]),
            ),
          ),
      ];

  @override
  bool shouldRepaint(_TextBlockSemantics oldDelegate) => false;

  @override
  bool shouldRebuildSemantics(_TextBlockSemantics oldDelegate) =>
      !identical(blocks, oldDelegate.blocks) ||
      !listEquals(buttons, oldDelegate.buttons) ||
      onTap != oldDelegate.onTap ||
      textDirection != oldDelegate.textDirection;
}
