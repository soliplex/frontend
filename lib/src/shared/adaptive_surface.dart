import 'package:flutter/material.dart';
import 'package:soliplex_design/soliplex_design.dart';

/// Whether the window is wide enough for [presentAdaptively] to show a
/// dialog. Subscribes [context] to the window's size.
bool presentsAsDialog(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= SoliplexBreakpoints.tablet;

/// Shows a viewer the way the window has room for: as a dialog at
/// [SoliplexBreakpoints.tablet] width and wider, as a page of its own below
/// it. [fillWindow] shows a page at any width.
///
/// [build] is told which it is building for, so it can frame itself: a
/// dialog brings its own size and close control, a page its own scaffold.
///
/// Both open and close with no transition: the default fade and slide read
/// as a flash when the user expects an immediate jump to what they tapped.
/// A caller that moves a keyed widget out of the route as it closes relies
/// on this. The route has no closing animation. Its subtree leaves the tree
/// in the next build after it pops, so the key is never in two places. The
/// dialog's barrier dismisses it.
Future<T?> presentAdaptively<T>(
  BuildContext context, {
  bool fillWindow = false,
  required Widget Function(bool asDialog) build,
}) {
  final asDialog = !fillWindow && presentsAsDialog(context);
  final child = build(asDialog);

  if (asDialog) {
    return showGeneralDialog<T>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      transitionDuration: Duration.zero,
      pageBuilder: (_, __, ___) => child,
    );
  }

  return Navigator.of(context).push<T>(
    PageRouteBuilder<T>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, __, ___) => child,
    ),
  );
}
