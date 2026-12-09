import 'package:flutter/material.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_design/soliplex_design.dart';

import 'a2ui_scope.dart';
import 'a2ui_surface_slot.dart';

/// The surface the agent's reply [replyId] places with an `a2ui` fence,
/// drawn where the fence is, or a note that it moved when a later run's
/// reply places it too.
///
/// The fence names the surface by its A2UI id. Until a surface with that id
/// reaches the store, a reply still streaming shows a placeholder, and a
/// finished one says the surface is missing: the agent named one it never
/// showed.
class A2uiInlineSurface extends StatelessWidget {
  const A2uiInlineSurface({
    required this.scope,
    required this.replyId,
    required this.surfaceId,
    required this.isStreaming,
    super.key,
  });

  final A2uiScopeData scope;
  final String replyId;
  final String surfaceId;
  final bool isStreaming;

  @override
  Widget build(BuildContext context) {
    final readOnly = A2uiReadOnly.of(context);
    final moved = A2uiPlacedSurfaces.maybeOf(context)
            ?.movedFromFence(replyId, surfaceId) ??
        false;
    return Watch((context) {
      final messageId = scope.store.messageIdOfSurface(surfaceId);
      if (messageId != null && moved) {
        return const A2uiSurfaceNote(a2uiMovedNote);
      }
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
      if (isStreaming) return const A2uiPendingSurface();
      return const A2uiSurfaceNote('Part of this answer is missing.');
    });
  }
}

/// What holds the place of a surface a streaming reply places, until it is
/// drawn.
class A2uiPendingSurface extends StatelessWidget {
  const A2uiPendingSurface({super.key});

  @override
  Widget build(BuildContext context) =>
      const SoliplexShimmer(lineFractions: [1, 0.7]);
}
