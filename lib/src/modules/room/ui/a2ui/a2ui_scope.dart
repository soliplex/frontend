import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_agent/soliplex_agent.dart' hide State;
import 'package:soliplex_logging/soliplex_logging.dart';

import '../../../../core/ui/confirm_dialog.dart';
import '../../execution_tracker.dart';
import '../../lay_out_timeline.dart';

final Logger _logger = LogManager.instance.getLogger('soliplex.a2ui_scope');

/// What the A2UI surfaces of the thread on screen need from the room: the
/// [store] their state lives in, whether they take input now ([enabled]),
/// where a user's action goes ([onAction]), the addresses their `openUrl`
/// actions ask to open ([urlsToOpen]), and what opens one the user confirms
/// ([openUrl]).
///
/// Feeds [store] every surface the thread's [bands] hold, so a surface a
/// reply places is there to draw even when the tile of the band that showed
/// it has not been built.
///
/// A tile below draws its surfaces only under a scope, so a timeline built
/// without one, as a test or a mockup builds it, draws none.
class A2uiScope extends StatefulWidget {
  const A2uiScope({
    required this.store,
    required this.enabled,
    required this.onAction,
    required this.urlsToOpen,
    required this.openUrl,
    required this.bands,
    required this.child,
    super.key,
  });

  final A2uiSurfaceStore store;
  final ReadonlySignal<bool> enabled;

  /// Called with each action taken on [store]'s surfaces while [enabled].
  final void Function(A2uiSurfaceAction action) onAction;

  /// The addresses the `openUrl` actions on [store]'s surfaces ask to open.
  /// Each is shown whole and goes to [openUrl] only when the user confirms:
  /// an agent can build one from what was typed into a surface, obscured
  /// fields included.
  final Stream<Uri> urlsToOpen;

  /// Opens an address from [urlsToOpen] the user confirmed.
  final Future<void> Function(Uri url) openUrl;

  /// The thread's bands, whose surface activities feed [store].
  final Map<String, ExecutionTracker> bands;

  final Widget child;

  /// The nearest scope's store and input state, or null outside a scope.
  static A2uiScopeData? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_A2uiScopeMarker>()?.data;

  @override
  State<A2uiScope> createState() => _A2uiScopeState();
}

/// What [A2uiScope.maybeOf] answers.
@immutable
class A2uiScopeData {
  const A2uiScopeData({required this.store, required this.enabled});

  final A2uiSurfaceStore store;
  final ReadonlySignal<bool> enabled;

  /// Whether a surface drawn at [context] takes input: the thread is not
  /// running a reply ([enabled]) and [context] is not in a turn the user has
  /// moved past ([A2uiReadOnly]). Read inside a `Watch`, it updates when a
  /// run starts or ends.
  bool takesInput(BuildContext context) =>
      enabled.value && !A2uiReadOnly.of(context);

  /// Whether a surface placed at [context] can still arrive: the thread is
  /// running a reply ([enabled] is false) and [context] is in that reply's
  /// turn, the only turn a run in progress writes to. Read inside a `Watch`,
  /// it updates when the run ends.
  bool awaitsSurfaces(BuildContext context) =>
      !enabled.value && !A2uiReadOnly.of(context);

  @override
  bool operator ==(Object other) =>
      other is A2uiScopeData &&
      identical(other.store, store) &&
      identical(other.enabled, enabled);

  @override
  int get hashCode => Object.hash(store, enabled);
}

class _A2uiScopeState extends State<A2uiScope> {
  StreamSubscription<A2uiSurfaceAction>? _actions;
  StreamSubscription<Uri>? _urls;

  /// What stops each band feeding [A2uiScope.store], by band.
  final Map<ExecutionTracker, void Function()> _feeds = {};

  @override
  void initState() {
    super.initState();
    _listen();
    _listenForUrls();
    _feedBands();
  }

