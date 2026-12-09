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
    required this.child,
    this.bands = const {},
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

  /// The subscription feeding [A2uiScope.store] from each band, by band.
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

  /// A reply of the slot's own run draws it.
  inReply,

  /// A later run's reply places it, and draws it there.
  moved,
}

/// Which surfaces each reply among the timeline's [tiles] places with an
/// `a2ui` fence, and where each surface is drawn.
///
/// A surface is drawn once, in the last run whose reply places it, or in the
/// slot of the run that showed it when no reply does. Each earlier placement
/// says it moved. Within the run that draws it, a fence draws it and the
/// band's slot leaves it to the fence. A reply placing an id before a later
/// run creates it breaks the surface-id contract, and both draw it.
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
      // A band only goes to a tile of its own run, so a tile with no run id
      // holds no band, and a reply's fences count as a run of their own.
      final run = message.runId ?? message.id;
      _runOrder.putIfAbsent(run, () => _runOrder.length);
      if (band != null) _runOfBand[band] = run;
      if (message case TextMessage(user: ChatUser.assistant, :final text)) {
        final surfaceIds = a2uiPlacedSurfaceIds(text).toSet();
        _replies[message.id] = (run: run, surfaceIds: surfaceIds);
        for (final surfaceId in surfaceIds) {
          (_fencingRuns[surfaceId] ??= {}).add(run);
        }
      }
    }
  }

  final Map<String, int> _runOrder = {};
  final Map<ExecutionTracker, String> _runOfBand = {};
  final Map<String, ({String run, Set<String> surfaceIds})> _replies = {};
  final Map<String, Set<String>> _fencingRuns = {};

  /// The nearest placements, or null when no [A2uiPlacedSurfaces] is above.
  static A2uiPlacedSurfaces? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<A2uiPlacedSurfaces>();

  /// The A2UI ids of the surfaces the reply [replyId] places. Only these
  /// fences draw a surface: the rest, such as a fence holding more than an
  /// id, stay code, as a band's slot reads them.
  Set<String> placedBy(String replyId) =>
      _replies[replyId]?.surfaceIds ?? const {};

  /// Where the slot of [band] leaves the surface whose A2UI id is
  /// [surfaceId].
  A2uiSlotPlacement atSlot(ExecutionTracker band, String surfaceId) {
    final run = _runOfBand[band];
    if (run == null) return A2uiSlotPlacement.drawn;
    if (_fencingRuns[surfaceId]?.contains(run) ?? false) {
      return A2uiSlotPlacement.inReply;
    }
    return _placedAfter(run, surfaceId)
        ? A2uiSlotPlacement.moved
        : A2uiSlotPlacement.drawn;
  }

  /// Whether a fence of the reply [replyId] leaves the surface [surfaceId]
  /// to a later run's reply.
  bool movedFromFence(String replyId, String surfaceId) {
    final run = _replies[replyId]?.run;
    return run != null && _placedAfter(run, surfaceId);
  }

  /// Whether a reply of a run after [run] places [surfaceId].
  bool _placedAfter(String run, String surfaceId) {
    final order = _runOrder[run]!;
    return _fencingRuns[surfaceId]
            ?.any((placing) => _runOrder[placing]! > order) ??
        false;
  }

  @override
  bool updateShouldNotify(A2uiPlacedSurfaces oldWidget) {
    const equality = DeepCollectionEquality();
    return !equality.equals(_runOrder, oldWidget._runOrder) ||
        !equality.equals(_runOfBand, oldWidget._runOfBand) ||
        !equality.equals(_replies, oldWidget._replies) ||
        !equality.equals(_fencingRuns, oldWidget._fencingRuns);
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

/// Marks markdown below as the agent's reply [messageId], whose `a2ui`
/// fences place the surfaces [A2uiPlacedSurfaces.placedBy] names. Anywhere
/// else, such as a quoted source, a fence is only code.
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
