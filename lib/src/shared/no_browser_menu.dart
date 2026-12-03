import 'package:flutter/widgets.dart';

/// Keeps the browser's own context menu from opening over [child], which
/// shows a menu of its own, by blocking it through [blockBrowserMenu] while
/// a mouse or stylus is over [child] and unblocking it when it leaves, or
/// when [child] goes with it still over it. That covers [child] whether it
/// has the keyboard focus or not; a view that blocks the browser's menu
/// only while focused, as pdfrx's does, leaves it open otherwise. A touch
/// hovers nowhere, so it gets no such cover.
class NoBrowserMenu extends StatefulWidget {
  const NoBrowserMenu({
    super.key,
    required this.blockBrowserMenu,
    required this.child,
  });

  /// Blocks the browser's context menu (true) or lets it open (false).
  final void Function(bool blocked) blockBrowserMenu;
  final Widget child;

  @override
  State<NoBrowserMenu> createState() => _NoBrowserMenuState();
}

class _NoBrowserMenuState extends State<NoBrowserMenu> {
  var _over = false;

  void _setOver(bool over) {
    if (over == _over) return;
    _over = over;
    widget.blockBrowserMenu(over);
  }

  @override
  void dispose() {
    if (_over) widget.blockBrowserMenu(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
        onEnter: (_) => _setOver(true),
        onExit: (_) => _setOver(false),
        child: widget.child,
      );
}
