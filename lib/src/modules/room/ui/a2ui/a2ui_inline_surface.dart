import 'package:flutter/material.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_design/soliplex_design.dart';

import 'a2ui_scope.dart';
import 'a2ui_surface_slot.dart';

/// The surface an agent's reply places with an `a2ui` fence, drawn where the
/// fence is.
///
/// The fence names the surface by its A2UI id. Until a surface with that id
/// reaches the store, a reply still streaming shows a placeholder, and a
/// finished one says the surface is missing: the agent named one it never
/// showed.
class A2uiInlineSurface extends StatelessWidget {
  const A2uiInlineSurface({
    required this.scope,
    required this.surfaceId,
    required this.isStreaming,
    super.key,
  });

  final A2uiScopeData scope;
  final String surfaceId;
  final bool isStreaming;

  @override
  Widget build(BuildContext context) {
    final readOnly = A2uiReadOnly.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SoliplexSpacing.s2),
      child: Watch((context) {
        final messageId = scope.store.messageIdOfSurface(surfaceId);
        if (messageId != null) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              A2uiSurfaceView(
                store: scope.store,
                messageId: messageId,
                enabled: scope.enabled.value && !readOnly,
              ),
              A2uiSurfaceNotes(store: scope.store, messageId: messageId),
            ],
          );
        }
        if (isStreaming) {
          return const SoliplexShimmer(lineFractions: [1, 0.7]);
        }
        final theme = Theme.of(context);
        return Text(
          'This interface is not available.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontStyle: FontStyle.italic,
          ),
        );
      }),
    );
  }
}
