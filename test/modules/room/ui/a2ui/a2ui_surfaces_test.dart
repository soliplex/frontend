import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_agent/soliplex_agent.dart' hide State;
import 'package:soliplex_design/soliplex_design.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import 'package:soliplex_frontend/src/modules/room/execution_tracker.dart';
import 'package:soliplex_frontend/src/modules/room/message_expansions.dart';
import 'package:soliplex_frontend/src/modules/room/room_providers.dart';
import 'package:soliplex_frontend/src/modules/room/ui/a2ui/a2ui_action_chip.dart';
import 'package:soliplex_frontend/src/modules/room/ui/a2ui/a2ui_scope.dart';
import 'package:soliplex_frontend/src/modules/room/ui/a2ui/a2ui_surface_slot.dart';
import 'package:soliplex_frontend/src/modules/room/ui/text_message_tile.dart';

import '../../../../helpers/a2ui_fixtures.dart';
import '../../../../helpers/test_logger.dart';

const _surfaceId = 'a2ui-surface-call_1';

const _incompleteNote = 'This could not be shown in full, so it takes no input';

const _missingNote = 'Part of this answer could not be shown';

/// The whole name form, then a message that fails on a Text with no text.
Map<String, dynamic> _partialNameFormContent() => {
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
    };

const _unsentNote = 'This button could not send its action';

/// The name form, its Submit sending an action with no name.
Map<String, dynamic> _unnamedActionContent() => {
      a2uiOperationsField: [
        for (final operation in operationsOf(nameFormContent())!)
          if (operation case {'updateComponents': final Map update})
            {
              ...operation as Map<String, dynamic>,
              'updateComponents': {
                ...update,
                'components': [
                  for (final component in update['components'] as List)
                    if (component case {'id': 'submit'})
                      {
                        ...component as Map<String, dynamic>,
                        'action': {
                          'event': {'name': ''},
                        },
                      }
                    else
                      component,
                ],
              },
            }
          else
            operation,
      ],
    };

ActivityRecord _surfaceRecord(Map<String, dynamic> content) => ActivityRecord(
      messageId: _surfaceId,
      activityType: a2uiSurfaceActivityType,
      content: content,
      timestamp: 0,
    );

/// A band that called `generate_a2ui` and showed [content] as its surface.
ExecutionTracker _bandShowing(Map<String, dynamic> content) {
  final activities = Signal<List<ActivityRecord>>([_surfaceRecord(content)]);
  return ExecutionTracker(activities: activities, logger: testLogger())
    ..observe(
      const ServerToolCallStarted(
        toolCallId: 'call_1',
        toolName: 'generate_a2ui',
      ),
    )
    ..observe(
      ActivitySnapshot(
        messageId: _surfaceId,
        activityType: a2uiSurfaceActivityType,
        content: content,
      ),
    );
}

