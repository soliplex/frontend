import 'dart:js_interop';

import 'package:web/web.dart' as web;

var _blocked = false;
var _listening = false;

/// Blocks the browser's context menu while [blocked], by cancelling the
/// page's `contextmenu` events. Flutter's `BrowserContextMenu` is left alone:
/// a `SelectableRegion` builds a different tree while it is on, so flipping
/// it re-creates the contents of every selection area that rebuilds
/// afterwards.
void blockBrowserMenu(bool blocked) {
  _blocked = blocked;
  if (_listening) return;
  _listening = true;
  web.document.addEventListener(
    'contextmenu',
    (web.Event event) {
      if (_blocked) event.preventDefault();
    }.toJS,
  );
}
