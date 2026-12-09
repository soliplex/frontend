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
import 'package:soliplex_frontend/src/modules/room/ui/a2ui/a2ui_inline_surface.dart';
import 'package:soliplex_frontend/src/modules/room/ui/a2ui/a2ui_scope.dart';
import 'package:soliplex_frontend/src/modules/room/ui/a2ui/a2ui_surface_slot.dart';
import 'package:soliplex_frontend/src/modules/room/ui/loading_message_tile.dart';
import 'package:soliplex_frontend/src/modules/room/ui/no_response_tile_widget.dart';
import 'package:soliplex_frontend/src/modules/room/ui/copy_button.dart';
import 'package:soliplex_frontend/src/modules/room/ui/markdown/flutter_markdown_plus_renderer.dart';
import 'package:soliplex_frontend/src/modules/room/ui/message_timeline.dart';
import 'package:soliplex_frontend/src/modules/room/ui/text_message_tile.dart';

import '../../../../helpers/a2ui_fixtures.dart';
import '../../../../helpers/test_logger.dart';

const _incompleteNote = 'This could not be shown in full, so it takes no input';

/// The A2UI id [nameFormContent]'s surface has, which a reply's fence names.
const _a2uiId = 'name_form_call_1';

const _prompt = 'What should I call you?';

/// A reply of the run [runId] that places [surfaceId] between two
/// paragraphs.
TextMessage _replyPlacing(
  String surfaceId, {
  String id = 'reply',
  String? runId,
}) =>
    TextMessage.create(
      id: id,
      user: ChatUser.assistant,
      text: 'Before the form.\n\n```a2ui\n$surfaceId\n```\n\nAfter the form.',
      runId: runId,
    );

/// A reply of the run [runId] that places no surface.
TextMessage _plainReply(String id, {required String runId}) =>
    TextMessage.create(
      id: id,
      user: ChatUser.assistant,
      text: 'Here it is.',
      runId: runId,
    );

const _movedNote = 'Shown in another part of this answer.';

const _unbuiltNote = 'Part of this answer could not be shown';

const _missingNote = 'Part of this answer is missing.';

const _missingLog = 'A2UI reply places a surface no activity created';

