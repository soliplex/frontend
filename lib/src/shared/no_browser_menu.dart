import 'package:flutter/widgets.dart';

/// Keeps the browser's own context menu from opening over [child], which
/// shows a menu of its own, by turning it off through [setBrowserMenu]
/// while the pointer is over [child] and on again when it leaves, or when
/// [child] goes with the pointer still over it.
class NoBrowserMenu extends StatefulWidget {
  const NoBrowserMenu({
    super.key,
    required this.setBrowserMenu,
    required this.child,
  });

  /// Turns the browser's context menu on (true) or off (false).
  final void Function(bool enabled) setBrowserMenu;
  final Widget child;

  @override
  State<NoBrowserMenu> createState() => _NoBrowserMenuState();
}

class _NoBrowserMenuState extends State<NoBrowserMenu> {
  var _over = false;

  void _setOver(bool over) {
    if (over == _over) return;
    _over = over;
    widget.setBrowserMenu(!over);
  }

  @override
  void dispose() {
    if (_over) widget.setBrowserMenu(true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
        onEnter: (_) => _setOver(true),
        onExit: (_) => _setOver(false),
        child: widget.child,
      );
}
