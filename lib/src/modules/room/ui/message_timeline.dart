import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:soliplex_agent/soliplex_agent.dart' hide State;
import 'package:soliplex_logging/soliplex_logging.dart';

import '../../../shared/local_time_format.dart' show isSameCalendarDay;
import '../lay_out_timeline.dart';
import '../citation_markers.dart';
import '../execution_tracker.dart';
import '../message_timestamp_format.dart';

import '../run_id_resolver.dart';
import '../source_references_resolver.dart';
import '../unread_boundary.dart';
import 'a2ui/a2ui_scope.dart';
import 'day_divider.dart';
import 'message_tile.dart';
import 'scroll/anchored_scroll_controller.dart';
import 'scroll/scroll_to_bottom.dart';
import 'unread_divider.dart';
import 'package:soliplex_design/soliplex_design.dart';

class MessageTimeline extends StatefulWidget {
  const MessageTimeline({
    super.key,
    required this.roomId,
    required this.messages,
    required this.messageStates,
    this.unreadBoundary = const BoundaryPending(),
    this.mayLackLatest = false,
    this.streamingState,
    this.executionTrackers = const {},
    this.runOutcomes = const {},
    this.activeRunId,
    this.onFeedbackSubmit,
    this.onReportRun,
    this.onInspect,
    this.onShowChunkVisualization,
  });

  final String roomId;
  final List<ChatMessage> messages;
  final Map<String, MessageState> messageStates;

  /// The read boundary for the open thread. The divider/scroll wait until it
  /// resolves so a not-yet-loaded null is not mistaken for "caught up".
  final UnreadBoundary unreadBoundary;

  /// Whether a load may still add newer messages to [messages].
  final bool mayLackLatest;
  final StreamingState? streamingState;
  final Map<String, ExecutionTracker> executionTrackers;

  /// How each run that may have nothing to show for itself ended, keyed by run
  /// id. A run whose every message was left out still has work to render.
  final Map<String, NoResponseTile> runOutcomes;

  /// The run in flight, which is not owed a tile saying it never answered.
  final String? activeRunId;
  final void Function(String runId, FeedbackType feedback, String? reason)?
      onFeedbackSubmit;
  final void Function(String runId)? onReportRun;
  final void Function(String runId)? onInspect;
  final void Function(SourceReference)? onShowChunkVisualization;

  @override
  State<MessageTimeline> createState() => _MessageTimelineState();
}

final Logger _logger =
    LogManager.instance.getLogger('soliplex_frontend.message_timeline');

class _MessageTimelineState extends State<MessageTimeline> {
  late final AnchoredScrollController _scrollController;
  late final ScrollToBottomController _scrollToBottomController;

  final Map<String, GlobalKey> _messageKeys = {};
  String? _lastUserMessageId;
  bool _needsInitialScroll = true;

  /// The frozen first-unread message id, set by [_evaluateUnread]. Drives
  /// both the divider and the one-time unread scroll. Stays fixed for the life
  /// of this timeline so live messages don't move it.
  String? _frozenFirstUnreadId;
  bool _unreadEvaluated = false;

  /// Gap left above a message when it is revealed at the top of the viewport.
  static const _revealTopGap = 8.0;

  /// Viewport height from the previous layout pass. Compared in
  /// [_maybeStickToBottomOnShrink] to detect the viewport shrinking when the
  /// on-screen keyboard opens: the Scaffold consumes the keyboard inset and
  /// hands the body a shorter constraint (the inset itself is stripped before
  /// it reaches here). Null until the first layout.
  double? _lastViewportHeight;

  /// Distance from the bottom within which the list counts as "resting at the
  /// bottom" for keyboard re-pinning. Mirrors the scroll-to-bottom button's
  /// near-bottom band so the two agree on what "at the bottom" means.
  static const _bottomStickThreshold = 100.0;

  Map<String, List<SourceReference>> _sourceReferencesMap = const {};
  Map<String, int> _threadCitationNumbers = const {};

  @override
  void initState() {
    super.initState();
    _scrollController = AnchoredScrollController();
    _scrollToBottomController = ScrollToBottomController();
    _scrollController.addListener(_onScroll);
    _recomputeMaps();
  }

  @override
  void didUpdateWidget(MessageTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (widget.messages != oldWidget.messages ||
        widget.messageStates != oldWidget.messageStates) {
      _recomputeMaps();
    }

    final lastUserMsg = _findLastUserMessage(widget.messages);
    if (lastUserMsg != null && lastUserMsg.id != _lastUserMessageId) {
      _lastUserMessageId = lastUserMsg.id;
      _needsInitialScroll = false;
      _pinMessageAtTop(lastUserMsg.id, attempt: 1, jumpedTo: null);
    }
  }

