import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_agent/soliplex_agent.dart' hide State;
import 'package:soliplex_logging/soliplex_logging.dart';

import '../../../../core/ui/confirm_dialog.dart';
import '../../execution_tracker.dart';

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
    this.messages = const [],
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

  /// The thread's messages, whose replies may place surfaces with an `a2ui`
  /// fence.
  final List<ChatMessage> messages;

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
  const A2uiScopeData({
    required this.store,
    required this.enabled,
    this.placedSurfaceIds = const {},
  });

  final A2uiSurfaceStore store;
  final ReadonlySignal<bool> enabled;

  /// The A2UI ids of the surfaces the thread's replies place with an `a2ui`
  /// fence. A band's slot leaves them to the reply that places them.
  final Set<String> placedSurfaceIds;

  @override
  bool operator ==(Object other) =>
      other is A2uiScopeData &&
      identical(other.store, store) &&
      identical(other.enabled, enabled) &&
      const SetEquality<String>().equals(
        other.placedSurfaceIds,
        placedSurfaceIds,
      );

  @override
  int get hashCode => Object.hash(
        store,
        enabled,
        const SetEquality<String>().hash(placedSurfaceIds),
      );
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
        data: A2uiScopeData(
          store: widget.store,
          enabled: widget.enabled,
          placedSurfaceIds: {
            for (final message in widget.messages)
              if (message
                  case TextMessage(user: ChatUser.assistant, :final text))
                ...a2uiPlacedSurfaceIds(text),
          },
        ),
        child: widget.child,
      );
}

/// Whether the surfaces below belong to a turn the user has moved past: they
/// stay on screen, but take no input.
///
/// A form the agent offered is answered by the user's next message, whether
/// they submitted it or typed a reply, so only the latest turn's surfaces
/// take input.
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

/// Marks markdown below as an agent's reply, whose `a2ui` fences place
/// surfaces. Anywhere else, such as a quoted source, a fence is only code.
class A2uiInlineSurfaces extends InheritedWidget {
  const A2uiInlineSurfaces({required super.child, super.key});

  /// Whether an `a2ui` fence at [context] places a surface.
  static bool allowed(BuildContext context) =>
      context.getInheritedWidgetOfExactType<A2uiInlineSurfaces>() != null;

  @override
  bool updateShouldNotify(A2uiInlineSurfaces oldWidget) => false;
}

class _A2uiScopeMarker extends InheritedWidget {
  const _A2uiScopeMarker({required this.data, required super.child});

  final A2uiScopeData data;

  @override
  bool updateShouldNotify(_A2uiScopeMarker oldWidget) => data != oldWidget.data;
}
