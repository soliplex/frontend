import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';

/// What the A2UI surfaces of the thread on screen need from the room: the
/// [store] their state lives in, whether they take input now ([enabled]),
/// and where a user's action goes ([onAction]).
///
/// A tile below draws its surfaces only under a scope, so a timeline built
/// without one, as a test or a mockup builds it, draws none.
class A2uiScope extends StatefulWidget {
  const A2uiScope({
    required this.store,
    required this.enabled,
    required this.onAction,
    required this.child,
    super.key,
  });

  final A2uiSurfaceStore store;
  final ReadonlySignal<bool> enabled;

  /// Called with each action taken on [store]'s surfaces while [enabled].
  final void Function(A2uiSurfaceAction action) onAction;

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

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(A2uiScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      unawaited(_actions?.cancel());
      _listen();
    }
  }

  void _listen() {
    _actions = widget.store.actions.listen((action) {
      // The views take no input while disabled, so this only stops an
      // action already on its way when a run started.
      if (widget.enabled.value) widget.onAction(action);
    });
  }

  @override
  void dispose() {
    unawaited(_actions?.cancel());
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
