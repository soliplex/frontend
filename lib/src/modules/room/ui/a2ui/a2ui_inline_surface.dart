import 'dart:math';

import 'package:flutter/material.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_design/soliplex_design.dart';

import 'a2ui_scope.dart';
import 'a2ui_surface_slot.dart';

/// The fence language [a2uiMarkedReply] marks a placement with. It ends in a
/// number drawn once per run of the app, so no reply can write it.
final String a2uiPlacementLanguage =
    'a2ui-${Random.secure().nextInt(1 << 32).toRadixString(16)}';

/// [text], an agent's reply, as its tile renders it: the fence placing the
/// `n`th surface [a2uiPlacedSurfaceIds] reads becomes a fence in
/// [a2uiPlacementLanguage] holding `n`, and while [isStreaming], an `a2ui`
/// fence still open becomes an empty one, whose surface is not known yet.
/// Every other fence stays as it is written, so it is drawn as code.
///
/// [text] as it is outside an [A2uiScope] or an [A2uiPlacedSurfaces], where
/// nothing draws a surface.
String a2uiMarkedReply(
  BuildContext context,
  String text, {
  required bool isStreaming,
}) {
  if (A2uiScope.maybeOf(context) == null ||
      A2uiPlacedSurfaces.maybeOf(context) == null) {
    return text;
  }
  return markA2uiPlacements(
    text,
    placed: (index) => '```$a2uiPlacementLanguage\n$index\n```',
    open: isStreaming ? '```$a2uiPlacementLanguage\n```' : null,
  );
}

/// The surface a fence of an agent's reply places, drawn where the fence is,
/// or a note that it [moved] when another placement draws it.
///
/// The fence names the surface by its A2UI id. Until a surface with that id
/// reaches the store, a reply still streaming shows a placeholder, and a
/// finished one says the surface is missing and logs it: the agent named one
/// it never showed.
class A2uiInlineSurface extends StatelessWidget {
  const A2uiInlineSurface({
    required this.scope,
    required this.replyId,
    required this.surfaceId,
    required this.moved,
    required this.isStreaming,
    super.key,
  });

  final A2uiScopeData scope;

  /// The id of the reply whose fence this is.
  final String replyId;

  final String surfaceId;
  final bool moved;
  final bool isStreaming;

  @override
  Widget build(BuildContext context) {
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
              enabled: scope.takesInput(context),
            ),
            A2uiSurfaceNotes(store: scope.store, messageId: messageId),
          ],
        );
      }
      if (isStreaming) return const A2uiPendingSurface();
      scope.store.reportMissingSurface(replyId, surfaceId);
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
