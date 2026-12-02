import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../fixtures.dart';

void main() {
  late A2uiSurfaceStore store;
  late MemorySink sink;

  setUp(() {
    sink = MemorySink();
    LogManager.instance.addSink(sink);
    store = A2uiSurfaceStore();
  });

  tearDown(() {
    store.dispose();
    LogManager.instance.removeSink(sink);
  });

  List<String> warnings() => [
        for (final record in sink.records)
          if (record.level == LogLevel.warning) record.message,
      ];

  test('has no surface for an activity it was not given', () {
    expect(store.surface(nameFormMessageId).value, isNull);
  });

  test("builds the surface an activity's messages create", () {
    store.apply(nameFormMessageId, nameFormContent());

    final surface = store.surface(nameFormMessageId).value;
    expect(surface, isNotNull);
    expect(surface!.id, 'name_form_call_1');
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

  test('ignores content without an operations list, and says so', () {
    store.apply(nameFormMessageId, {'something': 'else'});

    expect(store.surface(nameFormMessageId).value, isNull);
    expect(warnings(), contains(contains('a2ui_operations')));
  });

  test('ignores messages that create no surface, and says so', () {
    store.apply(nameFormMessageId, {
      a2uiOperationsField: <Object?>[
        {
          'version': '1.0',
          'updateDataModel': {
            'surfaceId': 's',
            'path': '/',
            'value': <String, Object?>{},
          },
        },
      ],
    });

    expect(store.surface(nameFormMessageId).value, isNull);
    expect(warnings(), contains(contains('creates no surface')));
  });

  test('refuses a surface id another activity already created', () {
    store
      ..apply(nameFormMessageId, nameFormContent())
      ..apply('a2ui-surface-call_2', nameFormContent());

    expect(store.surface('a2ui-surface-call_2').value, isNull);
    expect(store.surface(nameFormMessageId).value, isNotNull);
    expect(warnings(), contains(contains('another activity created')));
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
    expect(record.attributes['code'], 'INVALID_ACTION');
    expect(record.attributes, isNot(contains('message')));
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
    test('map an activity and its surface to each other', () {
      store.apply(nameFormMessageId, nameFormContent());

      expect(store.surfaceIdOf(nameFormMessageId), 'name_form_call_1');
      expect(store.messageIdOfSurface('name_form_call_1'), nameFormMessageId);
      expect(store.messageIdOfSurface('ui-9'), isNull);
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

    test('leaves out a surface it does not hold', () {
      expect(
        store.copyableText('Before\n\n```a2ui\nui-9\n```\n\nAfter'),
        'Before\n\nAfter',
      );
    });
  });
}
