import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_design/soliplex_design.dart';

import 'package:soliplex_frontend/src/modules/room/execution_tracker.dart';
import 'package:soliplex_frontend/src/modules/room/message_expansions.dart';
import 'package:soliplex_frontend/src/modules/room/room_providers.dart';
import 'package:soliplex_frontend/src/modules/room/ui/a2ui/a2ui_scope.dart';
import 'package:soliplex_frontend/src/modules/room/ui/execution/execution_timeline.dart';
import 'package:soliplex_frontend/src/modules/room/ui/execution/phase_indicator.dart';
import 'package:soliplex_frontend/src/modules/room/ui/execution/thinking_block.dart';
import 'package:soliplex_frontend/src/modules/room/ui/message_caption.dart';
import 'package:soliplex_frontend/src/modules/room/ui/no_response_tile_widget.dart';

import '../../../helpers/a2ui_fixtures.dart';
import '../../../helpers/test_logger.dart';

Widget _wrap(Widget child, {MessageExpansions? store}) => ProviderScope(
      overrides: [
        messageExpansionsProvider
            .overrideWithValue(store ?? MessageExpansions()),
      ],
      child: MaterialApp(home: Scaffold(body: child)),
    );

NoResponseTile _tile({
  required TerminalReason reason,
  String thinkingText = 'reasoning',
  String? errorDetail,
}) =>
    switch (reason) {
      TerminalReason.failed => NoResponseTile.failed(
          runId: 'run-1',
          createdAt: DateTime(2026),
          thinkingText: thinkingText,
          errorDetail: errorDetail ?? '',
        ),
      TerminalReason.cancelled => NoResponseTile.cancelled(
          runId: 'run-1',
          createdAt: DateTime(2026),
          thinkingText: thinkingText,
        ),
      TerminalReason.finished => NoResponseTile.finished(
          runId: 'run-1',
          createdAt: DateTime(2026),
          thinkingText: thinkingText,
        ),
      TerminalReason.leftOut => NoResponseTile.leftOut(
          runId: 'run-1',
          createdAt: DateTime(2026),
          thinkingText: thinkingText,
        ),
    };

