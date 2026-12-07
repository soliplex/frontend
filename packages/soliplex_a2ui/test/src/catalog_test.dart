import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_a2ui/src/catalog.dart' show gatedInputComponents;

import '../fixtures.dart';

const _required = 'A name is required';

/// The name form, with its field required and a second field to move to.
Map<String, dynamic> _requiredNameForm({String name = ''}) {
  // A JSON copy, so its lists take any component.
  final content =
      jsonDecode(jsonEncode(nameFormContent())) as Map<String, dynamic>;
  final operations = content['a2ui_operations'] as List;
  _components(content)
    ..firstWhere((c) => c['id'] == 'name_field')['checks'] = [
      {
        'condition': {
          '@call': 'required',
          'args': {
            'value': {'@path': '/name'},
          },
        },
        'message': _required,
      },
    ]
    ..firstWhere((c) => c['id'] == 'submit')['checks'] = [
      {
        'condition': {
          '@call': 'required',
          'args': {
            'value': {'@path': '/name'},
          },
        },
        'message': _required,
      },
    ]
    ..add({
      'id': 'note_field',
      'component': 'TextField',
      'label': 'Note',
      'value': {'@path': '/note'},
    });
  (_components(content).firstWhere((c) => c['id'] == 'form')['children']
          as List)
      .add('note_field');
  ((operations[2] as Map)['updateDataModel'] as Map)['value'] = {
    'name': name,
  };
  return content;
}

/// The name form, its Submit given [action].
Map<String, dynamic> _nameFormActing(Map<String, dynamic> action) {
  final content =
      jsonDecode(jsonEncode(nameFormContent())) as Map<String, dynamic>;
  _components(content).firstWhere((c) => c['id'] == 'submit')['action'] =
      action;
  return content;
}

/// [content]'s components, editable in place.
List<Map<String, dynamic>> _components(Map<String, dynamic> content) =>
    ((((content['a2ui_operations'] as List)[1] as Map)['updateComponents']
            as Map)['components'] as List)
        .cast<Map<String, dynamic>>();

void main() {
  late A2uiSurfaceStore store;

  setUp(() => store = A2uiSurfaceStore());
  tearDown(() => store.dispose());

  Future<void> show(WidgetTester tester, Map<String, dynamic> content) async {
    store.apply(nameFormMessageId, content);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: A2uiSurfaceView(
            store: store,
            messageId: nameFormMessageId,
          ),
        ),
      ),
    );
  }

  Finder field(String label) => find.widgetWithText(TextField, label).first;

  testWidgets('a new form shows no error on a required field', (tester) async {
    await show(tester, _requiredNameForm());

    expect(find.text(_required), findsNothing);
  });

  testWidgets('the checks still run: the button they guard stays disabled', (
    tester,
  ) async {
    await show(tester, _requiredNameForm());
    final actions = <A2uiSurfaceAction>[];
    final subscription = store.actions.listen(actions.add);
    addTearDown(subscription.cancel);

    await tester.tap(find.text('Submit'), warnIfMissed: false);
    await tester.pump();

    expect(actions, isEmpty);
  });

  testWidgets('a field left empty shows its error once focus moves on', (
    tester,
  ) async {
    await show(tester, _requiredNameForm());

    await tester.tap(field('Name'));
    await tester.pump();
    expect(find.text(_required), findsNothing);

    await tester.tap(field('Note'));
    await tester.pump();
    expect(find.text(_required), findsOneWidget);
  });

  testWidgets('a field filled in and emptied again shows its error', (
    tester,
  ) async {
    await show(tester, _requiredNameForm());

    await tester.enterText(field('Name'), 'Ada');
    await tester.pump();
    await tester.enterText(field('Name'), '');
    await tester.pump();

    expect(find.text(_required), findsOneWidget);
  });

  testWidgets('a value the agent filled in shows its errors at once', (
    tester,
  ) async {
    // A failing check on data the agent supplied is the agent's error, which
    // nobody has to touch the field to see.
    final content = _requiredNameForm(name: 'x');
    _components(content).firstWhere((c) => c['id'] == 'name_field')['checks'] =
        [
      {
        'condition': {
          '@call': 'regex',
          'args': {
            'value': {'@path': '/name'},
            'pattern': '[A-Z].*',
          },
        },
        'message': 'Start with a capital',
      },
    ];
    await show(tester, content);

    expect(find.text('Start with a capital'), findsOneWidget);
  });

  group('a press', () {
    late List<A2uiSurfaceAction> actions;

    Future<void> press(
      WidgetTester tester,
      Map<String, dynamic> content,
    ) async {
      await show(tester, content);
      actions = [];
      final subscription = store.actions.listen(actions.add);
      addTearDown(subscription.cancel);
      await tester.tap(find.text('Submit'));
      await tester.pump();
    }

    testWidgets('that sends its action marks nothing unsent', (tester) async {
      await press(tester, nameFormContent());

      expect(actions, hasLength(1));
      expect(store.isActionUnsent(nameFormMessageId).value, isFalse);
    });

    testWidgets('whose action has no name is marked unsent', (tester) async {
      await press(
        tester,
        _nameFormActing({
          'event': {'name': ''},
        }),
      );

      expect(actions, isEmpty);
      expect(store.isActionUnsent(nameFormMessageId).value, isTrue);
    });

    testWidgets('whose action context holds a failing call is marked unsent', (
      tester,
    ) async {
      // Validation does not compile the pattern, so only the press finds it
      // malformed.
      await press(
        tester,
        _nameFormActing({
          'event': {
            'name': 'submit_name',
            'context': {
              'valid': {
                '@call': 'regex',
                'args': {
                  'value': {'@path': '/name'},
                  'pattern': '(',
                },
              },
            },
          },
        }),
      );

      expect(actions, isEmpty);
      expect(store.isActionUnsent(nameFormMessageId).value, isTrue);
    });

    testWidgets('that runs a function on the device marks nothing unsent', (
      tester,
    ) async {
      final opened = <Uri>[];
      store.dispose();
      store =
          A2uiSurfaceStore(catalog: soliplexA2uiCatalog(openUrl: opened.add));

      await press(
        tester,
        _nameFormActing({
          'functionCall': {
            '@call': 'openUrl',
            'args': {'url': 'https://example.com/'},
          },
        }),
      );

      expect(opened, [Uri.parse('https://example.com/')]);
      expect(store.isActionUnsent(nameFormMessageId).value, isFalse);
    });
  });

  test('gates every basic input that shows check errors', () {
    expect(gatedInputComponents, {
      'CheckBox',
      'ChoicePicker',
      'DateTimeInput',
      'Slider',
      'TextField',
    });
  });
}