  /// The tiles this thread shows, the band each one renders, and the bands
  /// that found no tile.
  ///
  /// One decision, taken in one place, so that what the timeline shows and
  /// what each tile renders cannot drift apart.
  TimelineLayout _layOut() => layOutTimeline(
        messages: widget.messages,
        bands: widget.executionTrackers,
        outcomes: widget.runOutcomes,
        streaming: widget.streamingState,
        activeRunId: widget.activeRunId,
      );

  /// Bands already reported as dropped. The timeline rebuilds on every
  /// streaming delta, and a report per rebuild would bury the one record that
  /// says a run's work vanished.
  final Set<String> _reportedDrops = {};

  void _reportNewDrops(List<DroppedBand> dropped) {
    for (final (:band, :runId, :entries, :tile) in dropped) {
      if (!_reportedDrops.add(band)) continue;
      final where = switch (tile) {
        null => 'has no tile to render on',
        final tile => 'would be the second on tile $tile',
      };
      _logger.warning(
        'Execution band $band $where; dropping it '
        '($entries entries, run ${runId ?? "unknown"})',
        attributes: {
          'band': band,
          if (tile != null) 'tile': tile,
          'entries': entries,
          'runId': runId,
        },
      );
    }
  }

  void _recomputeMaps() {
    _sourceReferencesMap =
        buildSourceReferencesMap(widget.messages, widget.messageStates);
    // From the source lists the tiles show only, so every number names a badge
    // in one of them.
    _threadCitationNumbers = threadCitationNumbers(_sourceReferencesMap.values);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _scrollToBottomController.dispose();
    super.dispose();
  }

  TextMessage? _findLastUserMessage(List<ChatMessage> messages) {
    for (var i = messages.length - 1; i >= 0; i--) {
      final m = messages[i];
      if (m is TextMessage && m.user == ChatUser.user) return m;
    }
    return null;
  }

  /// Most frames [_pinMessageAtTop] spends trying to pin the question. Each
  /// jump normally either corrects the extent or reaches the true end, which
  /// ends the search; this caps it if the extent keeps changing without the
  /// question ever being pinned.
  static const _pinAttemptLimit = 20;

