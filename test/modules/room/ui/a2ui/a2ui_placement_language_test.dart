import 'package:flutter_test/flutter_test.dart';

import 'package:soliplex_frontend/src/modules/room/ui/a2ui/a2ui_inline_surface.dart';

void main() {
  // On the web a shift truncates to 32 bits, so this fails there and not on
  // the VM when the bound is written as `1 << 32`.
  test('the placement language is a2ui and a hex number', () {
    expect(a2uiPlacementLanguage, matches(RegExp(r'^a2ui-[0-9a-f]+$')));
  });
}
