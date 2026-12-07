import 'package:flutter/material.dart';
import 'package:soliplex_design/soliplex_design.dart';

import '../../shared/selectable_content.dart';

/// Shows a modal yes/no confirmation and resolves to the user's choice.
///
/// Returns `true` only when the confirm action is chosen; cancelling or
/// dismissing the barrier resolves to `false`. Set [isDestructive] to paint
/// the confirm action with the error palette for removals and deletions.
/// The title and message can be selected and copied, and scroll rather than
/// being cut off when taller than the screen.
Future<bool> showConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  bool isDestructive = false,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => SelectableContent(
      child: AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(message),
        actions: [
          SoliplexButton.text(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          SoliplexButton.text(
            onPressed: () => Navigator.pop(dialogContext, true),
            intent: isDestructive ? ButtonIntent.danger : ButtonIntent.primary,
            child: Text(confirmLabel),
          ),
        ],
      ),
    ),
  );
  return confirmed ?? false;
}