  /// Pins [messageId]'s tile at the top of the viewport, so the reply streams
  /// below it.
  ///
  /// When the tile is not laid out, jumps to the end to build it and looks
  /// again next frame. A lazily built list only estimates its extent from the
  /// tiles it has built, so a jump from far above the end can land past the
  /// real end, or short of it; each jump on a later frame targets the extent
  /// the previous layout corrected. [jumpedTo] is the extent the previous
  /// attempt jumped to: resting there with the extent unchanged means the
  /// list is at its true end, and a tile still not laid out will not be.
  ///
  /// Never pins from past the end. On the web, the accessibility tree's DOM
  /// scroll container cannot sit past the end, and when the browser clamps it
  /// the engine reports the clamped offset back as a jump. That jump cancels
  /// the pin's scroll before the anchor lengthens the list, leaving the
  /// question below the fold. Jumping to the end first and pinning next frame
  /// avoids the race.
  void _pinMessageAtTop(
    String messageId, {
    required int attempt,
    required double? jumpedTo,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      // A newer question owns the pin now.
      if (messageId != _lastUserMessageId) return;
      final position = _scrollController.position;
      final end = position.maxScrollExtent;
      final pastEnd = position.pixels > end;
      if (!pastEnd && _tryPinAtTop(messageId)) return;
      if (end == jumpedTo && position.pixels == end) {
        _logger.warning(
          'Sent message $messageId is not laid out at the end of the list; '
          'leaving it unpinned',
          attributes: {
            'messageId': messageId,
            'attempts': attempt,
            'pixels': position.pixels,
            'maxScrollExtent': end,
          },
        );
        return;
      }
      if (attempt == _pinAttemptLimit) {
        _logger.warning(
          'Sent message $messageId was not pinned after $attempt frames; '
          'leaving it unpinned',
          attributes: {
            'messageId': messageId,
            'attempts': attempt,
            'pixels': position.pixels,
            'maxScrollExtent': end,
            'pastEnd': pastEnd,
          },
        );
        return;
      }
      _scrollController.jumpTo(end);
      _pinMessageAtTop(messageId, attempt: attempt + 1, jumpedTo: end);
    });
  }

  /// Scroll offset that places [messageId]'s tile at the top of the viewport,
  /// or null if the tile is not laid out yet.
  double? _revealTopOffset(String messageId) {
    final key = _messageKeys[messageId];
    if (key?.currentContext == null) return null;
    final renderObject = key!.currentContext!.findRenderObject();
    if (renderObject == null) return null;
    final viewport = RenderAbstractViewport.of(renderObject);
    return viewport.getOffsetToReveal(renderObject, 0.0).offset - _revealTopGap;
  }

  bool _tryPinAtTop(String messageId) {
    final target = _revealTopOffset(messageId);
    if (target == null) return false;
    _scrollController.setAnchor(target);
    // Left unrecorded if cut short: a user scrolling during the animation
    // stops it too, and that is not a failure.
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
    return true;
  }

  /// Jumps to the bottom on the next frame. For callers with no anchor set,
  /// where [ScrollPosition.maxScrollExtent] is already the true content bottom
  /// so a single jump lands correctly — the one-time initial scroll. When an
  /// anchor is (or was just) in play, use [_scrollToContentBottom], which
  /// absorbs the extra layout pass the anchor-expanded extent needs to collapse.
  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
    });
  }

  /// Jumps to the true end of the content, compensating for the one-frame lag
  /// before a just-cleared anchor takes effect.
  ///
  /// Precondition: call only immediately after
  /// [AnchoredScrollController.clearAnchor]. The two jumps exist solely to
  /// absorb that lag; without a preceding clear, prefer the single
  /// [_scrollToBottom].
  ///
  /// While set, the anchor expands [ScrollPosition.maxScrollExtent] past the
  /// natural content so a pinned message can rest at the viewport top. Clearing
  /// it reverts the extent, but only on the *next* layout pass. So the first
  /// post-frame jump still targets the anchor-expanded extent and would land
  /// back at the pin (question at top, reply's tail below the fold); the second
  /// jump, one frame later, targets the reconciled extent and lands on the real
  /// content bottom — the end of the latest reply.
  void _scrollToContentBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scrollController.hasClients) return;
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      });
    });
  }

  /// Re-pins the list to the bottom when the viewport shrinks while the list
  /// is already resting at the bottom (within [_bottomStickThreshold]). The
  /// motivating case is the on-screen keyboard opening: the Scaffold reflows
  /// the body shorter, but the scroll offset would otherwise stay put and let
  /// the newest message slide below the fold. The trigger is the shrink
  /// itself, not the keyboard specifically — any Column sibling that claims
  /// space (e.g. the reconnect banner appearing) shrinks the viewport too, and
  /// re-pinning then is consistent with the near-bottom band the
  /// scroll-to-bottom button already uses. A user who has scrolled meaningfully
  /// up to read history (outside the band) is left in place. A no-op when the
  /// viewport grows or is unchanged — and therefore on desktop, where no
  /// keyboard ever shrinks it.
  ///
  /// Two rest positions count as "show me the latest message when the keyboard
  /// opens":
  ///
  /// 1. Within [_bottomStickThreshold] of the bottom — a caught-up thread.
  /// 2. Still parked on the freshly-sent exchange (the list is at the
  ///    controller's [AnchoredScrollController.anchorOffset]), where the
  ///    question sits at the top and a tall question + reply leaves the rest
  ///    position *above* the bottom band. Without this the band guard bails and
  ///    the reply hides behind the keyboard — the reported bug.
  ///
  /// A user who scrolled up to read history matches neither (no pin, outside the
  /// band) and is left in place, as before.
  ///
  /// The anchor that pins the question at the top expands [maxScrollExtent]
  /// beyond the content, so a plain jump-to-max would re-pin the question and
  /// leave the reply's tail behind the keyboard. Clearing the anchor first makes
  /// the bottom we re-pin to the true end of the latest message. The clear is a
  /// no-op when no anchor is set, so the caught-up case is unaffected.
  void _maybeStickToBottomOnShrink(double viewportHeight) {
    final previous = _lastViewportHeight;
    _lastViewportHeight = viewportHeight;
    if (previous == null || viewportHeight >= previous) return;
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    // pos.pixels and pos.maxScrollExtent are from the previous frame —
    // not yet reconciled to the shrunk viewport.
    final atBottom = pos.maxScrollExtent - pos.pixels < _bottomStickThreshold;
    final pinnedTop = _scrollController.anchorOffset;
    final restingOnPin = pinnedTop != null &&
        (pos.pixels - pinnedTop).abs() < _bottomStickThreshold;
    if (!atBottom && !restingOnPin) return;
    _scrollController.clearAnchor();
    _scrollToContentBottom();
  }

  void _scrollToUnread(String firstUnreadId, String? anchorId) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      if (_revealDividerAtTop(firstUnreadId)) {
        _nudgeToShowAnchor(firstUnreadId, anchorId);
        return;
      }
      // Divider off-screen: jump to the bottom to lay out the (recent) reply,
      // then retry.
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scrollController.hasClients) return;
        if (_revealDividerAtTop(firstUnreadId)) {
          _nudgeToShowAnchor(firstUnreadId, anchorId);
        }
      });
    });
  }

  /// Freezes the unread boundary and performs the one-time unread scroll the
  /// first time the boundary is resolved. Finding nothing unread is final only
  /// once the thread's latest messages are held: a load may add the unread
  /// ones. Idempotent: once evaluated it never re-fires, so live-arriving
  /// messages neither move the divider nor yank the viewport.
  void _evaluateUnread(List<RenderedTile> tiles) {
    if (_unreadEvaluated) return;
    final boundary = widget.unreadBoundary;
    if (boundary is! BoundaryResolved) return;
    _frozenFirstUnreadId = firstUnreadMessageId(tiles, boundary.anchorId);
    _unreadEvaluated = _frozenFirstUnreadId != null || !widget.mayLackLatest;
    if (widget.streamingState == null && _frozenFirstUnreadId != null) {
      _scrollToUnread(_frozenFirstUnreadId!, boundary.anchorId);
    }
  }

  /// Jumps so the divider sits at the top of the viewport. Returns false if the
  /// divider tile isn't laid out yet (caller retries after a layout pass).
  ///
  /// Revealing the divider at the top is also what makes the *preceding* anchor
  /// message measurable: it then sits within the leading cache extent, so
  /// [_nudgeToShowAnchor] (next frame) can read its offset. Measuring the anchor
  /// from the bottom, where it is off-screen above a tall reply, returns null.
  bool _revealDividerAtTop(String firstUnreadId) {
    final dividerTop = _revealTopOffset(firstUnreadId);
    if (dividerTop == null) return false;
    _scrollController.jumpTo(
        dividerTop.clamp(0.0, _scrollController.position.maxScrollExtent));
    return true;
  }

  /// With the divider at the top, the preceding anchor message is laid out, so
  /// nudge up to show it above the divider — bounded to a third of the viewport
  /// so the divider stays visible even for a tall anchor (see
  /// [unreadScrollOffset]). Keeps the divider at the top if the anchor still
  /// can't be measured.
  void _nudgeToShowAnchor(String firstUnreadId, String? anchorId) {
    if (anchorId == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      final dividerTop = _revealTopOffset(firstUnreadId);
      final anchorTop = _revealTopOffset(anchorId);
      if (dividerTop == null || anchorTop == null) return;
      final target = unreadScrollOffset(
        anchorTop: anchorTop,
        dividerTop: dividerTop,
        contextBudget: _scrollController.position.viewportDimension / 3,
      );
      _scrollController.jumpTo(
          target.clamp(0.0, _scrollController.position.maxScrollExtent));
    });
  }

  void _onScroll() {
    _scrollToBottomController.updateScrollPosition(_scrollController);
  }

  void _onScrollToBottom() {
    _scrollController.clearAnchor();
    _scrollController.animateTo(
      _scrollController.position.maxScrollExtent,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
    _scrollToBottomController.hide();
  }

  GlobalKey _keyFor(String id) {
    return _messageKeys.putIfAbsent(id, () => GlobalKey());
  }

  Key _tileKey(ChatMessage message) => message is LoadingMessage
      ? const ValueKey('loading')
      : _keyFor(message.id);

  @override
  Widget build(BuildContext context) {
    final (:tiles, :dropped) = _layOut();
    _reportNewDrops(dropped);
    final displayMessages = [for (final tile in tiles) tile.message];
    // Pruned against the tiles shown rather than the committed messages: the
    // streaming reply is shown before it commits, and dropping its key would
    // remount its tile on every delta.
    final shownIds = {for (final message in displayMessages) message.id};
    _messageKeys.removeWhere((id, _) => !shownIds.contains(id));

    _evaluateUnread(tiles);

    // Messages with no known time yet — the streaming assistant reply and the
    // optimistic user echo, both effectively "now" — group under the current
    // day for the divider boundary (their captions are omitted until a server
    // time arrives). Computed once per build so grouping is stable across
    // items; UTC to match the backend-sourced createdAt values it stands in for.
    final dayFallback = DateTime.timestamp();

    if (_needsInitialScroll) {
      _lastUserMessageId = _findLastUserMessage(widget.messages)?.id;
      // Defer the one-time initial scroll until we know where to land: follow a
      // streaming run to the bottom right away, otherwise wait for the unread
      // boundary to resolve so a caught-up thread lands at the bottom and an
      // unread one is taken to its divider by _evaluateUnread. Acting before the
      // boundary resolves would land at the bottom and then jump once the disk
      // load resolves after the first build.
      if (widget.streamingState != null) {
        _needsInitialScroll = false;
        _scrollToBottom();
      } else if (widget.unreadBoundary is BoundaryResolved) {
        _needsInitialScroll = false;
        if (_frozenFirstUnreadId == null) _scrollToBottom();
      }
    }

    // The one message the run is streaming into, if any. AwaitingText
    // contributes no id because `layOutTimeline` renders that phase as a
    // LoadingMessage rather than an empty TextMessage.
    final streamingMessageId = switch (widget.streamingState) {
      TextStreaming(:final messageId) => messageId,
      AwaitingText() => null,
      null => null,
    };

    final streamingPhase = widget.streamingState != null
        ? switch (widget.streamingState!) {
            AwaitingText(:final currentPhase) => currentPhase,
            TextStreaming(:final currentPhase) => currentPhase,
          }
        : null;

    final lastUserIndex = tiles.lastIndexWhere(
      (tile) => tile.message.user == ChatUser.user,
    );

    final timeline = LayoutBuilder(
      builder: (context, constraints) {
        // The viewport height drops when the keyboard opens (the Scaffold
        // reflows the body shorter); keep the latest message pinned above the
        // input bar when it does.
        _maybeStickToBottomOnShrink(constraints.maxHeight);
        return Stack(
          children: [
            SelectionArea(
              child: CustomScrollView(
                controller: _scrollController,
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.all(SoliplexSpacing.s4),
                    sliver: SliverList.builder(
                      itemCount: tiles.length,
                      // Matches a tile to its element by key, not position, so
                      // the loading tile keeps its state when a tile above it
                      // comes or goes.
                      findChildIndexCallback: (key) {
                        final index = tiles.indexWhere(
                          (tile) => _tileKey(tile.message) == key,
                        );
                        return index < 0 ? null : index;
                      },
                      itemBuilder: (context, index) {
                        final entry = tiles[index];
                        // A turn the user has moved past keeps its surfaces
                        // on screen but takes no input on them.
                        final readOnly = index < lastUserIndex;
                        final message = entry.message;
                        final isLastItem = index == displayMessages.length - 1;
                        // The loading tile and the reply's tile carry different
                        // keys, so a band moving from one to the other mounts
                        // fresh widgets except its ExecutionTimeline, which its
                        // global key moves; what the reader opened on the band
                        // crosses over through MessageExpansions.forBand.
                        final tile = A2uiReadOnly(
                          readOnly: readOnly,
                          child: MessageTile(
                            roomId: widget.roomId,
                            message: message,
                            runId: resolveRunId(message, widget.messageStates),
                            sourceReferences: _sourceReferencesMap[message.id],
                            threadCitationNumbers: _threadCitationNumbers,
                            onFeedbackSubmit: widget.onFeedbackSubmit,
                            onReportRun: widget.onReportRun,
                            besideReply: entry.besideReply,
                            onInspect: widget.onInspect,
                            onShowChunkVisualization:
                                widget.onShowChunkVisualization,
                            executionTracker: entry.band,
                            streamingPhase: isLastItem ? streamingPhase : null,
                            isStreaming: message.id == streamingMessageId,
                          ),
                        );
                        final startsNewDay = index == 0 ||
                            !isSameCalendarDay(
                              message.createdAt ?? dayFallback,
                              displayMessages[index - 1].createdAt ??
                                  dayFallback,
                            );
                        final showUnread = message.id == _frozenFirstUnreadId;
                        final leading = <Widget>[
                          if (startsNewDay)
                            DayDivider(
                              label: formatDayDivider(
                                message.createdAt ?? dayFallback,
                              ),
                            ),
                          if (showUnread) const UnreadDivider(),
                        ];
                        return Padding(
                          key: _tileKey(message),
                          padding:
                              const EdgeInsets.only(bottom: SoliplexSpacing.s4),
                          child: leading.isEmpty
                              ? tile
                              : Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [...leading, tile],
                                ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              right: SoliplexSpacing.s4,
              bottom: SoliplexSpacing.s4,
              child: ScrollToBottomButton(
                controller: _scrollToBottomController,
                onPressed: _onScrollToBottom,
              ),
            ),
          ],
        );
      },
    );
    return A2uiPlacedSurfaces(tiles: tiles, child: timeline);
  }
}