  @override
  void didUpdateWidget(A2uiScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      unawaited(_actions?.cancel());
      _listen();
      _unfeedAll();
    }
    if (!identical(oldWidget.urlsToOpen, widget.urlsToOpen)) {
      unawaited(_urls?.cancel());
      _listenForUrls();
    }
    _feedBands();
  }

  void _feedBands() {
    final bands = widget.bands.values.toSet();
    for (final band in _feeds.keys.toList()) {
      if (!bands.contains(band)) _feeds.remove(band)!();
    }
    final store = widget.store;
    for (final band in bands) {
      _feeds.putIfAbsent(
        band,
        () => band.activities.subscribe((records) {
          for (final record in records) {
            if (record.activityType == a2uiSurfaceActivityType) {
              store.apply(record.messageId, record.content);
            }
          }
        }),
      );
    }
  }

  void _unfeedAll() {
    for (final unsubscribe in _feeds.values) {
      unsubscribe();
    }
    _feeds.clear();
  }

  void _listen() {
    _actions = widget.store.actions.listen((action) {
      // The views take no input while disabled, so this only stops an
      // action already on its way when a run started.
      if (widget.enabled.value) {
        widget.onAction(action);
        return;
      }
      // The action's name is the agent's label for it; the values the user
      // entered are in its context and userMessage, which stay out.
      _logger.info(
        'A2UI action dropped while a run is in progress',
        attributes: {
          'messageId': action.messageId,
          'action': action.userAction['name'],
        },
      );
    });
  }

  void _listenForUrls() {
    _urls = widget.urlsToOpen.listen((url) => unawaited(_confirmOpen(url)));
  }

  Future<void> _confirmOpen(Uri url) async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Open this address?',
      message: '$url\n\n'
          'Everything in this address, which can include what you typed, '
          'goes to whatever site or app opens it.',
      confirmLabel: 'Open',
    );
    // A cancel is the user's own choice, so it is left unlogged.
    if (confirmed) unawaited(widget.openUrl(url));
  }

  @override
  void dispose() {
    unawaited(_actions?.cancel());
    unawaited(_urls?.cancel());
    _unfeedAll();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _A2uiScopeMarker(
        data: A2uiScopeData(store: widget.store, enabled: widget.enabled),
        child: widget.child,
      );
}

/// Where a slot leaves a surface its band shows.
enum A2uiSlotPlacement {
  /// The slot draws it: no reply of its run or a later one places it.
  drawn,

  /// A reply of the slot's own run places it, so the slot leaves it to that
  /// reply's fence.
  inReply,

  /// No reply of the slot's own run places it, and a later run's reply draws
  /// it.
  moved,
}

/// Where each `a2ui` fence among the timeline's [tiles] places a surface, and
/// which one draws it.
///
/// A surface is drawn once: at the first placement of the last run whose
/// reply places it, or in the slot of the run that showed it when no reply
/// does. Every other placement says it moved, and a band's slot leaves to
/// the fences a surface a reply of its own run places. A reply placing an id
/// before a later run creates it breaks the surface-id contract: when no
/// reply of the creating run or a later one places it too, both draw it.
///
/// [tiles] are the ones a timeline shows, the reply still streaming
/// included, so a placement changes as a fence closes.
class A2uiPlacedSurfaces extends InheritedWidget {
  A2uiPlacedSurfaces({
    required List<RenderedTile> tiles,
    required super.child,
    super.key,
  }) {
    for (final (:message, :band, besideReply: _) in tiles) {
      // A tile with no run id, and any band it holds, stands as a run of its
      // own.
      final run = message.runId ?? message.id;
      _runOrder.putIfAbsent(run, () => _runOrder.length);
      if (band != null) _runOfBand[band] = run;
      if (message case TextMessage(user: ChatUser.assistant, :final text)) {
        final surfaceIds = a2uiPlacedSurfaceIds(text);
        _runOfReply[message.id] = run;
        _placedByReply[message.id] = surfaceIds;
        for (final (index, surfaceId) in surfaceIds.indexed) {
          (_fencingRuns[surfaceId] ??= {}).add(run);
          final drawing = _drawnAt[surfaceId];
          if (drawing == null ||
              _runOrder[run]! > _orderOfReply(drawing.replyId)) {
            _drawnAt[surfaceId] = (replyId: message.id, index: index);
          }
        }
      }
    }
  }

