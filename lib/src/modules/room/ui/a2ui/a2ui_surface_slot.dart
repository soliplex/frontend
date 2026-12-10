import 'package:flutter/material.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_agent/soliplex_agent.dart' hide State;
import 'package:soliplex_design/soliplex_design.dart';

import '../../execution_tracker.dart';
import '../execution/timeline_entry.dart';
import 'a2ui_scope.dart';

/// The A2UI surfaces a run showed, drawn in the tile that holds its band:
/// under the reply, under the assistant's name when the run ended without
/// one, or below the run's progress while it has none yet, in the order of
/// the band's timeline.
///
/// A surface a reply of the run places with an `a2ui` fence is left to that
/// fence. One that no reply of the run places, and a later run's reply does,
/// is drawn there, and the slot holds a note in its place.
///
/// The scope's store holds the surfaces, so what the user typed outlives a
/// slot rebuilt for the same band, as when a streaming reply commits.
class A2uiSurfaceSlot extends StatelessWidget {
  const A2uiSurfaceSlot({required this.tracker, super.key});

  final ExecutionTracker tracker;

  @override
  Widget build(BuildContext context) {
    final scope = A2uiScope.maybeOf(context);
    if (scope == null) return const SizedBox.shrink();
    final placements = A2uiPlacedSurfaces.maybeOf(context);
    return Watch((context) {
      final placed = [
        for (final id in a2uiSurfaceIds(
          tracker.timeline.value,
          tracker.activities.value,
        ))
          (
            id: id,
            placement: switch (scope.store.surfaceIdOf(id)) {
              final surfaceId? when placements != null =>
                placements.atSlot(tracker, surfaceId),
              _ => A2uiSlotPlacement.drawn,
            },
          ),
      ]
          .where((surface) => surface.placement != A2uiSlotPlacement.inReply)
          .toList();
      if (placed.isEmpty) return const SizedBox.shrink();
      final enabled = scope.takesInput(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (:id, :placement) in placed)
            Padding(
              key: ValueKey(id),
              padding: const EdgeInsets.only(top: SoliplexSpacing.s2),
              child: placement == A2uiSlotPlacement.moved
                  ? const A2uiMovedNote()
                  : A2uiDrawnSurface(
                      store: scope.store,
                      messageId: id,
                      enabled: enabled,
                    ),
            ),
        ],
      );
    });
  }
}

/// The ids of the A2UI surface activities in a band's [timeline], in its
/// order, resolved against the band's [records].
List<String> a2uiSurfaceIds(
  List<TimelineEntry> timeline,
  List<ActivityRecord> records,
) {
  final surfaces = {
    for (final record in records)
      if (record.activityType == a2uiSurfaceActivityType) record.messageId,
  };
  return [
    for (final entry in timeline)
      ...switch (entry) {
        TimelineStep(:final activityIds) => activityIds,
        TimelineStandaloneActivity(:final activityId) => [activityId],
      }
          .where(surfaces.contains),
  ];
}

/// The surface of the activity [messageId], with what went wrong with it
/// noted under it. It takes input while [enabled].
class A2uiDrawnSurface extends StatelessWidget {
  const A2uiDrawnSurface({
    required this.store,
    required this.messageId,
    required this.enabled,
    super.key,
  });

  final A2uiSurfaceStore store;
  final String messageId;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          A2uiSurfaceView(store: store, messageId: messageId, enabled: enabled),
          _A2uiSurfaceNotes(store: store, messageId: messageId),
        ],
      );
}

/// What went wrong with the surface of the activity [messageId], under it:
/// it could not be shown in full, or its last button press sent nothing.
/// Empty when nothing did.
class _A2uiSurfaceNotes extends StatelessWidget {
  const _A2uiSurfaceNotes({required this.store, required this.messageId});

  final A2uiSurfaceStore store;
  final String messageId;

  @override
  Widget build(BuildContext context) => Watch((context) {
        if (store.isIncomplete(messageId).value) {
          return store.surface(messageId).value == null
              ? const A2uiSurfaceNote('Part of this answer could not be shown.')
              : const A2uiSurfaceNote(
                  'This could not be shown in full, so it takes no input.',
                );
        }
        if (store.isActionUnsent(messageId).value) {
          return const A2uiSurfaceNote(
              'This button could not send its action.');
        }
        return const SizedBox.shrink();
      });
}

/// What stands in the place of a surface another placement draws. Nothing
/// failed, so it reads as secondary text, not as an error.
class A2uiMovedNote extends StatelessWidget {
  const A2uiMovedNote({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: SoliplexSpacing.s1),
      child: Text(
        'Shown elsewhere in this conversation.',
        style: theme.textTheme.bodySmall
            ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      ),
    );
  }
}

/// A line under a surface, or in its place when none is drawn, saying why it
/// does not do what the user expects.
class A2uiSurfaceNote extends StatelessWidget {
  const A2uiSurfaceNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: SoliplexSpacing.s1),
        child: Text(
          text,
          style: Theme.of(context)
              .textTheme
              .bodySmall
              ?.copyWith(color: context.danger),
        ),
      );
}