void main() {
  testWidgets('shows a timestamp caption', (tester) async {
    await tester.pumpWidget(_wrap(
      NoResponseTileWidget(
        roomId: 'r',
        besideReply: false,
        message: NoResponseTile.finished(
          runId: 'run-1',
          createdAt: DateTime(2020, 3, 3, 9, 3),
          thinkingText: 'thinking',
        ),
      ),
    ));

    expect(find.byType(MessageCaption), findsOneWidget);
    expect(find.text('Mar 3, 2020 · 9:03 AM'), findsOneWidget);
  });

  testWidgets('finished renders the info icon', (tester) async {
    await tester.pumpWidget(_wrap(
      NoResponseTileWidget(
        roomId: 'r',
        besideReply: false,
        message: _tile(reason: TerminalReason.finished),
      ),
    ));

    expect(find.byIcon(Icons.info_outline), findsOneWidget);
  });

  testWidgets('failed without detail says the run gave no response',
      (tester) async {
    await tester.pumpWidget(_wrap(
      NoResponseTileWidget(
        roomId: 'r',
        besideReply: false,
        message: _tile(reason: TerminalReason.failed),
      ),
    ));

    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(find.text('Run failed without a response'), findsOneWidget);
    expect(find.byTooltip('Copy'), findsNothing);
  });

  testWidgets('failed with detail renders "Run failed: <error>"',
      (tester) async {
    await tester.pumpWidget(_wrap(
      NoResponseTileWidget(
        roomId: 'r',
        besideReply: false,
        message: _tile(
          reason: TerminalReason.failed,
          errorDetail: 'rate limit exceeded',
        ),
      ),
    ));

    expect(find.text('Run failed: rate limit exceeded'), findsOneWidget);
    expect(
      find.text('Run failed without a response'),
      findsNothing,
      reason: 'detail must replace the generic copy, not append to it',
    );
  });

  testWidgets('cancelled renders the cancel icon', (tester) async {
    await tester.pumpWidget(_wrap(
      NoResponseTileWidget(
        roomId: 'r',
        besideReply: false,
        message: _tile(reason: TerminalReason.cancelled),
      ),
    ));

    expect(find.byIcon(Icons.cancel_outlined), findsOneWidget);
  });

  testWidgets('thinking text is displayed in an expansion tile',
      (tester) async {
    await tester.pumpWidget(_wrap(
      NoResponseTileWidget(
        roomId: 'r',
        besideReply: false,
        message: _tile(
          reason: TerminalReason.cancelled,
          thinkingText: 'I considered the options',
        ),
      ),
    ));

    expect(find.text('Thinking...'), findsOneWidget);
    await tester.tap(find.text('Thinking...'));
    await tester.pumpAndSettle();
    expect(find.text('I considered the options'), findsOneWidget);
  });

  testWidgets('empty thinking text hides the thinking block', (tester) async {
    await tester.pumpWidget(_wrap(
      NoResponseTileWidget(
        roomId: 'r',
        besideReply: false,
        message: _tile(reason: TerminalReason.failed, thinkingText: ''),
      ),
    ));

    expect(find.text('Thinking...'), findsNothing);
  });

  testWidgets(
      'beside a reply shows the reason, the note and the time, and leaves the '
      "author, the run's work and its reasoning to the reply", (tester) async {
    final band = ExecutionTracker(
      activities: Signal<List<ActivityRecord>>(const []),
      logger: testLogger(),
    );
    addTearDown(band.dispose);
    band.observe(const ThinkingStarted());
    band.observe(const ThinkingContent(delta: 'reasoning...'));
    band.observe(
      const ServerToolCallStarted(toolName: 'search', toolCallId: 'tc-1'),
    );

    await tester.pumpWidget(_wrap(NoResponseTileWidget(
      roomId: 'r',
      besideReply: true,
      executionTracker: band,
      streamingPhase: const RespondingPhase(),
      message: NoResponseTile.failed(
        runId: 'run-1',
        createdAt: DateTime(2020, 3, 3, 9, 3),
        thinkingText: 'reasoning',
        errorDetail: 'upstream said no',
      ),
      runId: 'run-1',
      onReportRun: (_) {},
    )));

    expect(find.text('Run failed: upstream said no'), findsOneWidget);
    expect(find.text('View or add a note'), findsOneWidget);
    expect(find.text('Mar 3, 2020 · 9:03 AM'), findsOneWidget);
    expect(find.text('Assistant'), findsNothing);
    expect(find.text('Thinking...'), findsNothing);
    expect(find.byType(ExecutionTimeline), findsNothing);
    expect(find.byType(ExecutionThinkingBlock), findsNothing);
    expect(find.byType(PhaseIndicator), findsNothing);
  });

  testWidgets(
      'beside a reply, a failure with only blank detail says it gave no '
      'reason', (tester) async {
    // The reply above it is a response, so the generic copy would deny it.
    await tester.pumpWidget(_wrap(NoResponseTileWidget(
      roomId: 'r',
      besideReply: true,
      message: _tile(reason: TerminalReason.failed, errorDetail: '  '),
    )));

    expect(find.text('Run failed, no reason given'), findsOneWidget);
    expect(find.text('Run failed without a response'), findsNothing);
    expect(find.byTooltip('Copy'), findsNothing);
  });

  for (final besideReply in [false, true]) {
    testWidgets(
        'a reply a newer message was sent without says so, and offers no '
        'report (besideReply: $besideReply)', (tester) async {
      await tester.pumpWidget(_wrap(NoResponseTileWidget(
        roomId: 'r',
        besideReply: besideReply,
        message: _tile(reason: TerminalReason.leftOut),
        runId: 'run-1',
        onReportRun: (_) {},
      )));

      expect(
        find.text(
          "A newer message was sent without this reply, so the assistant "
          "didn't see it.",
        ),
        findsOneWidget,
      );
      expect(find.byType(SoliplexButton), findsNothing);
    });

    testWidgets(
        'a failure copies its detail, without the label '
        '(besideReply: $besideReply)', (tester) async {
      String? copied;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(_wrap(NoResponseTileWidget(
        roomId: 'r',
        besideReply: besideReply,
        message: _tile(
          reason: TerminalReason.failed,
          errorDetail: 'rate limit exceeded',
        ),
      )));

      await tester.tap(find.byTooltip('Copy'));
      await tester.pump();

      expect(copied, 'rate limit exceeded');
    });
  }

  group('report affordance', () {
    testWidgets('failed offers reading or adding to the filed note',
        (tester) async {
      await tester.pumpWidget(_wrap(NoResponseTileWidget(
        roomId: 'r',
        besideReply: false,
        message: _tile(reason: TerminalReason.failed),
        runId: 'run-1',
        onReportRun: (_) {},
      )));

      expect(find.text('View or add a note'), findsOneWidget);
    });

    testWidgets('finished offers reporting a problem', (tester) async {
      await tester.pumpWidget(_wrap(NoResponseTileWidget(
        roomId: 'r',
        besideReply: false,
        message: _tile(reason: TerminalReason.finished),
        runId: 'run-1',
        onReportRun: (_) {},
      )));

      expect(find.text('Report a problem'), findsOneWidget);
    });

    testWidgets('cancelled offers nothing — it was the user\'s own stop',
        (tester) async {
      await tester.pumpWidget(_wrap(NoResponseTileWidget(
        roomId: 'r',
        besideReply: false,
        message: _tile(reason: TerminalReason.cancelled),
        runId: 'run-1',
        onReportRun: (_) {},
      )));

      expect(find.text('View or add a note'), findsNothing);
      expect(find.text('Report a problem'), findsNothing);
    });

    testWidgets('offers nothing without a run to file against', (tester) async {
      await tester.pumpWidget(_wrap(NoResponseTileWidget(
        roomId: 'r',
        besideReply: false,
        message: _tile(reason: TerminalReason.failed),
        onReportRun: (_) {},
      )));

      expect(find.text('View or add a note'), findsNothing);
    });

    testWidgets('reports the run the tile belongs to', (tester) async {
      final reported = <String>[];
      await tester.pumpWidget(_wrap(NoResponseTileWidget(
        roomId: 'r',
        besideReply: false,
        message: _tile(reason: TerminalReason.failed),
        runId: 'run-7',
        onReportRun: reported.add,
      )));

      await tester.tap(find.text('View or add a note'));
      await tester.pump();

      expect(reported, ['run-7']);
    });
  });

  group('a run whose band shows an A2UI surface', () {
    late A2uiSurfaceStore store;

    setUp(() => store = A2uiSurfaceStore());
    tearDown(() => store.dispose());

    NoResponseTileWidget tile(TerminalReason reason, ExecutionTracker band) =>
        NoResponseTileWidget(
          roomId: 'r',
          besideReply: false,
          executionTracker: band,
          message: _tile(reason: reason),
          runId: 'run-1',
          onReportRun: (_) {},
        );

    /// The tile of a run that ended for [reason] over [band], under a scope
    /// that feeds the store from [band].
    Widget scopedTile(TerminalReason reason, ExecutionTracker band) => _wrap(
          A2uiScope(
            store: store,
            enabled: Signal<bool>(true),
            onAction: (_) {},
            urlsToOpen: const Stream.empty(),
            openUrl: (_) async {},
            bands: {'run-1': band},
            child: SingleChildScrollView(child: tile(reason, band)),
          ),
        );

    testWidgets('finished shows the form as its answer, under its author', (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(scopedTile(TerminalReason.finished, band));
      await tester.pump();

      expect(find.text('What should I call you?'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Assistant')).dy,
        lessThan(tester.getTopLeft(find.text('What should I call you?')).dy),
      );
      expect(find.text('Run finished without a response'), findsNothing);
      expect(find.text('Report a problem'), findsNothing);
    });

    testWidgets('cancelled still says so, without denying the form', (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(scopedTile(TerminalReason.cancelled, band));
      await tester.pump();

      expect(find.text('What should I call you?'), findsOneWidget);
      expect(find.text('Run cancelled'), findsOneWidget);
      expect(find.text('Run cancelled without a response'), findsNothing);
    });

    testWidgets('failed still reports the failure, without denying the form', (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(scopedTile(TerminalReason.failed, band));
      await tester.pump();

      expect(find.text('What should I call you?'), findsOneWidget);
      expect(find.text('Run failed, no reason given'), findsOneWidget);
      expect(find.text('Run failed without a response'), findsNothing);
      expect(find.text('View or add a note'), findsOneWidget);
    });

    testWidgets('another kind of activity is not an answer', (tester) async {
      const progress = {'tool_call_id': 'call_1', 'status': 'working'};
      final band = ExecutionTracker(
        activities: Signal<List<ActivityRecord>>([
          const ActivityRecord(
            messageId: 'progress-1',
            activityType: 'progress',
            content: progress,
            timestamp: 0,
          ),
        ]),
        logger: testLogger(),
      )
        ..observe(
          const ServerToolCallStarted(toolCallId: 'call_1', toolName: 'search'),
        )
        ..observe(
          const ActivitySnapshot(
            messageId: 'progress-1',
            activityType: 'progress',
            content: progress,
          ),
        );
      addTearDown(band.dispose);

      await tester.pumpWidget(scopedTile(TerminalReason.finished, band));
      await tester.pump();

      expect(find.text('Run finished without a response'), findsOneWidget);
      expect(find.text('Report a problem'), findsOneWidget);
    });

    testWidgets('a surface the store cannot build is not an answer', (
      tester,
    ) async {
      final band = bandShowing({
        'a2ui_operations': [
          {
            'version': '1.0',
            'updateDataModel': {'surfaceId': 'orphan', 'path': '/'},
          },
        ],
      });
      addTearDown(band.dispose);

      await tester.pumpWidget(scopedTile(TerminalReason.finished, band));
      await tester.pump();

      expect(store.surface(a2uiSurfaceId).value, isNull);
      expect(store.isIncomplete(a2uiSurfaceId).value, isTrue);
      expect(find.text('Run finished without a response'), findsOneWidget);
      expect(find.text('Report a problem'), findsOneWidget);
    });

    testWidgets('a surface built with part of it turned away is not an answer',
        (tester) async {
      final band = bandShowing(partialNameFormContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(scopedTile(TerminalReason.finished, band));
      await tester.pump();

      expect(store.surface(a2uiSurfaceId).value, isNotNull);
      expect(store.isIncomplete(a2uiSurfaceId).value, isTrue);
      expect(find.text('Run finished without a response'), findsOneWidget);
      expect(find.text('Report a problem'), findsOneWidget);
    });

    testWidgets('a whole surface does not answer for a broken sibling', (
      tester,
    ) async {
      final band = bandShowingEach([
        nameFormContent(),
        partialNameFormContent(surfaceId: 'name_form_call_2'),
      ]);
      addTearDown(band.dispose);

      await tester.pumpWidget(scopedTile(TerminalReason.finished, band));
      await tester.pump();

      expect(store.isIncomplete('a2ui-surface-call_1').value, isFalse);
      expect(store.isIncomplete('a2ui-surface-call_2').value, isTrue);
      expect(find.text('Run finished without a response'), findsOneWidget);
      expect(find.text('Report a problem'), findsOneWidget);
    });

    testWidgets('a surface arriving after the tile is built is its answer', (
      tester,
    ) async {
      final activities = Signal<List<ActivityRecord>>(const []);
      final band =
          ExecutionTracker(activities: activities, logger: testLogger())
            ..observe(
              const ServerToolCallStarted(
                toolCallId: 'call_1',
                toolName: 'generate_a2ui',
              ),
            );
      addTearDown(band.dispose);

      await tester.pumpWidget(scopedTile(TerminalReason.finished, band));
      await tester.pump();
      expect(find.text('Run finished without a response'), findsOneWidget);

      final content = nameFormContent();
      activities.value = [
        ActivityRecord(
          messageId: a2uiSurfaceId,
          activityType: a2uiSurfaceActivityType,
          content: content,
          timestamp: 0,
        ),
      ];
      band.observe(
        ActivitySnapshot(
          messageId: a2uiSurfaceId,
          activityType: a2uiSurfaceActivityType,
          content: content,
        ),
      );
      await tester.pump();

      expect(find.text('What should I call you?'), findsOneWidget);
      expect(find.text('Run finished without a response'), findsNothing);
      expect(find.text('Report a problem'), findsNothing);
    });

    testWidgets('without a scope, nothing is drawn, so the notice stays', (
      tester,
    ) async {
      final band = bandShowing(nameFormContent());
      addTearDown(band.dispose);

      await tester.pumpWidget(
        _wrap(SingleChildScrollView(
          child: tile(TerminalReason.finished, band),
        )),
      );
      await tester.pump();

      expect(find.text('What should I call you?'), findsNothing);
      expect(find.text('Run finished without a response'), findsOneWidget);
      expect(find.text('Report a problem'), findsOneWidget);
    });
  });

  group('when the run ends', () {
    // The phase indicator leaves the head of the tile and the caption joins
    // its tail in the same frame. Nothing the reader holds open in between may
    // be rebuilt from scratch.
    Widget tile({required bool running, ExecutionTracker? band}) => _wrap(
          SingleChildScrollView(
            child: NoResponseTileWidget(
              roomId: 'r',
              besideReply: false,
              executionTracker: band,
              streamingPhase: running ? const RespondingPhase() : null,
              message: NoResponseTile.finished(
                runId: 'run-1',
                createdAt: running ? null : DateTime(2026),
                thinkingText: 'pondering',
              ),
            ),
          ),
        );

    testWidgets('keeps the band', (tester) async {
      final band = ExecutionTracker(
        activities: Signal<List<ActivityRecord>>(const []),
        logger: testLogger(),
      )
        ..observe(const ThinkingStarted())
        ..observe(const ThinkingContent(delta: 'pondering'));
      addTearDown(band.dispose);

      await tester.pumpWidget(tile(running: true, band: band));
      final timeline = tester.state(find.byType(ExecutionTimeline));
      final thinking = tester.state(find.byType(ExecutionThinkingBlock));
      await tester.pumpWidget(tile(running: false, band: band));

      expect(find.byType(MessageCaption), findsOneWidget);
      expect(tester.state(find.byType(ExecutionTimeline)), same(timeline));
      expect(tester.state(find.byType(ExecutionThinkingBlock)), same(thinking));
    });

    testWidgets('keeps the stored thinking block', (tester) async {
      await tester.pumpWidget(tile(running: true));
      final before = tester.state(find.byType(ExpansionTile));
      await tester.pumpWidget(tile(running: false));

      expect(find.byType(MessageCaption), findsOneWidget);
      expect(tester.state(find.byType(ExpansionTile)), same(before));
    });
  });
}