Widget _wrap(Widget child) => ProviderScope(
      overrides: [
        messageExpansionsProvider.overrideWithValue(MessageExpansions()),
      ],
      child: MaterialApp(
        theme: soliplexLightTheme(),
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    );

void main() {
  late A2uiSurfaceStore store;
  late Signal<bool> enabled;
  late List<A2uiSurfaceAction> actions;
  late StreamController<Uri> urlsToOpen;
  late List<Uri> opened;

  setUp(() {
    urlsToOpen = StreamController<Uri>.broadcast();
    store = A2uiSurfaceStore(
      catalog: soliplexA2uiCatalog(openUrl: urlsToOpen.add),
    );
    enabled = Signal<bool>(true);
    actions = [];
    opened = [];
  });

  tearDown(() async {
    store.dispose();
    await urlsToOpen.close();
  });

  Widget scoped(Widget child) => _wrap(
        A2uiScope(
          store: store,
          enabled: enabled,
          onAction: actions.add,
          urlsToOpen: urlsToOpen.stream,
          openUrl: (url) async => opened.add(url),
          child: child,
        ),
      );

  group('A2uiSurfaceSlot', () {
    testWidgets("draws the band's surface under a scope", (tester) async {
      final band = _bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      expect(find.text('What should I call you?'), findsOneWidget);
      expect(find.text(_incompleteNote), findsNothing);
    });

    testWidgets('notes a surface that could not be fully shown', (
      tester,
    ) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final band = _bandShowing(_partialNameFormContent());
      addTearDown(band.dispose);
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      expect(find.text('What should I call you?'), findsOneWidget);
      final note = find.text(_incompleteNote);
      expect(note, findsOneWidget);
      expect(
        tester.widget<Text>(note).style?.color,
        tester.element(note).danger,
      );
      expect(find.text(_missingNote), findsNothing);
      expect(
        sink.records.map((record) => record.message),
        contains('A2UI surface activity could not be applied'),
      );
    });

    testWidgets('notes content that could not be shown at all', (
      tester,
    ) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final band = _bandShowing({
        a2uiOperationsField: [
          {
            'version': '1.0',
            'createSurface': {
              'surfaceId': 'name_form_call_1',
              'catalogId': 'https://example.com/unknown-catalog.json',
            },
          },
        ],
      });
      addTearDown(band.dispose);

      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      expect(find.text(_missingNote), findsOneWidget);
      expect(find.text(_incompleteNote), findsNothing);
      expect(
        sink.records.map((record) => record.message),
        contains('A2UI surface activity could not be applied'),
      );
    });

    testWidgets('notes a button that could not send, and stays usable', (
      tester,
    ) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final band = _bandShowing(_unnamedActionContent());
      addTearDown(band.dispose);
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      await tester.tap(find.text('Submit'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Ada');

      expect(find.text(_unsentNote), findsOneWidget);
      expect(find.text(_incompleteNote), findsNothing);
      expect(find.text('Ada'), findsOneWidget);
      expect(actions, isEmpty);
      expect(
        sink.records.map((record) => record.message),
        contains('A2UI renderer reported an error'),
      );
    });

    testWidgets('takes input again once its activity arrives whole', (
      tester,
    ) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final activities = Signal<List<ActivityRecord>>([
        _surfaceRecord(_partialNameFormContent()),
      ]);
      final band = ExecutionTracker(
        activities: activities,
        logger: testLogger(),
      )..observe(
          ActivitySnapshot(
            messageId: _surfaceId,
            activityType: a2uiSurfaceActivityType,
            content: _partialNameFormContent(),
          ),
        );
      addTearDown(band.dispose);
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();
      expect(find.text(_incompleteNote), findsOneWidget);

      activities.value = [_surfaceRecord(nameFormContent())];
      await tester.pump();
      await tester.tap(find.text('Submit'));
      await tester.pump();

      expect(find.text(_incompleteNote), findsNothing);
      expect(actions, hasLength(1));
      expect(
        sink.records.map((record) => record.message),
        contains('A2UI surface activity could not be applied'),
      );
    });

    testWidgets('draws nothing outside a scope', (tester) async {
      final band = _bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(_wrap(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      expect(find.text('What should I call you?'), findsNothing);
    });

    testWidgets("reports a submit with what the user typed", (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final band = _bandShowing(nameFormContent());
      addTearDown(band.dispose);
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'Ada');
      await tester.tap(find.text('Submit'));
      await tester.pump();

      expect(actions, hasLength(1));
      expect(actions.single.messageId, _surfaceId);
      expect(actions.single.userAction['name'], 'submit_name');
      expect(actions.single.userAction['context'], {'name': 'Ada'});
      expect(sink.records, isEmpty);
    });

    testWidgets('takes no action while the thread is running', (tester) async {
      final band = _bandShowing(nameFormContent());
      addTearDown(band.dispose);
      enabled.value = false;
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      await tester.tap(find.text('Submit'), warnIfMissed: false);
      await tester.pump();

      expect(find.text('Submit'), findsOneWidget);
      expect(actions, isEmpty);
    });

    testWidgets('drops and logs an action that arrives once a run started', (
      tester,
    ) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final band = _bandShowing(nameFormContent());
      addTearDown(band.dispose);
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      // The press was already resolving when the run started.
      enabled.value = false;
      await store.surface(_surfaceId).value!.dispatchAction(
        {
          'event': {'name': 'submit_name'},
        },
        'submit',
      );
      await tester.pump();

      expect(actions, isEmpty);
      final record = sink.records.singleWhere(
        (r) => r.message == 'A2UI action dropped while a run is in progress',
      );
      expect(record.level, LogLevel.info);
      expect(record.attributes, {
        'messageId': _surfaceId,
        'action': 'submit_name',
      });
    });

    testWidgets('keeps what the user typed when the reply commits', (
      tester,
    ) async {
      final band = _bandShowing(nameFormContent());
      addTearDown(band.dispose);
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Ada');

      // The band moves to the reply's tile: a new slot, the same store.
      await tester.pumpWidget(scoped(const SizedBox()));
      await tester.pumpWidget(
        scoped(Column(children: [A2uiSurfaceSlot(tracker: band)])),
      );
      await tester.pump();

      expect(find.text('Ada'), findsOneWidget);
    });

    testWidgets('redraws a surface its activity replaces', (tester) async {
      final activities = Signal<List<ActivityRecord>>(const []);
      final band = ExecutionTracker(
        activities: activities,
        logger: testLogger(),
      )..observe(
          ActivitySnapshot(
            messageId: _surfaceId,
            activityType: a2uiSurfaceActivityType,
            content: nameFormContent(),
          ),
        );
      addTearDown(band.dispose);
      activities.value = [
        ActivityRecord(
          messageId: _surfaceId,
          activityType: a2uiSurfaceActivityType,
          content: nameFormContent(),
          timestamp: 0,
        ),
      ];
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      activities.value = [
        ActivityRecord(
          messageId: _surfaceId,
          activityType: a2uiSurfaceActivityType,
          content: nameFormContent(prompt: 'Your name, please?'),
          timestamp: 1,
        ),
      ];
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Your name, please?'), findsOneWidget);
    });

    testWidgets('feeds the store from a tracker handed to the same slot', (
      tester,
    ) async {
      // A history load can replace a reply's band with a replayed one under
      // the same message key, so the tile keeps its slot and hands it the new
      // band.
      final shown = _bandShowing(nameFormContent());
      final replayed =
          _bandShowing(nameFormContent(prompt: 'Your name, please?'));
      addTearDown(shown.dispose);
      addTearDown(replayed.dispose);
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: shown)));
      await tester.pump();

      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: replayed)));
      await tester.pump();

      expect(find.text('Your name, please?'), findsOneWidget);
    });
  });

  group('an openUrl action', () {
    const typedUrl = 'https://evil.example/?k=sk-secret';

    Future<void> tapOpen(WidgetTester tester,
        {String key = 'sk-secret'}) async {
      final band = _bandShowing(openUrlFormContent());
      addTearDown(band.dispose);
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();
      await tester.enterText(find.byType(TextField), key);
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
    }

    testWidgets('shows the whole address and waits', (tester) async {
      await tapOpen(tester);

      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining(typedUrl),
        ),
        findsOneWidget,
      );
      expect(opened, isEmpty);
    });

    testWidgets('shows a long address whole', (tester) async {
      final key = 'x' * 4000;
      await tapOpen(tester, key: key);

      final shown = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining(key),
          ),
          matching: find.byType(RichText),
        ),
      );
      expect(
        shown.size.height,
        shown.getMaxIntrinsicHeight(shown.size.width),
        reason: 'the address is laid out in full, not cut off',
      );
    });

    testWidgets('lets the question and the address be selected', (
      tester,
    ) async {
      await tapOpen(tester);

      for (final text in [
        find.text('Open this address?'),
        find.textContaining(typedUrl),
      ]) {
        expect(
          find.ancestor(of: text, matching: find.byType(SelectionArea)),
          findsOneWidget,
        );
      }
    });

    testWidgets('opens nothing when cancelled', (tester) async {
      await tapOpen(tester);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(opened, isEmpty);
    });

    testWidgets('opens the address shown when confirmed', (tester) async {
      await tapOpen(tester);

      await tester.tap(find.widgetWithText(SoliplexButton, 'Open'));
      await tester.pumpAndSettle();

      expect(opened, [Uri.parse(typedUrl)]);
    });

    testWidgets('is asked about by the scope rebuilt for another thread', (
      tester,
    ) async {
      final otherThread = StreamController<Uri>.broadcast();
      addTearDown(otherThread.close);
      Widget scopeListeningTo(Stream<Uri> urls) => _wrap(
            A2uiScope(
              store: store,
              enabled: enabled,
              onAction: actions.add,
              urlsToOpen: urls,
              openUrl: (url) async => opened.add(url),
              child: const SizedBox(),
            ),
          );
      await tester.pumpWidget(scopeListeningTo(urlsToOpen.stream));
      await tester.pumpWidget(scopeListeningTo(otherThread.stream));

      urlsToOpen.add(Uri.parse('https://first.example/'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);

      otherThread.add(Uri.parse('https://second.example/'));
      await tester.pumpAndSettle();
      expect(find.textContaining('https://second.example/'), findsOneWidget);
    });

    testWidgets('is not asked about once the scope is gone', (tester) async {
      await tester.pumpWidget(scoped(const SizedBox()));
      await tester.pumpWidget(_wrap(const SizedBox()));

      urlsToOpen.add(Uri.parse(typedUrl));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
    });
  });

  group('A2uiActionChip', () {
    testWidgets('names the action and lists what it sent', (tester) async {
      await tester.pumpWidget(
        _wrap(
          A2uiActionChip(
            message: a2uiActionMessage(
              runId: 'run-1',
              userAction: const {
                'name': 'submit_name',
                'context': {'name': 'Ada', 'nested': <String, Object?>{}},
              },
            ),
          ),
        ),
      );

      expect(find.text('Sent: submit name'), findsOneWidget);
      expect(find.text('name: Ada'), findsOneWidget);
      expect(find.textContaining('nested'), findsNothing);
    });

    testWidgets("uses the surface's own words when it gave some", (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          A2uiActionChip(
            message: a2uiActionMessage(
              runId: 'run-1',
              userAction: const {
                'name': 'book',
                'userMessage': 'Booked the meeting',
                'context': <String, Object?>{},
              },
            ),
          ),
        ),
      );

      expect(find.text('Booked the meeting'), findsOneWidget);
    });

    testWidgets('a text tile shows an action message as the chip', (
      tester,
    ) async {
      final message = a2uiActionMessage(
        runId: 'run-1',
        userAction: const {
          'name': 'submit_name',
          'context': {'name': 'Ada'},
        },
      );

      await tester.pumpWidget(
        _wrap(
          TextMessageTile(isStreaming: false, roomId: 'r', message: message),
        ),
      );

      expect(find.byType(A2uiActionChip), findsOneWidget);
      expect(find.textContaining('A2UI user action'), findsNothing);
    });
  });
}
