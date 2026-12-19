import 'package:flutter/material.dart';
import 'package:soliplex_design/soliplex_design.dart';

import 'pdf_document_view.dart';

/// Whether [page] carries the indexed badge: while [framed], on a page with
/// a block of indexed text.
bool showsIndexedBadge(
  Map<int, List<PdfTextBlock>>? blocksByPage, {
  required bool framed,
  required int page,
}) =>
    framed && (blocksByPage?.containsKey(page) ?? false);

/// Says a page's text is indexed, in [PaperHighlights.textBlockBracket] on
/// the paper. Gestures on it pass through to the viewer under it.
class IndexedBadge extends StatelessWidget {
  const IndexedBadge({super.key});

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: PaperHighlights.textBlockBracket),
            borderRadius: BorderRadius.circular(context.radii.sm),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: SoliplexSpacing.s2,
              vertical: SoliplexSpacing.s1,
            ),
            child: Text(
              'Indexed: whole page',
              style: Theme.of(context)
                  .textTheme
                  .labelSmall
                  ?.copyWith(color: PaperHighlights.textBlockBracket),
            ),
          ),
        ),
      );
}
