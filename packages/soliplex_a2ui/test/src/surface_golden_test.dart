// Golden baseline is rendered on Linux (CI is the authority). On macOS these
// always show ~1% text-edge diffs from font rendering — that is NOT a
// regression. Never --update-goldens off Linux; skip locally with
// `flutter test --exclude-tags golden`.
@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_design/soliplex_design.dart';

import '../fixtures.dart';

// A surface under the brand theme: the basic catalog's Material widgets take
// their colors, text styles and shapes from it.
Widget _surface(A2uiSurfaceStore store, Brightness brightness) => MaterialApp(
      theme: brightness == Brightness.light
          ? soliplexLightTheme()
          : soliplexDarkTheme(),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(SoliplexSpacing.s4),
          child: A2uiSurfaceView(store: store, messageId: nameFormMessageId),
        ),
      ),
    );

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('name form — ${brightness.name}', (tester) async {
      tester.view.physicalSize = const Size(600, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = A2uiSurfaceStore()
        ..apply(nameFormMessageId, nameFormContent());
      addTearDown(store.dispose);

      await tester.pumpWidget(_surface(store, brightness));
      await tester.enterText(find.byType(TextField), 'Ada Lovelace');
      await tester.pump();

      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/name_form_${brightness.name}.png'),
      );
    });
  }
}
