import 'package:flutter/material.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_agent/soliplex_agent.dart';

import '../execution_tracker.dart';
import 'a2ui/a2ui_scope.dart';
import 'a2ui/a2ui_surface_slot.dart';
import 'execution/phase_indicator.dart';
import 'execution/execution_timeline.dart';
import 'execution/static_thinking_block.dart';
import 'copy_button.dart';
import 'execution/thinking_block.dart';
import 'message_caption.dart';
import 'notice_bubble.dart';
import 'package:soliplex_design/soliplex_design.dart';

class NoResponseTileWidget extends StatelessWidget {
  const NoResponseTileWidget({
    super.key,
    required this.roomId,
    required this.message,
    this.runId,
    this.onReportRun,
    this.executionTracker,
    this.streamingPhase,
    required this.besideReply,
  });

  final String roomId;
  final NoResponseTile message;

  /// The run this tile reports on, or null when none could be resolved.
  final String? runId;

  /// Opens the note the run carries, for reading, extending or replacing.
  final void Function(String runId)? onReportRun;

  final ExecutionTracker? executionTracker;
  final RunPhase? streamingPhase;

  /// Whether this reports how a run ended beside the reply that stands in for
  /// it. The reply carries the run's work and its author, so this shows only
  /// the reason, the note affordance, the time and the copy button. Reasoning
  /// after the reply renders in a band: the reply's own within its response,
  /// or, in a later response, the run's unclaimed band, which makes the
  /// outcome stand in for the run instead.
  final bool besideReply;

  @override
  Widget build(BuildContext context) {
    final reportLabel = _reportLabel(message.reason);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!besideReply) ..._standingIn(Theme.of(context)),
        Watch((context) {
          final answered = besideReply || _showsSurface(context);
          if (!_reportsOutcome(reason: message.reason, answered: answered)) {
            return const SizedBox.shrink();
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _TerminalReasonBubble(
                reason: message.reason,
                errorDetail: message.errorDetail,
                answered: answered,
              ),
              if (reportLabel != null && runId != null && onReportRun != null)
                SoliplexButton.text(
                  isCompact: true,
                  onPressed: () => onReportRun!(runId!),
                  child: Text(reportLabel),
                ),
            ],
          );
        }),
        if (message.createdAt != null) MessageCaption(time: message.createdAt!),
        if (message.errorDetail case final detail?
            when detail.trim().isNotEmpty) ...[
          const SizedBox(height: SoliplexSpacing.s1),
          CopyButton(text: detail),
        ],
      ],
    );
  }

  /// Whether this tile's band answers with A2UI surfaces: it has at least
  /// one, and its store built every one in full. A surface is an answer, as a
  /// reply is, but only where a scope draws it: content the store turns away
  /// draws nothing, and a surface built from part of its content takes no
  /// input, so either leaves the run unanswered whatever its siblings show.
  bool _showsSurface(BuildContext context) {
    final band = executionTracker;
    final scope = A2uiScope.maybeOf(context);
    if (band == null || scope == null) return false;
    final store = scope.store;
    final ids = a2uiSurfaceIds(band.timeline.value, band.activities.value);
    return ids.isNotEmpty &&
        ids.every(
          (id) =>
              store.surface(id).value != null && !store.isIncomplete(id).value,
        );
  }

  /// What the tile shows when it stands in for its run: the run's work, its
  /// reasoning, who the notice or the surfaces speak for, and the surfaces.
  List<Widget> _standingIn(ThemeData theme) {
    final hasTracker = executionTracker != null;
    // Children that hold state, or have state below them, are keyed: the phase
    // indicator before them and the caption after them come and go together
    // when the run ends, and Flutter rebuilds from scratch any unkeyed child
    // between two changed ends of a list.
    return [
      if (streamingPhase != null) PhaseIndicator(phase: streamingPhase!),
      if (hasTracker)
        ExecutionTimeline(
          roomId: roomId,
          messageId: message.id,
          tracker: executionTracker!,
        ),
      if (hasTracker)
        ExecutionThinkingBlock(
          key: const ValueKey('execution-thinking'),
          roomId: roomId,
          messageId: message.id,
          tracker: executionTracker!,
        )
      else if (message.hasThinkingText)
        StaticThinkingBlock(
          key: const ValueKey('static-thinking'),
          roomId: roomId,
          messageId: message.id,
          text: message.thinkingText,
        ),
      Text(
        'Assistant',
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: SoliplexSpacing.s1),
      // The surfaces of a run that ended with no reply, however it ended.
      if (hasTracker)
        A2uiSurfaceSlot(
          key: const ValueKey('a2ui-surfaces'),
          tracker: executionTracker!,
        ),
    ];
  }
}

/// Whether a tile reports how its run ended, given whether the run [answered]
/// with a reply or a surface. An answer speaks for a run that finished; a run
/// that failed or was cancelled may have stopped short of what it meant to
/// say, and one left out of the conversation is not known to the model, so
/// those are still reported beside the answer.
bool _reportsOutcome({
  required TerminalReason reason,
  required bool answered,
}) =>
    !answered || reason != TerminalReason.finished;

/// What the report affordance offers for a run that ended this way, or null
/// when it offers nothing.
///
/// Derived from the tile's own reason rather than stored, so it survives the
/// tile being scrolled out of the sliver's cache extent, a thread switch, a
/// history reload and a restart.
///
/// A `failed` tile belongs to a run that failed, and the registry attempts to
/// auto-file a failed run for the reasons it files, so a note often exists —
/// but the POST is best-effort and a tile replayed from history may predate any attempt, so
/// the label describes the affordance rather than a stored record, and the
/// dialog copes with finding nothing. Nothing is filed for `finished` at
/// all — but a run that ends saying nothing is a failure from the user's point
/// of view, and a common thing to report.
String? _reportLabel(TerminalReason reason) => switch (reason) {
      TerminalReason.failed => 'View or add a note',
      TerminalReason.finished => 'Report a problem',
      // The user stopped this themselves; there is nothing to tell them.
      TerminalReason.cancelled => null,
      // The run ended well.
      TerminalReason.leftOut => null,
    };

class _TerminalReasonBubble extends StatelessWidget {
  const _TerminalReasonBubble({
    required this.reason,
    this.errorDetail,
    required this.answered,
  });

  final TerminalReason reason;
  final String? errorDetail;

  /// Whether the run answered with a reply or a surface.
  final bool answered;

  @override
  Widget build(BuildContext context) {
    final (icon, label) = switch (reason) {
      TerminalReason.finished => (
          Icons.info_outline,
          'Run finished without a response',
        ),
      TerminalReason.failed => (
          Icons.error_outline,
          switch ((errorDetail, answered)) {
            (final detail?, _) when detail.trim().isNotEmpty =>
              'Run failed: $detail',
            // The reply or surface above it is the run's response.
            (_, true) => 'Run failed, no reason given',
            (_, false) => 'Run failed without a response',
          },
        ),
      TerminalReason.cancelled => (
          Icons.cancel_outlined,
          // The reply or surface above it is the run's response.
          answered ? 'Run cancelled' : 'Run cancelled without a response',
        ),
      TerminalReason.leftOut => (
          Icons.info_outline,
          "A newer message was sent without this reply, so the assistant "
              "didn't see it.",
        ),
    };
    return NoticeBubble(icon: icon, label: label);
  }
}
