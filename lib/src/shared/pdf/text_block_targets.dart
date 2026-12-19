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
/// [blocks], which sits at [blockRects]. Over a target the cursor is a
/// hand, and a tap opens the block.
///
/// A screen reader finds a button over each block and its target. A gutter
/// can squeeze a target to nothing, but never the button.
///
/// One layer serves the whole page, as one serves the whole view for
/// pdfrx's links: pdfrx rebuilds every page overlay on each scroll and
/// zoom frame, and each interaction region registers its place after every
/// build.
class TextBlockTargets extends StatefulWidget {
  const TextBlockTargets({
    required this.blocks,
    required this.blockRects,
    required this.targets,
    required this.onTap,
    super.key,
  }) : assert(
          blockRects.length == blocks.length && targets.length == blocks.length,
          'blockRects and targets line up with blocks by index',
        );

  final List<PdfTextBlock> blocks;
  final List<Rect> blockRects;
  final List<Rect> targets;
  final void Function(PdfTextBlock block) onTap;

  @override
  State<TextBlockTargets> createState() => _TextBlockTargetsState();
}

class _TextBlockTargetsState extends State<TextBlockTargets> {
  bool _overTarget = false;

  void _hover(bool overTarget) {
    if (overTarget != _overTarget) setState(() => _overTarget = overTarget);
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
        // The buttons come from a painter outside the region: the region
        // blocks the semantic actions of its child.
        painter: _TextBlockSemantics(
          blocks: widget.blocks,
          buttons: [
            for (final (i, target) in widget.targets.indexed)
              widget.blockRects[i].expandToInclude(target),
          ],
          onTap: widget.onTap,
          textDirection: Directionality.of(context),
        ),
        // The hand says the block opens something, as a link would. The
        // region puts its child behind an IgnorePointer, where no hover
        // reaches. Translucent and not opaque, so pans, selection and the
        // text cursor still reach the page.
        child: MouseRegion(
          cursor: _overTarget ? SystemMouseCursors.click : MouseCursor.defer,
          hitTestBehavior: HitTestBehavior.translucent,
          opaque: false,
          onHover: (event) =>
              _hover(textBlockAt(widget.targets, event.localPosition) != null),
          onExit: (_) => _hover(false),
          child: PdfOverlayInteractionRegion(
            // A miss returns false, so the tap goes on to links, then to
            // the selection.
            onTap: (details) {
              final i = textBlockAt(widget.targets, details.localPosition);
              if (i == null) return false;
              widget.onTap(widget.blocks[i]);
              return true;
            },
            child: const SizedBox.expand(),
          ),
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
