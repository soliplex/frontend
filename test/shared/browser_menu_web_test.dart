@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_frontend/src/shared/browser_menu_web.dart';
import 'package:web/web.dart' as web;

void main() {
  tearDown(() => blockBrowserMenu(false));

  bool opensBrowserMenu() {
    final event = web.MouseEvent(
      'contextmenu',
      web.MouseEventInit(bubbles: true, cancelable: true),
    );
    web.document.body!.dispatchEvent(event);
    return !event.defaultPrevented;
  }

  test('blocks the browser menu while blocked', () {
    blockBrowserMenu(true);

    expect(opensBrowserMenu(), isFalse);
  });

  test('lets the browser menu open once unblocked', () {
    blockBrowserMenu(true);
    blockBrowserMenu(false);

    expect(opensBrowserMenu(), isTrue);
  });

  test('lets the browser menu open when never blocked', () {
    expect(opensBrowserMenu(), isTrue);
  });
}
