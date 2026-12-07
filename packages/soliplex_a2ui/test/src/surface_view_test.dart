import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../fixtures.dart';

Widget _host(A2uiSurfaceStore store, {bool enabled = true}) => MaterialApp(
      home: Scaffold(
        body: A2uiSurfaceView(
          store: store,
          messageId: nameFormMessageId,
          enabled: enabled,
        ),
      ),
    );

/// Presses Tab then Space four times: enough to focus and press each of the
/// name form's two controls, its field and its button.
Future<void> _pressEachFocusable(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
  }
}

void main() {
  late A2uiSurfaceStore store;

  setUp(() => store = A2uiSurfaceStore());
  tearDown(() => store.dispose());

  testWidgets('draws nothing until the store has the surface', (tester) async {
    await tester.pumpWidget(_host(store));

    expect(find.byType(TextField), findsNothing);

    store.apply(nameFormMessageId, nameFormContent());
    await tester.pump();

    expect(find.text('What should I call you?'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('sends what the user typed when they press the button', (
    tester,
  ) async {
    store.apply(nameFormMessageId, nameFormContent());
    await tester.pumpWidget(_host(store));
    final actions = <A2uiSurfaceAction>[];
    final subscription = store.actions.listen(actions.add);
    addTearDown(subscription.cancel);

    await tester.enterText(find.byType(TextField), 'Ada');
    await tester.tap(find.text('Submit'));
    await tester.pump();

    expect(actions, hasLength(1));
    expect(actions.single.userAction['context'], {'name': 'Ada'});
  });

  testWidgets('Tab and Space reach and press the button', (tester) async {
    store.apply(nameFormMessageId, nameFormContent());
    await tester.pumpWidget(_host(store));
    final actions = <A2uiSurfaceAction>[];
    final subscription = store.actions.listen(actions.add);
    addTearDown(subscription.cancel);

    await _pressEachFocusable(tester);

    expect(actions, isNotEmpty);
  });

  testWidgets('a disabled surface sends nothing', (tester) async {
    store.apply(nameFormMessageId, nameFormContent());
    await tester.pumpWidget(_host(store, enabled: false));
    final actions = <A2uiSurfaceAction>[];
    final subscription = store.actions.listen(actions.add);
    addTearDown(subscription.cancel);

    await tester.tap(find.text('Submit'), warnIfMissed: false);
    await _pressEachFocusable(tester);

    expect(find.text('Submit'), findsOneWidget);
    expect(actions, isEmpty);
  });

  testWidgets('an incomplete surface sends nothing', (tester) async {
    final sink = MemorySink();
    LogManager.instance.addSink(sink);
    addTearDown(() => LogManager.instance.removeSink(sink));
    // The whole form, then a message that fails on a Text with no text.
    store.apply(nameFormMessageId, {
      a2uiOperationsField: [
        ...operationsOf(nameFormContent())!,
        {
          'version': '1.0',
          'updateComponents': {
            'surfaceId': 'name_form_call_1',
            'components': [
              {'id': 'extra', 'component': 'Text'},
            ],
          },
        },
      ],
    });
    await tester.pumpWidget(_host(store));
    final actions = <A2uiSurfaceAction>[];
    final subscription = store.actions.listen(actions.add);
    addTearDown(subscription.cancel);

    await tester.tap(find.text('Submit'), warnIfMissed: false);
    await _pressEachFocusable(tester);

    expect(find.text('Submit'), findsOneWidget);
    expect(actions, isEmpty);
    expect(
      sink.records.map((r) => r.message),
      contains('A2UI surface activity could not be applied'),
    );
  });

  testWidgets('what the user typed survives the view being rebuilt', (
    tester,
  ) async {
    store.apply(nameFormMessageId, nameFormContent());
    await tester.pumpWidget(_host(store));
    await tester.enterText(find.byType(TextField), 'Ada');

    // The list scrolls the surface away and back: a new view, same store.
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    await tester.pumpWidget(_host(store));

    expect(find.text('Ada'), findsOneWidget);
  });

  testWidgets('a replaced surface redraws in place', (tester) async {
    store.apply(nameFormMessageId, nameFormContent());
    await tester.pumpWidget(_host(store));

    store.apply(nameFormMessageId, nameFormContent(prompt: 'Your name?'));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Your name?'), findsOneWidget);
    expect(find.text('What should I call you?'), findsNothing);
  });
}
