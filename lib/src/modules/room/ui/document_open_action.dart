import 'package:flutter/material.dart';
import 'package:soliplex_client/soliplex_client.dart' show RagDocument;

import '../pdf/pdf_targets.dart';
import 'file_list_row.dart';

/// A listed document's *Open*, which [onOpen]s it in the PDF viewer:
/// offered on those indexed from a PDF ([isPdfDocument]); nothing for the
/// rest, or without an [onOpen].
class DocumentOpenAction extends StatelessWidget {
  const DocumentOpenAction({
    super.key,
    required this.document,
    required this.onOpen,
  });

  final RagDocument document;
  final ValueChanged<RagDocument>? onOpen;

  @override
  Widget build(BuildContext context) {
    if (onOpen case final onOpen? when isPdfDocument(document)) {
      return SizedBox(
        height: FileRowAction.extent,
        child: FileRowAction(
          icon: Icons.visibility_outlined,
          tooltip: 'Open',
          onTap: () => onOpen(document),
        ),
      );
    }
    return const SizedBox.shrink();
  }
}
