import 'package:a2ui_flutter/a2ui_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_a2ui/src/surface_store.dart';

/// Draws the surface the activity [messageId] showed, as [store] holds it.
///
/// Draws nothing while the store has no surface for [messageId]. When
/// [enabled] is false, the surface stays visible but takes no pointer or
/// keyboard input, so it sends no action: a conversation disables its
/// surfaces while a run is in progress.
class A2uiSurfaceView extends StatelessWidget {
  const A2uiSurfaceView({
    required this.store,
    required this.messageId,
    this.enabled = true,
    super.key,
  });

  final A2uiSurfaceStore store;
  final String messageId;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return Watch((context) {
      final surface = store.surface(messageId).value;
      if (surface == null) return const SizedBox.shrink();
      return ExcludeFocus(
        excluding: !enabled,
        child: AbsorbPointer(
          absorbing: !enabled,
          child: A2uiSurface(surface: surface),
        ),
      );
    });
  }
}
