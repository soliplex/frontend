// Native implementation of blocking the browser's context menu. The web one
// is in browser_menu_web.dart.

/// Blocks the browser's context menu while [blocked]. Native apps open no
/// such menu over a Flutter view, so there is nothing to block.
void blockBrowserMenu(bool blocked) {}
