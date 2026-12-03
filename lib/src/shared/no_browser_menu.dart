import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

final _logger =
    LogManager.instance.getLogger('soliplex_frontend.no_browser_menu');

/// Keeps the browser's own context menu from opening over [child], which
/// shows a menu of its own, by turning it off through [setBrowserMenu]
/// while the pointer is over [child] and on again when it leaves, or when
/// [child] goes with the pointer still over it. That covers [child] whether
/// it has the keyboard focus or not; a view that blocks the browser's menu
/// only while focused, as pdfrx's does, leaves it open otherwise.
class NoBrowserMenu extends StatefulWidget {
  const NoBrowserMenu({
    super.key,
    required this.setBrowserMenu,
    required this.child,
  });

  /// Turns the browser's context menu on (true) or off (false).
  final Future<void> Function(bool enabled) setBrowserMenu;
  final Widget child;

  @override
  State<NoBrowserMenu> createState() => _NoBrowserMenuState();
}

class _NoBrowserMenuState extends State<NoBrowserMenu> {
  var _over = false;

  void _setOver(bool over) {
    if (over == _over) return;
    _over = over;
    _setBrowserMenu(!over);
  }

  @override
  void dispose() {
    if (_over) _setBrowserMenu(true);
    super.dispose();
  }

  /// Web's global handler records no unawaited failure, so this logs its
  /// own. The call carries no input: what fails is the platform's.
  void _setBrowserMenu(bool enabled) => unawaited(
        widget.setBrowserMenu(enabled).catchError(
              (Object error, StackTrace stackTrace) => _logger.warning(
                'Turning the browser menu ${enabled ? 'on' : 'off'} failed',
                error: error,
                stackTrace: stackTrace,
              ),
            ),
      );

  @override
  Widget build(BuildContext context) => MouseRegion(
        onEnter: (_) => _setOver(true),
        onExit: (_) => _setOver(false),
        child: widget.child,
      );
}
