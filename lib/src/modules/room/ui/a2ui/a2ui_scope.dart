import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../../../../core/ui/confirm_dialog.dart';

final Logger _logger = LogManager.instance.getLogger('soliplex.a2ui_scope');

/// What the A2UI surfaces of the thread on screen need from the room: the
/// [store] their state lives in, whether they take input now ([enabled]),
/// where a user's action goes ([onAction]), the addresses their `openUrl`
/// actions ask to open ([urlsToOpen]), and what opens one the user confirms
/// ([openUrl]).
///
/// An `A2uiSurfaceSlot` below draws nothing outside a scope, so a timeline
/// built without one, as a test or a mockup builds it, draws no surfaces.
class A2uiScope extends StatefulWidget {
  const A2uiScope({
    required this.store,
    required this.enabled,
    required this.onAction,
    required this.urlsToOpen,
    required this.openUrl,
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

  @override
  void initState() {
    super.initState();
    _listen();
    _listenForUrls();
  }

  @override
  void didUpdateWidget(A2uiScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      unawaited(_actions?.cancel());
      _listen();
    }
    if (!identical(oldWidget.urlsToOpen, widget.urlsToOpen)) {
      unawaited(_urls?.cancel());
      _listenForUrls();
    }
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
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _A2uiScopeMarker(
        data: A2uiScopeData(store: widget.store, enabled: widget.enabled),
        child: widget.child,
      );
}

class _A2uiScopeMarker extends InheritedWidget {
  const _A2uiScopeMarker({required this.data, required super.child});

  final A2uiScopeData data;

  @override
  bool updateShouldNotify(_A2uiScopeMarker oldWidget) => data != oldWidget.data;
}
