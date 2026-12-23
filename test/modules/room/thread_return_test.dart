import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_agent/soliplex_agent.dart';

import 'package:soliplex_frontend/src/modules/auth/auth_session.dart';
import 'package:soliplex_frontend/src/modules/room/lay_out_timeline.dart';
import 'package:soliplex_frontend/src/stores/run_registry.dart';
import 'package:soliplex_frontend/src/modules/room/thread_view_state.dart';
import 'package:soliplex_frontend/src/modules/room/ui/a2ui/a2ui_surface_slot.dart';

import '../../helpers/a2ui_fixtures.dart';
import '../../helpers/fakes.dart';
import '../../helpers/live_session.dart';

/// Leaving a thread and coming back to it. The run the user watched is held by
/// the registry, which is what the returning view shows first; the backend has
/// since recorded more than that about every run it finished.

const _key = (serverId: 'test-server', roomId: 'room-1', threadId: 'thread-1');

List<BaseEvent> _reasoning(String id, String delta) => [
      ReasoningMessageStartEvent(messageId: id),
      ReasoningMessageContentEvent(messageId: id, delta: delta),
      ReasoningMessageEndEvent(messageId: id),
    ];

List<BaseEvent> _says(String messageId, String text) => [
      TextMessageStartEvent(messageId: messageId),
      TextMessageContentEvent(messageId: messageId, delta: text),
      TextMessageEndEvent(messageId: messageId),
    ];

List<BaseEvent> _call(String toolCallId, {String? parent}) => [
      ToolCallStartEvent(
        toolCallId: toolCallId,
        toolCallName: 'search',
        parentMessageId: parent,
      ),
      ToolCallEndEvent(toolCallId: toolCallId),
      ToolCallResultEvent(
        messageId: 'tr-$toolCallId',
        toolCallId: toolCallId,
        content: 'ok',
      ),
    ];

