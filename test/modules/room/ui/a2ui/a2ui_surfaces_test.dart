import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_agent/soliplex_agent.dart' hide State;
import 'package:soliplex_design/soliplex_design.dart';

import 'package:soliplex_frontend/src/modules/room/execution_tracker.dart';
import 'package:soliplex_frontend/src/modules/room/message_expansions.dart';
import 'package:soliplex_frontend/src/modules/room/room_providers.dart';
import 'package:soliplex_frontend/src/modules/room/ui/a2ui/a2ui_action_chip.dart';
import 'package:soliplex_frontend/src/modules/room/ui/a2ui/a2ui_inline_surface.dart';
import 'package:soliplex_frontend/src/modules/room/ui/a2ui/a2ui_scope.dart';
import 'package:soliplex_frontend/src/modules/room/ui/a2ui/a2ui_surface_slot.dart';
import 'package:soliplex_frontend/src/modules/room/ui/copy_button.dart';
import 'package:soliplex_frontend/src/modules/room/ui/markdown/flutter_markdown_plus_renderer.dart';
import 'package:soliplex_frontend/src/modules/room/ui/message_timeline.dart';
import 'package:soliplex_frontend/src/modules/room/ui/text_message_tile.dart';

import '../../../../helpers/test_logger.dart';

const _surfaceId = 'a2ui-surface-call_1';

/// The A2UI id [_nameForm]'s surface has, which a reply's fence names.
const _a2uiId = 'name_form_call_1';

const _prompt = 'What should I call you?';

/// A reply that places [surfaceId] between two paragraphs.
TextMessage _replyPlacing(String surfaceId, {String id = 'reply'}) =>
    TextMessage.create(
      id: id,
      user: ChatUser.assistant,
      text: 'Before the form.\n\n```a2ui\n$surfaceId\n```\n\nAfter the form.',
    );

/// The backend's `a2ui_name_form`: a name field and a Submit button that
/// sends it back as `context.name`.
Map<String, dynamic> _nameForm({String prompt = 'What should I call you?'}) {
  Map<String, dynamic> op(String kind, Map<String, dynamic> body) => {
        'version': '1.0',
        kind: {'surfaceId': 'name_form_call_1', ...body},
      };
  return {
    'a2ui_operations': [
      op('createSurface', {
        'catalogId':
            'https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json',
      }),
      op('updateComponents', {
        'components': [
          {'id': 'root', 'component': 'Card', 'child': 'form'},
          {
            'id': 'form',
            'component': 'Column',
            'children': ['prompt', 'field', 'submit'],
          },
          {'id': 'prompt', 'component': 'Text', 'text': prompt},
          {
            'id': 'field',
            'component': 'TextField',
            'label': 'Name',
            'value': {'@path': '/name'},
          },
          {
            'id': 'submit',
            'component': 'Button',
            'child': 'submit_label',
            'action': {
              'event': {
                'name': 'submit_name',
                'context': {
                  'name': {'@path': '/name'},
                },
              },
            },
          },
          {'id': 'submit_label', 'component': 'Text', 'text': 'Submit'},
        ],
      }),
      op('updateDataModel', {
        'path': '/',
        'value': {'name': ''},
      }),
    ],
  };
}

/// A band that called `generate_a2ui` and showed [content] as its surface.
ExecutionTracker _bandShowing(Map<String, dynamic> content) {
  final activities = Signal<List<ActivityRecord>>([
    ActivityRecord(
      messageId: _surfaceId,
      activityType: a2uiSurfaceActivityType,
      content: content,
      timestamp: 0,
    ),
  ]);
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

  setUp(() {
    store = A2uiSurfaceStore();
    enabled = Signal<bool>(true);
    actions = [];
  });

  tearDown(() => store.dispose());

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
          bands: bands,
          messages: messages,
          child: child,
        ),
      );

  group('A2uiSurfaceSlot', () {
    testWidgets("draws the band's surface under a scope", (tester) async {
      final band = _bandShowing(_nameForm());
      addTearDown(band.dispose);

      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      expect(find.text('What should I call you?'), findsOneWidget);
    });

    testWidgets('draws nothing outside a scope', (tester) async {
      final band = _bandShowing(_nameForm());
      addTearDown(band.dispose);

      await tester.pumpWidget(_wrap(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      expect(find.text('What should I call you?'), findsNothing);
    });

    testWidgets("reports a submit with what the user typed", (tester) async {
      final band = _bandShowing(_nameForm());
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
    });

    testWidgets('takes no action while the thread is running', (tester) async {
      final band = _bandShowing(_nameForm());
      addTearDown(band.dispose);
      enabled.value = false;
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      await tester.tap(find.text('Submit'), warnIfMissed: false);
      await tester.pump();

      expect(find.text('Submit'), findsOneWidget);
      expect(actions, isEmpty);
    });

    testWidgets('keeps what the user typed when the reply commits', (
      tester,
    ) async {
      final band = _bandShowing(_nameForm());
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
            content: _nameForm(),
          ),
        );
      addTearDown(band.dispose);
      activities.value = [
        ActivityRecord(
          messageId: _surfaceId,
          activityType: a2uiSurfaceActivityType,
          content: _nameForm(),
          timestamp: 0,
        ),
      ];
      await tester.pumpWidget(scoped(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      activities.value = [
        ActivityRecord(
          messageId: _surfaceId,
          activityType: a2uiSurfaceActivityType,
          content: _nameForm(prompt: 'Your name, please?'),
          timestamp: 1,
        ),
      ];
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Your name, please?'), findsOneWidget);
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

  group('inline placement', () {
    testWidgets("draws a surface where the reply's fence places it", (
      tester,
    ) async {
      final band = _bandShowing(_nameForm());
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

    testWidgets('the scope feeds a surface whose band no tile draws', (
      tester,
    ) async {
      final band = _bandShowing(_nameForm());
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
      final band = _bandShowing(_nameForm());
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
      expect(find.text('This interface is not available.'), findsNothing);
    });

    testWidgets('a finished reply says a surface it names is missing', (
      tester,
    ) async {
      final reply = _replyPlacing('ui-9');

      await tester.pumpWidget(
        scoped(
          TextMessageTile(isStreaming: false, roomId: 'r', message: reply),
          messages: [reply],
        ),
      );
      await tester.pump();

      expect(find.text('This interface is not available.'), findsOneWidget);
    });

    testWidgets('a fence outside a reply stays code', (tester) async {
      final band = _bandShowing(_nameForm());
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
      final band = _bandShowing(_nameForm());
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

    testWidgets('copying outside a scope leaves the fences out', (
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
      expect(copy, 'Before the form.\n\nAfter the form.');
    });
  });

  group('read-only turns', () {
    testWidgets('a surface marked read-only takes no input', (tester) async {
      final band = _bandShowing(_nameForm());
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
