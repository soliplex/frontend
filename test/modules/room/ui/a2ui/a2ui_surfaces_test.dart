import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_agent/soliplex_agent.dart' hide State;
import 'package:soliplex_design/soliplex_design.dart';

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
  late StreamController<Uri> urlsToOpen;

  setUp(() {
    urlsToOpen = StreamController<Uri>.broadcast();
    store = A2uiSurfaceStore(
      catalog: soliplexA2uiCatalog(openUrl: urlsToOpen.add),
    );
    enabled = Signal<bool>(true);
    actions = [];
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
    });

    testWidgets('draws nothing outside a scope', (tester) async {
      final band = _bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(_wrap(A2uiSurfaceSlot(tracker: band)));
      await tester.pump();

      expect(find.text('What should I call you?'), findsNothing);
    });

    testWidgets("reports a submit with what the user typed", (tester) async {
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
    late List<String> launched;
    late bool aHandlerOpens;

    setUp(() {
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      launched = [];
      aHandlerOpens = true;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'launch') return null;
        launched.add((call.arguments as Map)['url'] as String);
        return aHandlerOpens;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    });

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
      expect(launched, isEmpty);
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
      expect(launched, isEmpty);
    });

    testWidgets('opens the address shown when confirmed', (tester) async {
      await tapOpen(tester);

      await tester.tap(find.widgetWithText(SoliplexButton, 'Open'));
      await tester.pumpAndSettle();

      expect(launched, [typedUrl]);
      expect(find.text("Couldn't open this address."), findsNothing);
    });

    testWidgets('says so when no app opens the address', (tester) async {
      aHandlerOpens = false;
      await tapOpen(tester);

      await tester.tap(find.widgetWithText(SoliplexButton, 'Open'));
      await tester.pumpAndSettle();

      expect(launched, [typedUrl]);
      expect(find.text("Couldn't open this address."), findsOneWidget);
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