/// A run that speaks, looks something up, then answers: two replies, each
/// with a band of its own.
List<BaseEvent> _speaksWorksAnswers(String runId) => [
      RunStartedEvent(threadId: 'thread-1', runId: runId),
      ..._reasoning('r1', 'let me look'),
      ..._says('m1', 'Let me look that up.'),
      ..._call('c1', parent: 'm1'),
      ..._reasoning('r2', 'enough to answer'),
      ..._says('m2', 'Below 2,000 ft AGL.'),
      RunFinishedEvent(threadId: 'thread-1', runId: runId),
    ];

Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late StoredHistoryApi api;
  late AuthSession auth;
  late RunRegistry registry;

  /// The thread as the runtime holds it, which outlives each view of it.
  late ThreadState thread;

  setUpAll(registerLiveSessionFallbacks);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = StoredHistoryApi();
    auth = AuthSession(refreshService: FakeTokenRefreshService());
    registry = RunRegistry(servers: emptyServers());
    thread = ThreadState('thread-1');
  });

  tearDown(() => registry.dispose());

  /// Views already left, which teardown must not dispose a second time.
  final left = <ThreadViewState>{};

  /// Navigates away from [view], as the room does when another thread opens.
  void leave(ThreadViewState view) {
    view.dispose();
    left.add(view);
  }

  ThreadViewState open() {
    final view = ThreadViewState(
      connection: ServerConnection(
        serverId: 'test-server',
        api: api,
        agUiStreamClient: FakeAgUiStreamClient(),
      ),
      auth: auth,
      roomId: 'room-1',
      threadId: 'thread-1',
      thread: thread,
      registry: registry,
      followRun: neverFollowed,
      contextWindow: Signal<int?>(null),
    );
    addTearDown(() {
      if (!left.remove(view)) view.dispose();
    });
    return view;
  }

  /// Opens the thread on the [stored] runs, sends from it as the room does,
  /// and streams [events] into the run, one at a time.
  Future<(ThreadViewState, LiveSession)> sendIn(
    List<StoredRun> stored, {
    required String runId,
    required List<BaseEvent> events,
  }) async {
    api.stored = stored;
    final view = open();
    await _settle();
    final live = startLiveSession(
      key: _key,
      runId: runId,
      thread: thread,
    );
    registry.register(_key, live.session);
    view.attachSession(live.session);
    await _settle();
    for (final event in events) {
      live.events.add(event.toJson());
      await Future<void>.delayed(Duration.zero);
    }
    await _settle();
    return (view, live);
  }

  /// What the room would render for [view] right now.
  List<RenderedTile> tilesOf(ThreadViewState view) {
    final loaded = view.messages.value as MessagesLoaded;
    return layOutTimeline(
      messages: loaded.messages,
      bands: view.executionTrackers,
      outcomes: loaded.runOutcomes,
      streaming: view.streamingState.value,
      activeRunId: view.activeRunId.value,
    ).tiles;
  }

  RenderedTile? tileOf(ThreadViewState view, String messageId) {
    for (final tile in tilesOf(view)) {
      if (tile.message.id == messageId) return tile;
    }
    return null;
  }

  test(
      'a reload shows the question once when the stream dropped before the '
      'run started', () async {
    final (view, live) = await sendIn(const [], runId: 'run-1', events: []);
    live.events.addError(const NetworkException(message: 'connection reset'));
    await _settle();
    expect(view.sessionState.value, isNull, reason: 'precondition');

    final question = live.sent.single.messages!.single;
    api.stored = [
      (
        runId: 'run-1',
        userMessageId: question.id!,
        prompt: 'Q',
        events: _speaksWorksAnswers('run-1'),
      ),
    ];
    await view.refresh();

    final loaded = view.messages.value as MessagesLoaded;
    expect(
      [
        for (final message in loaded.messages)
          if (message.user == ChatUser.user) message.id,
      ],
      [question.id],
    );
    expect(tileOf(view, 'm1'), isNotNull);
  });

  group('after a restart, a reply a newer message was sent without', () {
    /// Opens the thread of two questions, the second sent without the reply to
    /// the first, which is [first].
    Future<ThreadViewState> openThread(List<BaseEvent> first) async {
      StoredRunJson run(
        String runId,
        String? parentRunId,
        List<String> asked,
        List<BaseEvent> events,
      ) =>
          (
            runId: runId,
            parentRunId: parentRunId,
            runInput: {
              'messages': [
                for (final question in asked)
                  {'role': 'user', 'id': 'u-$question', 'content': question},
              ],
            },
            events: [
              for (final event in [
                RunStartedEvent(threadId: 'thread-1', runId: runId),
                ...events,
                RunFinishedEvent(threadId: 'thread-1', runId: runId),
              ])
                event.toJson(),
            ],
          );
      api.nextThreadRuns = await storedRunsFromJson([
        run('run-1', null, ['Name a fruit'], first),
        run(
          'run-2',
          'run-1',
          ['Name a fruit', 'Name a colour'],
          _says('m-blue', 'Blue'),
        ),
      ]);
      final view = open();
      await _settle();
      return view;
    }

    test('is shown with the note under it, and is not in the next send',
        () async {
      final view = await openThread(_says('m-mango', 'Mango'));

      expect(
        [
          for (final (:message, band: _, besideReply: _) in tilesOf(view))
            switch (message) {
              TextMessage(:final text) => text,
              NoResponseTile(:final reason) => reason,
              _ => message,
            },
        ],
        [
          'Name a fruit',
          'Mango',
          TerminalReason.leftOut,
          'Name a colour',
          'Blue',
        ],
      );
      expect(
        [
          for (final message in thread.runs.history.transcript.messages)
            message.id,
        ],
        ['u-Name a fruit', 'u-Name a colour', 'm-blue'],
      );
    });

    test('shows its thinking, tool calls and surface', () async {
      final view = await openThread([
        ..._reasoning('r1', 'fruit, fruit'),
        ..._call('c1'),
        ActivitySnapshotEvent(
          messageId: 'a2ui-surface-c1',
          activityType: a2uiSurfaceActivityType,
          content: nameFormContent(),
        ),
        ..._says('m-mango', 'Mango'),
      ]);

      final band = tileOf(view, 'm-mango')!.band!;
      expect(band.thinkingBlocks.value, ['fruit, fruit']);
      expect(
        [for (final step in band.steps.value) step.label],
        contains(contains('search')),
      );
      expect(
        a2uiSurfaceIds(band.timeline.value, band.activities.value),
        ['a2ui-surface-c1'],
      );
    });

    test('is a surface alone, and has the note', () async {
      final view = await openThread([
        ..._call('c1'),
        ActivitySnapshotEvent(
          messageId: 'a2ui-surface-c1',
          activityType: a2uiSurfaceActivityType,
          content: nameFormContent(),
        ),
      ]);

      final tile = tileOf(view, noResponseMessageId('run-1'))!;
      expect((tile.message as NoResponseTile).reason, TerminalReason.leftOut);
      expect(tile.band, isNotNull);
    });
  });

  test(
      'a run stopped partway through its reply keeps it, and says it was '
      'cancelled, live, after coming back and after a reload', () async {
    final events = [
      RunStartedEvent(threadId: 'thread-1', runId: 'run-1'),
      ..._says('m1', 'Mango'),
      RunFinishedEvent(threadId: 'thread-1', runId: 'run-1'),
    ];
    final (view, live) = await sendIn(
      const [],
      runId: 'run-1',
      events: [
        ...events.take(2),
        const TextMessageContentEvent(messageId: 'm1', delta: 'Man'),
      ],
    );
    void expectStopped(ThreadViewState view) {
      final [_, reply, notice] = tilesOf(view);
      expect((reply.message as TextMessage).text, 'Man');
      expect(
        (notice.message as NoResponseTile).reason,
        TerminalReason.cancelled,
      );
      expect(notice.besideReply, isTrue);
    }

    live.session.cancel();
    await _settle();
    expectStopped(view);
    leave(view);

    api.stored = [
      (
        runId: 'run-1',
        userMessageId: live.sent.single.messages!.single.id!,
        prompt: 'Q',
        events: events,
      ),
    ];
    final back = open();
    expectStopped(back);
    await _settle();
    expectStopped(back);
  });

  test('a run stopped here still shows as stopped after a reload', () async {
    final events = _speaksWorksAnswers('run-1');
    final (view, live) = await sendIn(
      const [],
      runId: 'run-1',
      events: events.take(events.length - 4).toList(),
    );
    live.session.cancel();
    await _settle();

    api.stored = [
      (
        runId: 'run-1',
        userMessageId: live.sent.single.messages!.single.id!,
        prompt: 'Q',
        events: events,
      ),
    ];
    await view.refresh();

    final loaded = view.messages.value as MessagesLoaded;
    expect(
      loaded.runOutcomes['run-1']?.reason,
      TerminalReason.cancelled,
      reason: 'the next send does not carry the answer the backend finished',
    );
    expect(tileOf(view, 'm1'), isNotNull);
    expect(tileOf(view, 'm2'), isNull);
  });

  test('a run cut off here shows only the bands of its stored events',
      () async {
    final events = _speaksWorksAnswers('run-1');
    final (view, live) = await sendIn(
      const [],
      runId: 'run-1',
      events: [events.first, ..._reasoning('r1', 'let me look')],
    );
    live.events.addError(const NetworkException(message: 'connection reset'));
    await _settle();
    expect(
      view.executionTrackers.keys,
      [noResponseMessageId('run-1')],
      reason: 'precondition: nothing has spoken, so the run keys its band',
    );

    api.stored = [
      (
        runId: 'run-1',
        userMessageId: live.sent.single.messages!.single.id!,
        prompt: 'Q',
        events: events,
      ),
    ];
    await view.refresh();

    expect(view.executionTrackers.keys, ['m1', 'm2']);
  });

  test('a finished run keeps every band after navigating back', () async {
    final events = _speaksWorksAnswers('run-1');
    final (view, live) = await sendIn(
      const [],
      runId: 'run-1',
      events: events,
    );
    await live.events.close();
    await _settle();
    expect(tileOf(view, 'm1')?.band, isNotNull, reason: 'precondition');
    leave(view);

    api.stored = [
      (runId: 'run-1', userMessageId: 'u1', prompt: 'Q', events: events),
    ];
    final back = open();
    await _settle();

    expect(
      tileOf(back, 'm1')?.band?.thinkingBlocks.value,
      equals(['let me look']),
      reason: 'the first reply lost its band on the way back',
    );
    expect(
      tileOf(back, 'm2')?.band?.thinkingBlocks.value,
      equals(['enough to answer']),
      reason: 'the answer lost its band on the way back',
    );
  });

  test('a thread shows its bands on the way back before the load lands',
      () async {
    final (view, live) = await sendIn(
      const [],
      runId: 'run-1',
      events: _speaksWorksAnswers('run-1'),
    );
    await live.events.close();
    await _settle();
    leave(view);

    final back = open();

    expect(
      tileOf(back, 'm1')?.band?.thinkingBlocks.value,
      ['let me look'],
      reason: 'a send cancels the load, which would leave them out for good',
    );
  });

  test(
      'a run stopped before it spoke stays stopped when the backend stores '
      'its answer', () async {
    final (view, live) = await sendIn(
      const [],
      runId: 'run-1',
      events: [
        RunStartedEvent(threadId: 'thread-1', runId: 'run-1'),
        const ReasoningMessageStartEvent(messageId: 'r1'),
        const ReasoningMessageContentEvent(messageId: 'r1', delta: 'let me'),
      ],
    );
    live.session.cancel();
    await _settle();
    expect(
      tilesOf(view).map((t) => t.message),
      contains(isA<NoResponseTile>()),
      reason: 'precondition: the stop shows as a stopped tile',
    );
    leave(view);

    // The backend runs a stopped run to its end and stores it.
    api.stored = [
      (
        runId: 'run-1',
        userMessageId: 'u1',
        prompt: 'Q',
        events: [
          RunStartedEvent(threadId: 'thread-1', runId: 'run-1'),
          ..._reasoning('r1', 'let me look'),
          ..._call('c1'),
          ..._says('m1', 'Below 2,000 ft AGL.'),
          RunFinishedEvent(threadId: 'thread-1', runId: 'run-1'),
        ],
      ),
    ];
    final back = open();
    await _settle();

    expect(
      tilesOf(back).map((t) => t.message).whereType<NoResponseTile>().single,
      isA<NoResponseTile>().having(
        (tile) => tile.reason,
        'reason',
        TerminalReason.cancelled,
      ),
    );
    expect(tileOf(back, 'm1'), isNull,
        reason: 'the next send does not carry the stored answer');
  });

  test('a run still in flight keeps its turn when history lacks it', () async {
    final earlier = <StoredRun>[
      (
        runId: 'run-0',
        userMessageId: 'u0',
        prompt: 'first',
        events: [
          RunStartedEvent(threadId: 'thread-1', runId: 'run-0'),
          ..._says('m0', 'First answer.'),
          RunFinishedEvent(threadId: 'thread-1', runId: 'run-0'),
        ],
      ),
    ];
    final (view, live) = await sendIn(
      earlier,
      runId: 'run-1',
      events: [
        RunStartedEvent(threadId: 'thread-1', runId: 'run-1'),
        ..._reasoning('r1', 'let me look'),
        const TextMessageStartEvent(messageId: 'm1'),
        const TextMessageContentEvent(messageId: 'm1', delta: 'Looking'),
      ],
    );
    leave(view);

    // The backend stores a run only once it finishes.
    api.stored = earlier;
    final back = open();
    await _settle();

    final shown = tilesOf(back);
    expect(
      shown.map((t) => t.message).whereType<TextMessage>().map((m) => m.text),
      equals(['first', 'First answer.', 'Q', 'Looking']),
      reason: 'the turn in flight is not in history and must stay',
    );
    expect(
      tileOf(back, 'm1')?.band?.thinkingBlocks.value,
      equals(['let me look']),
      reason: 'the live band stays on the reply streaming it',
    );

    live.events
      ..add(
        const TextMessageContentEvent(messageId: 'm1', delta: ' it up.')
            .toJson(),
      )
      ..add(const TextMessageEndEvent(messageId: 'm1').toJson())
      ..add(RunFinishedEvent(threadId: 'thread-1', runId: 'run-1').toJson());
    await live.events.close();
    await _settle();

    expect(
      (tileOf(back, 'm1')?.message as TextMessage?)?.text,
      equals('Looking it up.'),
      reason: 'the answer finishes streaming in place',
    );
  });

  test('a run whose stream failed before the backend stored it stays failed',
      () async {
    final (view, live) = await sendIn(
      const [],
      runId: 'run-1',
      events: const [],
    );
    // The stream closes before the backend sends a thing.
    await live.events.close();
    await _settle();
    expect(
      tilesOf(view).map((t) => t.message),
      contains(isA<NoResponseTile>()),
      reason: 'precondition: the failure shows as an outcome tile',
    );
    leave(view);

    api.stored = const [];
    final back = open();
    await _settle();

    final shown = tilesOf(back).map((t) => t.message).toList();
    expect(
      shown.whereType<NoResponseTile>().map((t) => (t.runId, t.reason)),
      equals([('run-1', TerminalReason.failed)]),
      reason: 'history knows nothing of this run, so the view keeps it',
    );
    expect(
      shown.whereType<TextMessage>().map((m) => m.text),
      equals(['Q']),
      reason: 'the message that started it stays too',
    );
  });

  test('a fetch that fails on the way back keeps the restored thread',
      () async {
    final events = _speaksWorksAnswers('run-1');
    final (view, live) = await sendIn(
      const [],
      runId: 'run-1',
      events: events,
    );
    await live.events.close();
    await _settle();
    final before = tilesOf(view).map((t) => t.message.id).toList();
    leave(view);

    api.nextThreadHistoryError = Exception('offline');
    final back = open();
    await _settle();

    expect(back.messages.value, isA<MessagesLoaded>());
    expect(
      tilesOf(back).map((t) => t.message.id),
      equals(before),
      reason: 'a failed fetch must not take away what the registry restored',
    );
  });
}
