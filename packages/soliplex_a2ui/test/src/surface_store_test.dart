import 'dart:convert';

import 'package:a2ui_core/a2ui_core.dart' show A2uiRendererError, NodeResolver;
import 'package:a2ui_flutter/a2ui_flutter.dart' show ComponentImplementation;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_a2ui/src/catalog.dart' show actionNotSentCode;
import 'package:soliplex_logging/soliplex_logging.dart';

import '../fixtures.dart';

void main() {
  late A2uiSurfaceStore store;
  late MemorySink sink;

  setUp(() {
    sink = MemorySink();
    LogManager.instance.addSink(sink);
    addTearDown(() => LogManager.instance.removeSink(sink));
    store = A2uiSurfaceStore();
  });

  tearDown(() => store.dispose());

  List<String> warnings() => [
        for (final record in sink.records)
          if (record.level == LogLevel.warning) record.message,
      ];

  LogRecord recordOf(String message) =>
      sink.records.singleWhere((record) => record.message == message);

  /// What a button on the surface of [messageId] reports when a press of it
  /// sent no action.
  Future<void> reportUnsentPress(String messageId) async {
    final surface = store.surface(messageId).value!;
    await surface.dispatchError(
      A2uiRendererError(
        code: actionNotSentCode,
        surfaceId: surface.id,
        message: 'sent no action',
      ),
    );
    await pumpEventQueue();
  }

  Map<String, dynamic> operation(String kind, Map<String, dynamic> body) => {
        'version': '1.0',
        kind: body,
      };

  Map<String, dynamic> contentOf(List<Object?> operations) => {
        a2uiOperationsField: operations,
      };

  List<Object?> nameFormOperations({String surfaceId = 'name_form_call_1'}) =>
      operationsOf(nameFormContent(surfaceId: surfaceId))!;

  /// Creates its surface, then fails on a Text that has no text.
  Map<String, dynamic> partialContent() => contentOf([
        operation('createSurface', {
          'surfaceId': 'partial',
          'catalogId': basicCatalogId,
        }),
        operation('updateComponents', {
          'surfaceId': 'partial',
          'components': [
            {'id': 'root', 'component': 'Text'},
          ],
        }),
      ]);

  /// A surface 'f' holding [components].
  Map<String, dynamic> formContent(
    List<Map<String, dynamic>> components, {
    String surfaceId = 'f',
  }) =>
      contentOf([
        operation('createSurface', {
          'surfaceId': surfaceId,
          'catalogId': basicCatalogId,
        }),
        operation('updateComponents', {
          'surfaceId': surfaceId,
          'components': components,
        }),
      ]);

  test('has no surface for an activity it was not given', () {
    expect(store.surface(nameFormMessageId).value, isNull);
  });

  test("builds the surface an activity's messages create", () {
    store.apply(nameFormMessageId, nameFormContent());

    final surface = store.surface(nameFormMessageId).value;
    expect(surface, isNotNull);
    expect(surface!.id, 'name_form_call_1');
    expect(store.isIncomplete(nameFormMessageId).value, isFalse);
  });

  test('keeps the surface when given the same content again', () {
    store.apply(nameFormMessageId, nameFormContent());
    final first = store.surface(nameFormMessageId).value;

    store.apply(nameFormMessageId, nameFormContent());

    expect(store.surface(nameFormMessageId).value, same(first));
    expect(first!.isDisposed, isFalse);
  });

  test('replaces the surface when the content changes', () {
    store.apply(nameFormMessageId, nameFormContent());
    final first = store.surface(nameFormMessageId).value!;

    store.apply(nameFormMessageId, nameFormContent(prompt: 'Your name?'));

    final second = store.surface(nameFormMessageId).value;
    expect(second, isNotNull);
    expect(second, isNot(same(first)));
    expect(first.isDisposed, isTrue);
  });

  test('ignores content without an operations list, and names its shape', () {
    store
      ..apply(nameFormMessageId, {'something': 'else'})
      ..apply('a2ui-surface-call_2', {a2uiOperationsField: 'secret'});

    expect(store.surface(nameFormMessageId).value, isNull);
    final records = sink.records
        .where((r) => r.message.contains('a2ui_operations'))
        .toList();
    expect(records, hasLength(2));
    expect(records.first.level, LogLevel.warning);
    expect(records.first.attributes, {
      'messageId': nameFormMessageId,
      'operationsType': 'Null',
      'contentKeys': ['something'],
    });
    expect(records.last.attributes, {
      'messageId': 'a2ui-surface-call_2',
      'operationsType': 'String',
      'contentKeys': [a2uiOperationsField],
    });
  });

  test('sends each action under the activity whose surface took it', () async {
    store
      ..apply(nameFormMessageId, nameFormContent())
      ..apply('a2ui-surface-call_2', nameFormContent(surfaceId: 's2'));
    final received = <A2uiSurfaceAction>[];
    final subscription = store.actions.listen(received.add);
    addTearDown(subscription.cancel);

    for (final id in [nameFormMessageId, 'a2ui-surface-call_2']) {
      await store.surface(id).value!.dispatchAction(
        {
          'event': {'name': 'submit_name'},
        },
        'submit',
      );
    }

    expect(
      [for (final action in received) action.messageId],
      [nameFormMessageId, 'a2ui-surface-call_2'],
    );
  });

  test('notes an unsent press only on the activity whose surface took it',
      () async {
    store
      ..apply(nameFormMessageId, nameFormContent())
      ..apply('a2ui-surface-call_2', nameFormContent(surfaceId: 's2'));

    await reportUnsentPress(nameFormMessageId);

    expect(store.isActionUnsent(nameFormMessageId).value, isTrue);
    expect(store.isActionUnsent('a2ui-surface-call_2').value, isFalse);
    expect(
      recordOf('A2UI renderer reported an error').attributes['messageId'],
      nameFormMessageId,
    );
  });

  test('refused content takes the place of the surface it replaces', () {
    store.apply(nameFormMessageId, nameFormContent());
    final first = store.surface(nameFormMessageId).value!;

    store.apply(
      nameFormMessageId,
      contentOf([
        ...nameFormOperations(),
        operation('deleteSurface', {'surfaceId': 'elsewhere'}),
      ]),
    );

    expect(first.isDisposed, isTrue);
    expect(store.surface(nameFormMessageId).value, isNull);
    expect(store.isIncomplete(nameFormMessageId).value, isTrue);
  });

  test('marks content that builds no surface incomplete', () {
    store
      ..apply(nameFormMessageId, {'something': 'else'})
      ..apply('a2ui-surface-call_2', contentOf([]))
      ..apply(
        'a2ui-surface-call_3',
        contentOf([
          operation('createSurface', {
            'surfaceId': 's3',
            'catalogId': 'https://example.com/unknown-catalog.json',
          }),
        ]),
      );

    for (final id in [
      nameFormMessageId,
      'a2ui-surface-call_2',
      'a2ui-surface-call_3',
    ]) {
      expect(store.surface(id).value, isNull, reason: id);
      expect(store.isIncomplete(id).value, isTrue, reason: id);
    }
  });

  test('logs content it cannot show once, however often it comes', () async {
    final unknownCatalog = contentOf([
      operation('createSurface', {
        'surfaceId': 's3',
        'catalogId': 'https://example.com/unknown-catalog.json',
      }),
    ]);
    final secondSurface = contentOf([
      ...nameFormOperations(surfaceId: 's4'),
      operation('deleteSurface', {'surfaceId': 'elsewhere'}),
    ]);
    for (var i = 0; i < 2; i++) {
      store
        ..apply(nameFormMessageId, {'something': 'else'})
        ..apply('a2ui-surface-call_2', contentOf([]))
        ..apply('a2ui-surface-call_3', unknownCatalog)
        ..apply('a2ui-surface-call_4', secondSurface);
    }
    await pumpEventQueue();

    expect(warnings(), [
      'A2UI surface activity has no $a2uiOperationsField list',
      'A2UI surface activity creates no surface',
      'A2UI renderer reported an error',
      'A2UI surface activity could not be applied',
      'A2UI surface activity names a surface it does not create',
    ]);
  });

  test('refuses content that acts on a surface it does not create', () {
    store.apply(nameFormMessageId, nameFormContent());
    final first = store.surface(nameFormMessageId).value!;

    store.apply(
      'a2ui-surface-call_2',
      contentOf([
        ...nameFormOperations(surfaceId: 's2'),
        operation('deleteSurface', {'surfaceId': 'name_form_call_1'}),
      ]),
    );

    expect(store.surface('a2ui-surface-call_2').value, isNull);
    expect(store.surface(nameFormMessageId).value, same(first));
    expect(first.isDisposed, isFalse);
    final record = recordOf(
      'A2UI surface activity names a surface it does not create',
    );
    expect(record.level, LogLevel.warning);
    expect(record.attributes, {
      'messageId': 'a2ui-surface-call_2',
      'surfaceId': 's2',
      'otherSurfaceIds': ['name_form_call_1'],
    });
  });

  test('refuses content that creates a second surface', () {
    store.apply(
      nameFormMessageId,
      contentOf([
        ...nameFormOperations(),
        operation('createSurface', {
          'surfaceId': 'second',
          'catalogId': basicCatalogId,
        }),
      ]),
    );

    expect(store.surface(nameFormMessageId).value, isNull);
    expect(
      recordOf('A2UI surface activity names a surface it does not create')
          .attributes,
      {
        'messageId': nameFormMessageId,
        'surfaceId': 'name_form_call_1',
        'otherSurfaceIds': ['second'],
      },
    );
  });

  test('marks a form strict validation rejects incomplete', () async {
    for (final (messageId, surfaceId, components, failure) in [
      (
        nameFormMessageId,
        'f',
        [
          {'id': 'root', 'component': 'Card', 'child': 'missing'},
        ],
        'A2uiIntegrityError',
      ),
      (
        'a2ui-surface-call_2',
        'g',
        [
          {'id': 'root', 'component': 'Mystery'},
        ],
        'A2uiValidationError',
      ),
    ]) {
      store.apply(messageId, formContent(components, surfaceId: surfaceId));
      await pumpEventQueue();

      expect(
        store.surface(messageId).value?.id,
        surfaceId,
        reason: messageId,
      );
      expect(store.isIncomplete(messageId).value, isTrue, reason: messageId);
      expect(
        sink.records
            .singleWhere(
              (r) =>
                  r.message == 'A2UI surface activity could not be applied' &&
                  r.attributes['messageId'] == messageId,
            )
            .attributes['failure'],
        failure,
        reason: messageId,
      );
    }
  });

  test('notes a press that sent nothing until an action is sent', () async {
    store.apply(nameFormMessageId, nameFormContent());
    final received = <A2uiSurfaceAction>[];
    final subscription = store.actions.listen(received.add);
    addTearDown(subscription.cancel);

    await reportUnsentPress(nameFormMessageId);

    expect(store.isActionUnsent(nameFormMessageId).value, isTrue);
    expect(store.isIncomplete(nameFormMessageId).value, isFalse);

    await store.surface(nameFormMessageId).value!.dispatchAction(
      {
        'event': {'name': 'submit_name'},
      },
      'submit',
    );

    expect(received, hasLength(1));
    expect(store.isActionUnsent(nameFormMessageId).value, isFalse);
  });

  test('forgets an unsent press when its content is replaced', () async {
    store.apply(nameFormMessageId, nameFormContent());
    await reportUnsentPress(nameFormMessageId);
    expect(store.isActionUnsent(nameFormMessageId).value, isTrue);

    store.apply(nameFormMessageId, nameFormContent(prompt: 'Your name?'));

    expect(store.isActionUnsent(nameFormMessageId).value, isFalse);
  });

  test('logs a data model error with the path it names', () async {
    store.apply(
      nameFormMessageId,
      contentOf([
        ...nameFormOperations(),
        operation('updateDataModel', {
          'surfaceId': 'name_form_call_1',
          'path': '/',
          'value': {'items': <Object?>[]},
        }),
        operation('updateDataModel', {
          'surfaceId': 'name_form_call_1',
          'path': '/items/first',
          'value': 'Ada',
        }),
      ]),
    );
    await pumpEventQueue();

    final record = recordOf('A2UI surface activity could not be applied');
    expect(record.attributes['failure'], 'A2uiDataError');
    expect(record.attributes['path'], '/items/first');
  });

  test('keeps a surface that failed part-way, marked incomplete', () async {
    store.apply(nameFormMessageId, partialContent());
    await pumpEventQueue();

    expect(store.surface(nameFormMessageId).value?.id, 'partial');
    expect(store.isIncomplete(nameFormMessageId).value, isTrue);
    // The renderer error below answers no press, so no press went unsent.
    expect(store.isActionUnsent(nameFormMessageId).value, isFalse);
    final record = recordOf('A2UI surface activity could not be applied');
    expect(record.level, LogLevel.warning);
    expect(record.attributes, {
      'messageId': nameFormMessageId,
      'surfaceId': 'partial',
      'code': 'VALIDATION_FAILED',
      'failure': 'A2uiValidationError',
      'path': '/components/0/text',
      'details': [
        {'code': 'missing_field', 'path': '/text'},
      ],
    });
    // The failing message is also reported as a renderer error.
    expect(
      recordOf('A2UI renderer reported an error').attributes,
      {
        'messageId': nameFormMessageId,
        'code': 'VALIDATION_FAILED',
        'surfaceId': 'partial',
        'path': '/components/0/text',
      },
    );
  });

  test(
      'keeps a surface that failed part-way when the same content comes '
      'again', () {
    store.apply(nameFormMessageId, partialContent());
    final first = store.surface(nameFormMessageId).value!;

    store.apply(nameFormMessageId, partialContent());

    expect(first.isDisposed, isFalse);
    expect(store.surface(nameFormMessageId).value, same(first));
    expect(store.isIncomplete(nameFormMessageId).value, isTrue);
    // recordOf finds exactly one: the repeat logged no second failure.
    expect(
      recordOf('A2UI surface activity could not be applied').level,
      LogLevel.warning,
    );
  });

  test('a surface built whole after a failure is no longer incomplete', () {
    store
      ..apply(nameFormMessageId, partialContent())
      ..apply(nameFormMessageId, nameFormContent());

    expect(store.surface(nameFormMessageId).value?.id, 'name_form_call_1');
    expect(store.isIncomplete(nameFormMessageId).value, isFalse);
  });

  test('refuses a message that does not build a surface', () async {
    store
      ..apply(
        nameFormMessageId,
        contentOf([
          ...nameFormOperations(),
          operation('callRendererFunction', {
            'surfaceId': 'name_form_call_1',
            'functionCallId': 'fn_1',
            'callFunction': {
              '@call': 'openUrl',
              'catalogId': basicCatalogId,
              'args': {'url': 'https://example.com'},
            },
          }),
        ]),
      )
      ..apply(
        'a2ui-surface-call_2',
        contentOf([
          ...nameFormOperations(surfaceId: 's2'),
          operation('deleteSurface', {'surfaceId': 's2'}),
        ]),
      );
    await pumpEventQueue();

    expect(store.isIncomplete(nameFormMessageId).value, isTrue);
    expect(store.surface('a2ui-surface-call_2').value?.id, 's2');
    expect(store.isIncomplete('a2ui-surface-call_2').value, isTrue);
  });

  test('dispose clears an incomplete surface', () {
    store
      ..apply(nameFormMessageId, partialContent())
      ..dispose();

    expect(store.isIncomplete(nameFormMessageId).value, isFalse);
  });

  test('dispose clears an unsent press', () async {
    store.apply(nameFormMessageId, nameFormContent());
    await reportUnsentPress(nameFormMessageId);
    expect(store.isActionUnsent(nameFormMessageId).value, isTrue);

    store.dispose();

    expect(store.isActionUnsent(nameFormMessageId).value, isFalse);
  });

  test('shows nothing for messages rejected before any is applied', () async {
    store
      ..apply(
        nameFormMessageId,
        contentOf([
          ...nameFormOperations(),
          {'version': '1.0', 'updateComponents': 'x'},
        ]),
      )
      ..apply(
        'a2ui-surface-call_2',
        contentOf([
          operation('createSurface', {
            'surfaceId': 's2',
            'catalogId': 'https://example.com/unknown-catalog.json',
          }),
        ]),
      );
    await pumpEventQueue();

    expect(store.surface(nameFormMessageId).value, isNull);
    expect(store.isIncomplete(nameFormMessageId).value, isTrue);
    final failures = [
      for (final record in sink.records)
        if (record.message == 'A2UI surface activity could not be applied')
          record,
    ];
    expect(
      [for (final r in failures) r.attributes['failure']],
      ['A2uiValidationError', 'A2uiCatalogError'],
    );
    expect(
      [for (final r in failures) r.attributes['messageId']],
      [nameFormMessageId, 'a2ui-surface-call_2'],
    );
    expect(
      [
        for (final r in sink.records)
          if (r.message == 'A2UI renderer reported an error')
            r.attributes['messageId'],
      ],
      [nameFormMessageId, 'a2ui-surface-call_2'],
    );
  });

  test('reports an action with its activity and resolved context', () async {
    store.apply(nameFormMessageId, nameFormContent());
    final surface = store.surface(nameFormMessageId).value!;
    final action = store.actions.first;

    await surface.dispatchAction(
      {
        'event': {
          'name': 'submit_name',
          'context': {'name': 'Ada'},
        },
      },
      'submit',
    );

    final received = await action;
    expect(received.messageId, nameFormMessageId);
    expect(received.toolCallId, 'call_1');
    expect(received.userAction['name'], 'submit_name');
    expect(received.userAction['surfaceId'], 'name_form_call_1');
    expect(received.userAction['sourceComponentId'], 'submit');
    expect(received.userAction['context'], {'name': 'Ada'});
  });

  test('logs a renderer error by code, never by message', () async {
    store.apply(nameFormMessageId, nameFormContent());
    final surface = store.surface(nameFormMessageId).value!;

    // An event without a name is reported as INVALID_ACTION.
    await surface.dispatchAction(
      {
        'event': {'context': <String, Object?>{}},
      },
      'submit',
    );

    final record = sink.records.lastWhere(
      (r) => r.message == 'A2UI renderer reported an error',
    );
    expect(record.attributes, {
      'messageId': nameFormMessageId,
      'code': 'INVALID_ACTION',
      'surfaceId': 'name_form_call_1',
    });
  });

  test('logs a renderer error with the function call it names', () async {
    store.apply(
      nameFormMessageId,
      contentOf([
        ...nameFormOperations(),
        // A malformed call: it names no function.
        operation('callRendererFunction', {
          'surfaceId': 'name_form_call_1',
          'functionCallId': 'fn_1',
        }),
      ]),
    );
    await pumpEventQueue();

    final record = sink.records.firstWhere(
      (r) => r.message == 'A2UI renderer reported an error',
    );
    expect(record.attributes['functionCallId'], 'fn_1');
  });

  testWidgets('logs a warning a surface reports', (tester) async {
    store.apply(
      nameFormMessageId,
      contentOf([
        operation('createSurface', {
          'surfaceId': 'name_form_call_1',
          'catalogId': basicCatalogId,
        }),
        operation('updateComponents', {
          'surfaceId': 'name_form_call_1',
          'components': [
            {
              'id': 'root',
              'component': 'Text',
              'text': {'@path': '/missing'},
            },
          ],
        }),
      ]),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: A2uiSurfaceView(store: store, messageId: nameFormMessageId),
      ),
    );
    await tester.pump();

    final record = recordOf('A2UI surface reported a warning');
    expect(record.level, LogLevel.warning);
    expect(record.attributes, {
      'messageId': nameFormMessageId,
      'code': 'MISSING_DATA_BINDING',
      'surfaceId': 'name_form_call_1',
      'path': '/missing',
    });
  });

  test('drops a warning from content already replaced', () async {
    store.apply(
      nameFormMessageId,
      formContent([
        {
          'id': 'root',
          'component': 'Text',
          'text': {'@path': '/missing'},
        },
      ]),
    );
    final resolver = NodeResolver<ComponentImplementation>(
      store.surface(nameFormMessageId).value!,
    );
    addTearDown(resolver.dispose);

    resolver.rootNode.value;
    store.apply(nameFormMessageId, nameFormContent());
    await pumpEventQueue();

    expect(warnings(), isNot(contains('A2UI surface reported a warning')));
  });

  test('dispose clears its surfaces and stops taking content', () async {
    store.apply(nameFormMessageId, nameFormContent());
    final surface = store.surface(nameFormMessageId).value!;
    final done = expectLater(store.actions, emitsDone);

    store
      ..dispose()
      ..apply('a2ui-surface-call_2', nameFormContent(surfaceId: 's2'));

    expect(store.surface(nameFormMessageId).value, isNull);
    expect(store.surface('a2ui-surface-call_2').value, isNull);
    expect(surface.isDisposed, isTrue);
    await done;
  });

  group('surface lookups', () {
    test(
        'map an activity whose surface could not be built to the id it '
        'creates', () {
      store.apply(
        'a2ui-surface-call_2',
        contentOf([
          ...nameFormOperations(surfaceId: 's2'),
          operation('deleteSurface', {'surfaceId': 'name_form_call_1'}),
        ]),
      );

      expect(store.surface('a2ui-surface-call_2').value, isNull);
      expect(store.surfaceIdOf('a2ui-surface-call_2'), 's2');
      expect(store.messageIdOfSurface('s2'), 'a2ui-surface-call_2');
    });

    test('forget the id of an activity replaced by one creating no surface',
        () {
      store
        ..apply('a2ui-surface-call_1', contentOf(nameFormOperations()))
        ..apply('a2ui-surface-call_1', contentOf([]));

      expect(store.surfaceIdOf('a2ui-surface-call_1'), isNull);
      expect(store.messageIdOfSurface('name_form_call_1'), isNull);
      expect(warnings(), ['A2UI surface activity creates no surface']);
    });

    test('tell an effect when a surface arrives', () {
      final seen = <String?>[];
      final stop = effect(() {
        seen.add(store.messageIdOfSurface('name_form_call_1'));
      });
      addTearDown(stop);

      store.apply(nameFormMessageId, nameFormContent());

      expect(seen, [null, nameFormMessageId]);
    });

    test('forget a surface its activity replaced with a new one', () {
      store
        ..apply(nameFormMessageId, nameFormContent())
        ..apply(nameFormMessageId, nameFormContent(surfaceId: 'ui-2'));

      expect(store.messageIdOfSurface('name_form_call_1'), isNull);
      expect(store.surfaceIdOf(nameFormMessageId), 'ui-2');
    });

    test('refuse a second activity creating a surface id already created', () {
      store
        ..apply(nameFormMessageId, nameFormContent())
        ..apply('a2ui-surface-call_2', nameFormContent());

      expect(store.messageIdOfSurface('name_form_call_1'), nameFormMessageId);
      expect(store.surface(nameFormMessageId).value, isNotNull);
      expect(store.isIncomplete(nameFormMessageId).value, isFalse);
      expect(store.surface('a2ui-surface-call_2').value, isNull);
      expect(store.isIncomplete('a2ui-surface-call_2').value, isTrue);
      expect(store.surfaceIdOf('a2ui-surface-call_2'), isNull);
      final record = recordOf(
        'A2UI surface activity creates a surface another activity created',
      );
      expect(record.level, LogLevel.warning);
      expect(record.attributes, {
        'messageId': 'a2ui-surface-call_2',
        'surfaceId': 'name_form_call_1',
        'createdBy': nameFormMessageId,
      });
    });

    test('can be fed from inside an effect that reads them', () {
      final source = signal(nameFormContent());
      final stop = effect(() {
        store
          ..surfaceIdOf(nameFormMessageId)
          ..apply(nameFormMessageId, source.value);
      });
      addTearDown(stop);

      source.value = nameFormContent(surfaceId: 'ui-2');

      expect(store.surfaceIdOf(nameFormMessageId), 'ui-2');
    });
  });

  test('logs a surface a reply names and no activity created, once', () {
    for (var i = 0; i < 2; i++) {
      store
        ..reportMissingSurface('reply-1', 'ui-9')
        ..reportMissingSurface('reply-1', 'ui-8')
        ..reportMissingSurface('reply-2', 'ui-9');
    }

    final records = sink.records.where(
      (record) =>
          record.message == 'A2UI reply places a surface no activity created',
    );
    expect(
      records.map((record) => record.level),
      everyElement(LogLevel.warning),
    );
    expect(records.map((record) => record.attributes), [
      {
        'replyId': 'reply-1',
        'surfaceId': 'ui-9',
        'activitiesWithoutSurface': <String>[],
      },
      {
        'replyId': 'reply-1',
        'surfaceId': 'ui-8',
        'activitiesWithoutSurface': <String>[],
      },
      {
        'replyId': 'reply-2',
        'surfaceId': 'ui-9',
        'activitiesWithoutSurface': <String>[],
      },
    ]);
  });

  test(
      'name the activities holding no surface id when a reply places a '
      'missing one', () {
    store
      ..apply('a2ui-surface-call_1', contentOf(nameFormOperations()))
      ..apply('a2ui-surface-call_2', {a2uiOperationsField: 'not a list'})
      ..reportMissingSurface('reply-1', 'ui-9');

    expect(warnings(), [
      'A2UI surface activity has no a2ui_operations list',
      'A2UI reply places a surface no activity created',
    ]);
    expect(
      recordOf('A2UI reply places a surface no activity created')
          .attributes['activitiesWithoutSurface'],
      ['a2ui-surface-call_2'],
    );
  });

  group('copyableText', () {
    test('copies a placed surface as the JSON of its messages', () {
      store.apply(nameFormMessageId, nameFormContent());

      final text = store.copyableText(
        'Before\n\n```a2ui\nname_form_call_1\n```\n\nAfter',
      );

      final match = RegExp(r'^Before\n\n```json\n([\s\S]*)\n```\n\nAfter$')
          .firstMatch(text);
      expect(match, isNotNull);
      expect(
        jsonDecode(match!.group(1)!),
        nameFormContent()[a2uiOperationsField],
      );
    });

    test('keeps the fence of a surface it does not hold as written', () {
      const text = 'Before\n\n```a2ui\nui-9\n```\n\nAfter';

      expect(store.copyableText(text), text);
    });
  });
}