  final Map<String, int> _runOrder = {};
  final Map<ExecutionTracker, String> _runOfBand = {};
  final Map<String, String> _runOfReply = {};
  final Map<String, List<String>> _placedByReply = {};
  final Map<String, Set<String>> _fencingRuns = {};

  /// The placement that draws each surface, by its A2UI id.
  final Map<String, ({String replyId, int index})> _drawnAt = {};

  /// Where the run of the reply [replyId] stands among the runs.
  int _orderOfReply(String replyId) => _runOrder[_runOfReply[replyId]]!;

  /// The nearest placements, or null when no [A2uiPlacedSurfaces] is above.
  static A2uiPlacedSurfaces? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<A2uiPlacedSurfaces>();

  /// The A2UI id of the surface the [index]th placement of the reply
  /// [replyId] places, in the order [a2uiPlacedSurfaceIds] reads them, or
  /// null when it has no such placement.
  String? surfaceIdAt(String replyId, int index) =>
      _placedByReply[replyId]?.elementAtOrNull(index);

  /// Whether the [index]th placement of the reply [replyId] leaves its
  /// surface to another placement, which draws it.
  bool movedFromFence(String replyId, int index) =>
      _drawnAt[surfaceIdAt(replyId, index)] != (replyId: replyId, index: index);

  /// Where the slot of [band] leaves the surface whose A2UI id is
  /// [surfaceId].
  A2uiSlotPlacement atSlot(ExecutionTracker band, String surfaceId) {
    final run = _runOfBand[band];
    if (run == null) return A2uiSlotPlacement.drawn;
    if (_fencingRuns[surfaceId]?.contains(run) ?? false) {
      return A2uiSlotPlacement.inReply;
    }
    final drawing = _drawnAt[surfaceId];
    return drawing != null && _orderOfReply(drawing.replyId) > _runOrder[run]!
        ? A2uiSlotPlacement.moved
        : A2uiSlotPlacement.drawn;
  }

  @override
  bool updateShouldNotify(A2uiPlacedSurfaces oldWidget) {
    const equality = DeepCollectionEquality();
    return !equality.equals(_runOrder, oldWidget._runOrder) ||
        !equality.equals(_runOfBand, oldWidget._runOfBand) ||
        !equality.equals(_runOfReply, oldWidget._runOfReply) ||
        !equality.equals(_placedByReply, oldWidget._placedByReply);
  }
}

/// Whether the surfaces below belong to a turn the user has moved past: they
/// stay on screen, but take no input.
///
/// A form the agent offered is answered by the user's next message, whether
/// they submitted it or typed a reply, so only the surfaces drawn in the
/// latest turn take input, an earlier turn's surface included when the
/// latest turn's reply places it again.
class A2uiReadOnly extends InheritedWidget {
  const A2uiReadOnly({required this.readOnly, required super.child, super.key});

  final bool readOnly;

  /// The nearest [readOnly], or false when none is above.
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<A2uiReadOnly>()?.readOnly ??
      false;

  @override
  bool updateShouldNotify(A2uiReadOnly oldWidget) =>
      readOnly != oldWidget.readOnly;
}

/// Marks markdown below as the agent's reply [messageId], so the fences
/// [a2uiMarkedReply] marks in it find their placements.
class A2uiInlineSurfaces extends InheritedWidget {
  const A2uiInlineSurfaces({
    required this.messageId,
    required super.child,
    super.key,
  });

  final String messageId;

  /// The reply at [context], or null outside one.
  static A2uiInlineSurfaces? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<A2uiInlineSurfaces>();

  @override
  bool updateShouldNotify(A2uiInlineSurfaces oldWidget) =>
      messageId != oldWidget.messageId;
}

class _A2uiScopeMarker extends InheritedWidget {
  const _A2uiScopeMarker({required this.data, required super.child});

  final A2uiScopeData data;

  @override
  bool updateShouldNotify(_A2uiScopeMarker oldWidget) => data != oldWidget.data;
}