/// Content naming the surface [_a2uiId] in a catalog no renderer has, so
/// none of it can be built.
Map<String, dynamic> _unbuildableContent() => {
      a2uiOperationsField: [
        {
          'version': '1.0',
          'createSurface': {
            'surfaceId': _a2uiId,
            'catalogId': 'https://example.com/unknown-catalog.json',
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

  Widget scoped(
    Widget child, {
    Map<String, ExecutionTracker> bands = const {},
    List<ChatMessage> messages = const [],
  }) =>
      _wrap(
        A2uiScope(
          store: store,
          enabled: enabled,
          onAction: actions.add,
          urlsToOpen: urlsToOpen.stream,
          openUrl: (url) async => opened.add(url),
          bands: bands,
          // Each message holds the band keyed to its id, as a timeline lays
          // a band on the message that claims it.
          child: A2uiPlacedSurfaces(
            tiles: [
              for (final message in messages)
                (
                  message: message,
                  band: bands[message.id],
                  besideReply: false,
                ),
            ],
            child: child,
          ),
        ),
      );

  group('A2uiSurfaceSlot', () {
    testWidgets("draws the band's surface under a scope", (tester) async {
      final band = bandShowing(nameFormContent());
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
      final band = bandShowing(partialNameFormContent());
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
      expect(find.text(_unbuiltNote), findsNothing);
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
      final band = bandShowing(_unbuildableContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      expect(find.text(_unbuiltNote), findsOneWidget);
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
      final band = bandShowing(_unnamedActionContent());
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
        a2uiSurfaceRecord(partialNameFormContent()),
      ]);
      final band = ExecutionTracker(
        activities: activities,
        logger: testLogger(),
      )..observe(
          ActivitySnapshot(
            messageId: a2uiSurfaceId,
            activityType: a2uiSurfaceActivityType,
            content: partialNameFormContent(),
          ),
        );
      addTearDown(band.dispose);
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();
      expect(find.text(_incompleteNote), findsOneWidget);

      activities.value = [a2uiSurfaceRecord(nameFormContent())];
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
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(_wrap(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      expect(find.text('What should I call you?'), findsNothing);
    });

    testWidgets("reports a submit with what the user typed", (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'Ada');
      await tester.tap(find.text('Submit'));
      await tester.pump();

      expect(actions, hasLength(1));
      expect(actions.single.messageId, a2uiSurfaceId);
      expect(actions.single.userAction['name'], 'submit_name');
      expect(actions.single.userAction['context'], {'name': 'Ada'});
      expect(sink.records, isEmpty);
    });

    testWidgets('takes no action while the thread is running', (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      enabled.value = false;
      // What the view sends, before the scope drops it.
      final sent = <A2uiSurfaceAction>[];
      final subscription = store.actions.listen(sent.add);
      addTearDown(subscription.cancel);
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      await tester.tap(find.text('Submit'), warnIfMissed: false);
      await tester.pump();

      expect(find.text('Submit'), findsOneWidget);
      expect(sent, isEmpty);
    });

    testWidgets('drops and logs an action that arrives once a run started', (
      tester,
    ) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      // The press was already resolving when the run started.
      enabled.value = false;
      await store.surface(a2uiSurfaceId).value!.dispatchAction(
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
        'messageId': a2uiSurfaceId,
        'action': 'submit_name',
      });
    });

    testWidgets('keeps what the user typed when the reply commits', (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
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
            messageId: a2uiSurfaceId,
            activityType: a2uiSurfaceActivityType,
            content: nameFormContent(),
          ),
        );
      addTearDown(band.dispose);
      activities.value = [
        ActivityRecord(
          messageId: a2uiSurfaceId,
          activityType: a2uiSurfaceActivityType,
          content: nameFormContent(),
          timestamp: 0,
        ),
      ];
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      activities.value = [
        ActivityRecord(
          messageId: a2uiSurfaceId,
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
      final shown = bandShowing(nameFormContent());
      final replayed =
          bandShowing(nameFormContent(prompt: 'Your name, please?'));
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
      final band = bandShowing(openUrlFormContent());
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
              bands: const {},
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

  group('tiles', () {
    Widget loadingTile(ExecutionTracker band) => LoadingMessageTile(
          roomId: 'r',
          messageId: '_loading',
          executionTracker: band,
        );

    Widget replyTile(ExecutionTracker band) => TextMessageTile(
          roomId: 'r',
          isStreaming: false,
          executionTracker: band,
          message: TextMessage.create(
            id: 'm1',
            user: ChatUser.assistant,
            text: 'Here is a form.',
            runId: 'run-1',
          ),
        );

    testWidgets("a loading tile shows its band's form", (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(scoped(loadingTile(band)));
      await tester.pump();

      expect(find.text('What should I call you?'), findsOneWidget);
    });

    testWidgets("a reply's tile shows its band's form", (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(scoped(replyTile(band)));
      await tester.pump();

      expect(find.text('Here is a form.'), findsOneWidget);
      expect(find.text('What should I call you?'), findsOneWidget);
    });

    testWidgets(
        'what was typed while the reply loaded stays when the reply takes '
        'over the band', (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      await tester.pumpWidget(scoped(loadingTile(band)));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Ada');

      await tester.pumpWidget(scoped(replyTile(band)));
      await tester.pump();

      expect(find.text('Here is a form.'), findsOneWidget);
      expect(find.text('Ada'), findsOneWidget);
    });

    testWidgets(
        'what was typed while the run went on stays when it ends without a '
        'reply', (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      await tester.pumpWidget(scoped(loadingTile(band)));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Ada');

      await tester.pumpWidget(
        scoped(
          NoResponseTileWidget(
            roomId: 'r',
            besideReply: false,
            executionTracker: band,
            message: NoResponseTile.finished(
              runId: 'run-1',
              createdAt: DateTime(2026),
              thinkingText: '',
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Ada'), findsOneWidget);
      expect(find.text('Run finished without a response'), findsNothing);
    });
  });

  group('A2uiScope', () {
    testWidgets('reports the actions of the store it is handed next', (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      // Another thread's view hands the scope its own store.
      final first = store;
      addTearDown(first.dispose);
      store = A2uiSurfaceStore();
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();
      await tester.tap(find.text('Submit'));
      await tester.pump();

      expect(actions, hasLength(1));
    });

    /// Draws a finished reply placing [_a2uiId] under a scope handed
    /// [bands], none of which a tile draws, so only the scope feeds them.
    Future<void> pumpReplyFedBy(
      WidgetTester tester,
      Map<String, ExecutionTracker> bands,
    ) async {
      final reply = _replyPlacing(_a2uiId);
      await tester.pumpWidget(
        scoped(
          TextMessageTile(isStreaming: false, roomId: 'r', message: reply),
          bands: bands,
          messages: [reply],
        ),
      );
      await tester.pump();
    }

    testWidgets('feeds the store it is handed next', (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      await pumpReplyFedBy(tester, {'earlier': band});

      final first = store;
      addTearDown(first.dispose);
      store = A2uiSurfaceStore();
      await pumpReplyFedBy(tester, {'earlier': band});

      expect(store.messageIdOfSurface(_a2uiId), a2uiSurfaceId);
      expect(find.text(_prompt), findsOneWidget);
    });

    testWidgets('feeds a band it is handed later', (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      await pumpReplyFedBy(tester, const {});
      expect(find.text(_missingNote), findsOneWidget);

      await pumpReplyFedBy(tester, {'earlier': band});

      expect(find.text(_prompt), findsOneWidget);
      expect(find.text(_missingNote), findsNothing);
      expect(
        sink.records.map((record) => record.message),
        contains(_missingLog),
      );
    });

    testWidgets('stops feeding a band taken from it', (tester) async {
      final activities = Signal<List<ActivityRecord>>([
        a2uiSurfaceRecord(nameFormContent()),
      ]);
      final band = ExecutionTracker(
        activities: activities,
        logger: testLogger(),
      );
      addTearDown(band.dispose);
      await pumpReplyFedBy(tester, {'earlier': band});
      expect(find.text(_prompt), findsOneWidget);

      await pumpReplyFedBy(tester, const {});
      activities.value = [
        a2uiSurfaceRecord(nameFormContent(prompt: 'Changed?')),
      ];
      await tester.pump();

      expect(find.text('Changed?'), findsNothing);
      expect(find.text(_prompt), findsOneWidget);
    });
  });

  group('A2uiActionChip', () {
    testWidgets('names the action and lists what it sent', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const A2uiActionChip(
            action: {
              'name': 'submit_name',
              'context': {'name': 'Ada', 'nested': <String, Object?>{}},
            },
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
          const A2uiActionChip(
            action: {
              'name': 'book',
              'userMessage': 'Booked the meeting',
              'context': <String, Object?>{},
            },
          ),
        ),
      );

      expect(find.text('Booked the meeting'), findsOneWidget);
    });

    testWidgets('says only that a form sent it when the action is unreadable',
        (tester) async {
      await tester.pumpWidget(_wrap(const A2uiActionChip(action: null)));

      expect(find.text('Sent from a form'), findsOneWidget);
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

      expect(find.text('Sent: submit name'), findsOneWidget);
      expect(find.text('name: Ada'), findsOneWidget);
      expect(find.textContaining('A2UI user action'), findsNothing);
    });
  });

  group('inline placement', () {
    testWidgets("draws a surface where the reply's fence places it", (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      final reply = _replyPlacing(_a2uiId);

      await tester.pumpWidget(
        scoped(
          Column(
            children: [
              A2uiSurfaceSlot(tracker: band),
              TextMessageTile(isStreaming: false, roomId: 'r', message: reply),
            ],
          ),
          bands: {'reply': band},
          messages: [reply],
        ),
      );
      await tester.pump();

      // Drawn once, in the reply, and not again in the band's slot.
      expect(find.text(_prompt), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(A2uiInlineSurface),
          matching: find.text(_prompt),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('a2ui'), findsNothing);
    });

    testWidgets(
        'a placed surface that could not be built says so once, '
        'where it is placed', (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final band = bandShowing(_unbuildableContent());
      addTearDown(band.dispose);
      final reply = _replyPlacing(_a2uiId);

      await tester.pumpWidget(
        scoped(
          Column(
            children: [
              A2uiSurfaceSlot(tracker: band),
              TextMessageTile(isStreaming: false, roomId: 'r', message: reply),
            ],
          ),
          bands: {'reply': band},
          messages: [reply],
        ),
      );
      await tester.pump();

      expect(find.text(_unbuiltNote), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(A2uiInlineSurface),
          matching: find.text(_unbuiltNote),
        ),
        findsOneWidget,
      );
      expect(find.text(_missingNote), findsNothing);
      expect(
        sink.records.map((record) => record.message),
        contains('A2UI surface activity could not be applied'),
      );
    });

    testWidgets('a placed surface that could not be built whole says so', (
      tester,
    ) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final band = bandShowing(partialNameFormContent());
      addTearDown(band.dispose);
      final reply = _replyPlacing(_a2uiId);

      await tester.pumpWidget(
        scoped(
          TextMessageTile(isStreaming: false, roomId: 'r', message: reply),
          bands: {'reply': band},
          messages: [reply],
        ),
      );
      await tester.pump();

      expect(
        find.descendant(
          of: find.byType(A2uiInlineSurface),
          matching: find.text(_incompleteNote),
        ),
        findsOneWidget,
      );
      expect(
        sink.records.map((record) => record.message),
        contains('A2UI surface activity could not be applied'),
      );
    });

    testWidgets('the scope feeds a surface whose band no tile draws', (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      final reply = _replyPlacing(_a2uiId);

      await tester.pumpWidget(
        scoped(
          TextMessageTile(isStreaming: false, roomId: 'r', message: reply),
          bands: {'earlier': band},
          messages: [reply],
        ),
      );
      await tester.pump();

      expect(find.text(_prompt), findsOneWidget);
    });

    testWidgets('a surface no reply places stays in its slot', (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      final reply = TextMessage.create(
        id: 'reply',
        user: ChatUser.assistant,
        text: 'Here it is.',
      );

      await tester.pumpWidget(
        scoped(
          Column(
            children: [
              A2uiSurfaceSlot(tracker: band),
              TextMessageTile(isStreaming: false, roomId: 'r', message: reply),
            ],
          ),
          bands: {'reply': band},
          messages: [reply],
        ),
      );
      await tester.pump();

      expect(
        find.descendant(
          of: find.byType(A2uiSurfaceSlot),
          matching: find.text(_prompt),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a fence naming no surface waits while the reply streams', (
      tester,
    ) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final reply = _replyPlacing('ui-9');

      await tester.pumpWidget(
        scoped(
          TextMessageTile(isStreaming: true, roomId: 'r', message: reply),
          messages: [reply],
        ),
      );
      await tester.pump();

      expect(
        find.descendant(
          of: find.byType(A2uiInlineSurface),
          matching: find.byType(SoliplexShimmer),
        ),
        findsOneWidget,
      );
      expect(find.text(_missingNote), findsNothing);
      expect(
        sink.records.map((record) => record.message),
        isNot(contains(_missingLog)),
      );
    });

    testWidgets('a finished reply says a surface it names is missing', (
      tester,
    ) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final reply = _replyPlacing('ui-9');

      await tester.pumpWidget(
        scoped(
          TextMessageTile(isStreaming: false, roomId: 'r', message: reply),
          messages: [reply],
        ),
      );
      await tester.pump();

      final note = find.text(_missingNote);
      expect(note, findsOneWidget);
      expect(
        tester.widget<Text>(note).style?.color,
        tester.element(note).danger,
      );
      expect(
        sink.records.map((record) => record.message),
        contains(_missingLog),
      );
    });

    testWidgets(
        'a finished reply logs a surface it names and no activity created '
        'once', (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final reply = TextMessage.create(
        id: 'reply',
        user: ChatUser.assistant,
        text: '```a2ui\nui-9\n```\n\nAgain:\n\n```a2ui\nui-9\n```',
      );
      await tester.pumpWidget(
        scoped(
          TextMessageTile(isStreaming: false, roomId: 'r', message: reply),
          messages: [reply],
        ),
      );
      await tester.pump();

      // Another surface arriving rebuilds both notes.
      store.apply(a2uiSurfaceId, nameFormContent());
      await tester.pump();

      expect(find.text(_missingNote), findsNWidgets(2));
      final records =
          sink.records.where((record) => record.message == _missingLog);
      expect(records.map((record) => record.attributes), [
        {'replyId': 'reply', 'surfaceId': 'ui-9'},
      ]);
    });

    testWidgets('a fence outside a reply stays code', (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(
        scoped(
          const FlutterMarkdownPlusRenderer(
            data: '```a2ui\n$_a2uiId\n```',
            selectable: false,
          ),
          bands: {'b': band},
        ),
      );
      await tester.pump();

      expect(find.byType(A2uiInlineSurface), findsNothing);
      expect(find.text(_prompt), findsNothing);
    });

    testWidgets('copying a reply copies its surfaces as JSON', (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      final reply = _replyPlacing(_a2uiId);

      await tester.pumpWidget(
        scoped(
          TextMessageTile(isStreaming: false, roomId: 'r', message: reply),
          bands: {'reply': band},
          messages: [reply],
        ),
      );
      await tester.pump();

      final copy = tester.widget<CopyButton>(find.byType(CopyButton)).text;
      expect(copy, startsWith('Before the form.\n\n```json\n'));
      expect(copy, contains('"surfaceId": "$_a2uiId"'));
      expect(copy, endsWith('```\n\nAfter the form.'));
      expect(copy, isNot(contains('```a2ui')));
    });

    testWidgets('copying a reply copies a surface that arrives later', (
      tester,
    ) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final activities = Signal<List<ActivityRecord>>(const []);
      final band = ExecutionTracker(
        activities: activities,
        logger: testLogger(),
      );
      addTearDown(band.dispose);
      final reply = _replyPlacing(_a2uiId);
      await tester.pumpWidget(
        scoped(
          TextMessageTile(isStreaming: false, roomId: 'r', message: reply),
          bands: {'earlier': band},
          messages: [reply],
        ),
      );
      await tester.pump();
      String copy() => tester.widget<CopyButton>(find.byType(CopyButton)).text;
      expect(copy(), reply.text);

      activities.value = [a2uiSurfaceRecord(nameFormContent())];
      await tester.pump();

      expect(copy(), contains('"surfaceId": "$_a2uiId"'));
      expect(copy(), isNot(contains('```a2ui')));
      // The finished reply named the surface before it arrived.
      expect(
        sink.records.map((record) => record.message),
        contains(_missingLog),
      );
    });

    testWidgets('a tilde fence in any case places a surface', (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      final reply = TextMessage.create(
        id: 'reply',
        user: ChatUser.assistant,
        text: 'Before the form.\n\n~~~A2UI\n$_a2uiId\n~~~\n\nAfter the form.',
      );

      await tester.pumpWidget(
        scoped(
          TextMessageTile(isStreaming: false, roomId: 'r', message: reply),
          bands: {'earlier': band},
          messages: [reply],
        ),
      );
      await tester.pump();

      expect(
        find.descendant(
          of: find.byType(A2uiInlineSurface),
          matching: find.text(_prompt),
        ),
        findsOneWidget,
      );
      expect(find.textContaining(_a2uiId), findsNothing);
    });

    testWidgets('copying outside a scope copies the reply as written', (
      tester,
    ) async {
      final reply = _replyPlacing(_a2uiId);

      await tester.pumpWidget(
        _wrap(
          TextMessageTile(isStreaming: false, roomId: 'r', message: reply),
        ),
      );

      // The fence draws as a code block with its own copy button; the
      // reply's is the last.
      final copy = tester.widget<CopyButton>(find.byType(CopyButton).last).text;
      expect(copy, reply.text);
    });

    testWidgets('copying a user message copies it as written', (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      final message = TextMessage.create(
        id: 'question',
        user: ChatUser.user,
        text: 'What does this place?\n\n\n```a2ui\n$_a2uiId\n```',
      );

      await tester.pumpWidget(
        scoped(
          TextMessageTile(isStreaming: false, roomId: 'r', message: message),
          bands: {'reply': band},
        ),
      );
      await tester.pump();

      final copy = tester.widget<CopyButton>(find.byType(CopyButton).last).text;
      expect(copy, message.text);
    });
  });

  group('placement across runs', () {
    test('tell nothing below to rebuild when the tiles place the same', () {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      A2uiPlacedSurfaces placements(String surfaceId) => A2uiPlacedSurfaces(
            tiles: [
              (
                message: _replyPlacing(surfaceId, runId: 'run-1'),
                band: band,
                besideReply: false,
              ),
            ],
            child: const SizedBox(),
          );

      expect(
        placements(_a2uiId).updateShouldNotify(placements(_a2uiId)),
        isFalse,
      );
      expect(
        placements(_a2uiId).updateShouldNotify(placements('ui-9')),
        isTrue,
      );
    });

    /// Draws [replies] as a timeline does, each over the band [bands] keys
    /// to its id.
    Future<void> pumpTimeline(
      WidgetTester tester,
      List<TextMessage> replies, {
      Map<String, ExecutionTracker> bands = const {},
    }) async {
      await tester.pumpWidget(
        scoped(
          Column(
            children: [
              for (final reply in replies)
                TextMessageTile(
                  isStreaming: false,
                  roomId: 'r',
                  message: reply,
                  executionTracker: bands[reply.id],
                ),
            ],
          ),
          bands: bands,
          messages: replies,
        ),
      );
      await tester.pump();
    }

    Finder inSlot(Finder finder) =>
        find.descendant(of: find.byType(A2uiSurfaceSlot), matching: finder);

    Finder inFence(Finder finder, {required int at}) => find.descendant(
          of: find.byType(A2uiInlineSurface).at(at),
          matching: finder,
        );

    /// Expects [note] in the neutral color of secondary text, not the color
    /// of a failure.
    void expectNeutral(WidgetTester tester, Finder note) => expect(
          tester.widget<Text>(note).style?.color,
          Theme.of(tester.element(note)).colorScheme.onSurfaceVariant,
        );

    testWidgets(
        "a later run's reply draws a surface, and the run that showed it "
        'says it moved', (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await pumpTimeline(
        tester,
        [
          _plainReply('reply-1', runId: 'run-1'),
          _replyPlacing(_a2uiId, id: 'reply-2', runId: 'run-2'),
        ],
        bands: {'reply-1': band},
      );

      expect(find.text(_prompt), findsOneWidget);
      expect(inFence(find.text(_prompt), at: 0), findsOneWidget);
      expect(inSlot(find.text(_movedNote)), findsOneWidget);
      expectNeutral(tester, inSlot(find.text(_movedNote)));
    });

    testWidgets("what the user typed moves to a later run's fence", (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      final first = _plainReply('reply-1', runId: 'run-1');
      await pumpTimeline(tester, [first], bands: {'reply-1': band});
      await tester.enterText(inSlot(find.byType(TextField)), 'Ada');

      await pumpTimeline(
        tester,
        [first, _replyPlacing(_a2uiId, id: 'reply-2', runId: 'run-2')],
        bands: {'reply-1': band},
      );

      expect(inFence(find.text('Ada'), at: 0), findsOneWidget);
    });

    testWidgets("an earlier run's fence says the surface moved", (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await pumpTimeline(
        tester,
        [
          _replyPlacing(_a2uiId, id: 'reply-1', runId: 'run-1'),
          _replyPlacing(_a2uiId, id: 'reply-2', runId: 'run-2'),
        ],
        bands: {'reply-1': band},
      );

      expect(find.text(_prompt), findsOneWidget);
      expect(inFence(find.text(_movedNote), at: 0), findsOneWidget);
      expectNeutral(tester, inFence(find.text(_movedNote), at: 0));
      expect(inFence(find.text(_prompt), at: 1), findsOneWidget);
      expect(inSlot(find.text(_movedNote)), findsNothing);
    });

    testWidgets('a later reply of the same run draws it with no note', (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await pumpTimeline(
        tester,
        [
          _plainReply('reply-1', runId: 'run-1'),
          _replyPlacing(_a2uiId, id: 'reply-2', runId: 'run-1'),
        ],
        bands: {'reply-1': band},
      );

      expect(find.text(_prompt), findsOneWidget);
      expect(inFence(find.text(_prompt), at: 0), findsOneWidget);
      expect(find.text(_movedNote), findsNothing);
    });

    testWidgets('a reply placing a surface twice draws it at the first', (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      final reply = TextMessage.create(
        id: 'reply-1',
        user: ChatUser.assistant,
        text: '```a2ui\n$_a2uiId\n```\n\nAgain:\n\n```a2ui\n$_a2uiId\n```',
        runId: 'run-1',
      );

      await pumpTimeline(tester, [reply], bands: {'reply-1': band});

      expect(find.text(_prompt), findsOneWidget);
      expect(inFence(find.text(_prompt), at: 0), findsOneWidget);
      expect(inFence(find.text(_movedNote), at: 1), findsOneWidget);
    });

    testWidgets('two replies of one run placing a surface draw it at the first',
        (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await pumpTimeline(
        tester,
        [
          _replyPlacing(_a2uiId, id: 'reply-1', runId: 'run-1'),
          _replyPlacing(_a2uiId, id: 'reply-2', runId: 'run-1'),
        ],
        bands: {'reply-1': band},
      );

      expect(find.text(_prompt), findsOneWidget);
      expect(inFence(find.text(_prompt), at: 0), findsOneWidget);
      expect(inFence(find.text(_movedNote), at: 1), findsOneWidget);
    });

    testWidgets('a quoted a2ui fence stays code beside the placement', (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      final reply = TextMessage.create(
        id: 'reply-1',
        user: ChatUser.assistant,
        text: '```a2ui\n$_a2uiId\n```\n\n> ```a2ui\n> $_a2uiId\n> ```',
        runId: 'run-1',
      );

      await pumpTimeline(tester, [reply], bands: {'reply-1': band});

      expect(find.text(_prompt), findsOneWidget);
      expect(find.byType(A2uiInlineSurface), findsOneWidget);
    });

    testWidgets(
        'a later run creating a surface id again is refused, and its fence '
        'draws the first', (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final first = bandShowing(nameFormContent(prompt: 'First?'));
      addTearDown(first.dispose);
      final second = bandShowing(nameFormContent(prompt: 'Second?'), call: 2);
      addTearDown(second.dispose);

      await pumpTimeline(
        tester,
        [
          _plainReply('reply-1', runId: 'run-1'),
          _replyPlacing(_a2uiId, id: 'reply-2', runId: 'run-2'),
        ],
        bands: {'reply-1': first, 'reply-2': second},
      );

      expect(find.text('First?'), findsOneWidget);
      expect(inFence(find.text('First?'), at: 0), findsOneWidget);
      expect(find.text('Second?'), findsNothing);
      expect(find.text(_movedNote), findsOneWidget);
      expect(find.text(_unbuiltNote), findsOneWidget);
      expect(
        sink.records.map((record) => record.message),
        contains(
          'A2UI surface activity creates a surface another activity created',
        ),
      );
    });
  });

  group('fences that place nothing', () {
    Future<void> pumpReply(WidgetTester tester, String text) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      final reply = TextMessage.create(
        id: 'reply',
        user: ChatUser.assistant,
        text: text,
      );
      await tester.pumpWidget(
        scoped(
          Column(
            children: [
              A2uiSurfaceSlot(tracker: band),
              TextMessageTile(isStreaming: false, roomId: 'r', message: reply),
            ],
          ),
          bands: {'reply': band},
          messages: [reply],
        ),
      );
      await tester.pump();
    }

    void expectDrawnOnlyUnderTheReply() {
      expect(find.text(_prompt), findsOneWidget);
      expect(find.byType(A2uiInlineSurface), findsNothing);
      expect(find.text(_missingNote), findsNothing);
    }

    testWidgets('a fence whose info string says more than a2ui', (
      tester,
    ) async {
      await pumpReply(tester, 'Here:\n\n```a2ui form\n$_a2uiId\n```');

      expectDrawnOnlyUnderTheReply();
    });

    testWidgets('a fence holding more than one line', (tester) async {
      await pumpReply(tester, 'Here:\n\n```a2ui\n$_a2uiId\nui-2\n```');

      expectDrawnOnlyUnderTheReply();
    });

    testWidgets('a fence quoted inside a longer one', (tester) async {
      await pumpReply(
        tester,
        'Write:\n\n````markdown\n```a2ui\n$_a2uiId\n```\n````',
      );

      expectDrawnOnlyUnderTheReply();
    });
  });

  group('streaming placement', () {
    /// Draws a timeline whose run streams a reply of [text], over [band].
    Widget streamingTimeline(String text, ExecutionTracker band) {
      final question = TextMessage.create(
        id: 'question',
        user: ChatUser.user,
        text: 'What should I fill in?',
      );
      return scoped(
        SizedBox(
          height: 800,
          child: MessageTimeline(
            roomId: 'r',
            messages: [question],
            messageStates: const {},
            executionTrackers: {'reply': band},
            activeRunId: 'run-1',
            streamingState: TextStreaming(
              messageId: 'reply',
              user: ChatUser.assistant,
              text: text,
            ),
          ),
        ),
        bands: {'reply': band},
        messages: [question],
      );
    }

    testWidgets('a fence closing mid-stream moves the surface into the reply',
        (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(
        streamingTimeline('Before the form.\n\n```a2ui\n$_a2uiId', band),
      );
      await tester.pump();
      expect(find.byType(A2uiPendingSurface), findsOneWidget);
      expect(find.textContaining(_a2uiId), findsNothing);
      expect(find.text(_prompt), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(A2uiSurfaceSlot),
          matching: find.text(_prompt),
        ),
        findsOneWidget,
      );

      await tester.pumpWidget(
        streamingTimeline(
          'Before the form.\n\n```a2ui\n$_a2uiId\n```\n\nAfter',
          band,
        ),
      );
      await tester.pump();
      expect(find.text(_prompt), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(A2uiInlineSurface),
          matching: find.text(_prompt),
        ),
        findsOneWidget,
      );
    });

    testWidgets('what the user typed moves with the surface into the reply', (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      await tester.pumpWidget(
        streamingTimeline('Before the form.\n\n```a2ui\n$_a2uiId', band),
      );
      await tester.pump();
      await tester.enterText(
        find.descendant(
          of: find.byType(A2uiSurfaceSlot),
          matching: find.byType(TextField),
        ),
        'Ada',
      );

      await tester.pumpWidget(
        streamingTimeline(
          'Before the form.\n\n```a2ui\n$_a2uiId\n```\n\nAfter',
          band,
        ),
      );
      await tester.pump();

      expect(
        find.descendant(
          of: find.byType(A2uiInlineSurface),
          matching: find.text('Ada'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a surface arriving after its fence fills the fence in', (
      tester,
    ) async {
      final activities = Signal<List<ActivityRecord>>(const []);
      final band = ExecutionTracker(
        activities: activities,
        logger: testLogger(),
      );
      addTearDown(band.dispose);
      final reply = _replyPlacing(_a2uiId);
      await tester.pumpWidget(
        scoped(
          TextMessageTile(isStreaming: true, roomId: 'r', message: reply),
          bands: {'earlier': band},
          messages: [reply],
        ),
      );
      await tester.pump();
      expect(find.byType(SoliplexShimmer), findsOneWidget);

      activities.value = [a2uiSurfaceRecord(nameFormContent())];
      await tester.pump();

      expect(find.byType(SoliplexShimmer), findsNothing);
      expect(
        find.descendant(
          of: find.byType(A2uiInlineSurface),
          matching: find.text(_prompt),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a closed a2ui fence placing nothing is code while streaming', (
      tester,
    ) async {
      final reply = TextMessage.create(
        id: 'reply',
        user: ChatUser.assistant,
        text: 'Before.\n\n```a2ui\n{"not": "an id"}\n{}\n```\n\nAfter',
      );

      await tester.pumpWidget(
        scoped(
          TextMessageTile(isStreaming: true, roomId: 'r', message: reply),
          messages: [reply],
        ),
      );
      await tester.pump();

      expect(find.byType(SoliplexShimmer), findsNothing);
      expect(find.textContaining('"not"'), findsOneWidget);
    });

    testWidgets('a fence still waiting when the reply ends says it is missing',
        (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final reply = _replyPlacing('ui-9');
      Widget tile({required bool isStreaming}) => scoped(
            TextMessageTile(
              isStreaming: isStreaming,
              roomId: 'r',
              message: reply,
            ),
            messages: [reply],
          );
      await tester.pumpWidget(tile(isStreaming: true));
      await tester.pump();
      expect(find.byType(SoliplexShimmer), findsOneWidget);

      await tester.pumpWidget(tile(isStreaming: false));
      await tester.pump();

      expect(find.byType(SoliplexShimmer), findsNothing);
      expect(find.text(_missingNote), findsOneWidget);
      expect(
        sink.records.map((record) => record.message),
        contains(_missingLog),
      );
    });

    testWidgets('a streaming reply draws the surface it places only once', (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      final question = TextMessage.create(
        id: 'question',
        user: ChatUser.user,
        text: 'What should I fill in?',
      );

      await tester.pumpWidget(
        scoped(
          SizedBox(
            height: 800,
            child: MessageTimeline(
              roomId: 'r',
              messages: [question],
              messageStates: const {},
              executionTrackers: {'reply': band},
              activeRunId: 'run-1',
              streamingState: const TextStreaming(
                messageId: 'reply',
                user: ChatUser.assistant,
                text: 'Before the form.\n\n```a2ui\n$_a2uiId\n```\n\n'
                    'After the form.',
              ),
            ),
          ),
          bands: {'reply': band},
          messages: [question],
        ),
      );
      await tester.pump();

      expect(find.text(_prompt), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(A2uiInlineSurface),
          matching: find.text(_prompt),
        ),
        findsOneWidget,
      );
    });
  });

  group('read-only turns', () {
    testWidgets('a surface marked read-only takes no input', (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(
        scoped(
          A2uiReadOnly(
            readOnly: true,
            child: A2uiSurfaceSlot(tracker: band),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Submit'), warnIfMissed: false);
      await tester.pump();

      expect(find.text(_prompt), findsOneWidget);
      expect(actions, isEmpty);
    });

    /// Draws a reply placing the name form, its turn [readOnly].
    Future<void> pumpPlacedForm(
      WidgetTester tester, {
      required bool readOnly,
    }) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      final reply = _replyPlacing(_a2uiId);
      await tester.pumpWidget(
        scoped(
          A2uiReadOnly(
            readOnly: readOnly,
            child: TextMessageTile(
              isStreaming: false,
              roomId: 'r',
              message: reply,
            ),
          ),
          bands: {'earlier': band},
          messages: [reply],
        ),
      );
      await tester.pump();
    }

    testWidgets('a placed surface of the latest turn takes input', (
      tester,
    ) async {
      await pumpPlacedForm(tester, readOnly: false);

      await tester.tap(find.text('Submit'));
      await tester.pump();

      expect(actions, hasLength(1));
    });

    testWidgets('a placed surface marked read-only takes no input', (
      tester,
    ) async {
      await pumpPlacedForm(tester, readOnly: true);

      await tester.tap(find.text('Submit'), warnIfMissed: false);
      await tester.pump();

      expect(find.text(_prompt), findsOneWidget);
      expect(actions, isEmpty);
    });

    testWidgets('a placed surface takes no input while the thread runs', (
      tester,
    ) async {
      enabled.value = false;
      // What the view sends, before the scope drops it.
      final sent = <A2uiSurfaceAction>[];
      final subscription = store.actions.listen(sent.add);
      addTearDown(subscription.cancel);
      await pumpPlacedForm(tester, readOnly: false);

      await tester.tap(find.text('Submit'), warnIfMissed: false);
      await tester.pump();

      expect(find.text(_prompt), findsOneWidget);
      expect(sent, isEmpty);
    });

    testWidgets(
        "the latest reply placing an earlier turn's surface takes input "
        'there, and the earlier slot holds only a note', (tester) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);
      final messages = [
        TextMessage.create(id: 'u1', user: ChatUser.user, text: 'Hi'),
        _plainReply('a1', runId: 'run-1'),
        TextMessage.create(id: 'u2', user: ChatUser.user, text: 'Show again'),
        _replyPlacing(_a2uiId, id: 'a2', runId: 'run-2'),
      ];
      await tester.pumpWidget(
        scoped(
          SizedBox(
            height: 800,
            child: MessageTimeline(
              roomId: 'r',
              messages: messages,
              messageStates: const {},
              executionTrackers: {'a1': band},
            ),
          ),
          bands: {'a1': band},
        ),
      );
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'Ada');
      await tester.ensureVisible(find.text('Submit'));
      await tester.tap(find.text('Submit'));
      await tester.pump();

      expect(
        find.descendant(
          of: find.byType(A2uiInlineSurface),
          matching: find.text(_prompt),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(A2uiSurfaceSlot),
          matching: find.text(_movedNote),
        ),
        findsOneWidget,
      );
      expect(actions.single.userAction['context'], {'name': 'Ada'});
    });

    testWidgets('the timeline marks only turns before the last user message', (
      tester,
    ) async {
      final messages = [
        TextMessage.create(id: 'u1', user: ChatUser.user, text: 'Hi'),
        TextMessage.create(
          id: 'a1',
          user: ChatUser.assistant,
          text: 'First reply',
        ),
        TextMessage.create(id: 'u2', user: ChatUser.user, text: 'Typed answer'),
        TextMessage.create(
          id: 'a2',
          user: ChatUser.assistant,
          text: 'Second reply',
        ),
      ];

      await tester.pumpWidget(
        _wrap(
          SizedBox(
            height: 800,
            child: MessageTimeline(
              roomId: 'r',
              messages: messages,
              messageStates: const {},
            ),
          ),
        ),
      );
      await tester.pump();

      bool readOnlyAt(String text) => tester
          .widget<A2uiReadOnly>(
            find
                .ancestor(
                  of: find.text(text),
                  matching: find.byType(A2uiReadOnly),
                )
                .first,
          )
          .readOnly;
      expect(readOnlyAt('First reply'), isTrue);
      expect(readOnlyAt('Second reply'), isFalse);
    });
  });
}
