import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:mocktail/mocktail.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_agent/src/orchestration/run_orchestrator.dart';
import 'package:soliplex_client/soliplex_client.dart'
    show AgUiStreamClient, SoliplexApi;
import 'package:test/test.dart';

import '../helpers/create_run_bodies.dart';

// ---------------------------------------------------------------------------
// Mocks
// ---------------------------------------------------------------------------

class MockSoliplexApi extends Mock implements SoliplexApi {}

class MockAgUiStreamClient extends Mock implements AgUiStreamClient {}

class MockLogger extends Mock implements Logger {}

class _FakeSimpleRunAgentInput extends Fake implements SimpleRunAgentInput {}

class _FakeCancelToken extends Fake implements CancelToken {}

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

const ThreadKey _key = (
  serverId: 'srv-1',
  roomId: 'room-1',
  threadId: 'thread-1',
);

const _runId = 'run-abc';

/// The id of the second run a test creates.
const _secondRunId = '$_runId-2';

/// The optimistic user echo the orchestrator put in the conversation.
TextMessage _echo(RunOrchestrator orchestrator) =>
    (orchestrator.currentState as CompletedState)
        .conversation
        .messages
        .whereType<TextMessage>()
        .firstWhere((m) => m.user == ChatUser.user);

/// The id of the run [runAgent] was called to start.
String _runIdOf(Invocation runAgent) =>
    (runAgent.positionalArguments[1] as SimpleRunAgentInput).runId!;

RunInfo _runInfo({String runId = _runId}) =>
    RunInfo(id: runId, threadId: _key.threadId, createdAt: DateTime(2026));

List<BaseEvent> _happyPathEvents({String runId = _runId}) => [
      RunStartedEvent(threadId: 'thread-1', runId: runId),
      const TextMessageStartEvent(messageId: 'msg-1'),
      const TextMessageContentEvent(messageId: 'msg-1', delta: 'Hello'),
      const TextMessageEndEvent(messageId: 'msg-1'),
      RunFinishedEvent(threadId: 'thread-1', runId: runId),
    ];

List<BaseEvent> _toolCallEvents({
  String runId = _runId,
  String toolName = 'weather',
}) =>
    [
      RunStartedEvent(threadId: 'thread-1', runId: runId),
      ToolCallStartEvent(toolCallId: 'tc-1', toolCallName: toolName),
      const ToolCallArgsEvent(toolCallId: 'tc-1', delta: '{"city":"NYC"}'),
      const ToolCallEndEvent(toolCallId: 'tc-1'),
      RunFinishedEvent(threadId: 'thread-1', runId: runId),
    ];

List<BaseEvent> _reasonsThenYields({
  String runId = _runId,
  String toolName = 'weather',
}) =>
    [
      RunStartedEvent(threadId: 'thread-1', runId: runId),
      const ReasoningMessageStartEvent(messageId: 'reason-1'),
      const ReasoningMessageContentEvent(
        messageId: 'reason-1',
        delta: 'weighing it',
      ),
      const ReasoningMessageEndEvent(messageId: 'reason-1'),
      ToolCallStartEvent(toolCallId: 'tc-1', toolCallName: toolName),
      const ToolCallArgsEvent(toolCallId: 'tc-1', delta: '{"city":"NYC"}'),
      const ToolCallEndEvent(toolCallId: 'tc-1'),
      RunFinishedEvent(threadId: 'thread-1', runId: runId),
    ];

List<BaseEvent> _resumeTextEvents({String runId = _runId}) => [
      RunStartedEvent(threadId: 'thread-1', runId: runId),
      const TextMessageStartEvent(messageId: 'msg-2'),
      const TextMessageContentEvent(messageId: 'msg-2', delta: 'Sunny'),
      const TextMessageEndEvent(messageId: 'msg-2'),
      RunFinishedEvent(threadId: 'thread-1', runId: runId),
    ];

ToolRegistry _registryWith({String toolName = 'weather'}) {
  return const ToolRegistry().register(
    ClientTool(
      definition: Tool(name: toolName, description: 'A test tool'),
      executor: (_, __) async => 'result',
    ),
  );
}

/// Adapts a test event stream to the orchestrator's `DecodeOutcome`
/// contract. Hand-written events have no source JSON, so `rawJson` is
/// `const {}`.
Stream<DecodeOutcome> _wrap(Stream<BaseEvent> s) =>
    s.map<DecodeOutcome>((e) => DecodedEvent(e, const {}));

List<ToolCallInfo> _executedTools() => [
      const ToolCallInfo(
        id: 'tc-1',
        name: 'weather',
        arguments: '{"city":"NYC"}',
        status: ToolCallStatus.completed,
        result: '72°F, sunny',
      ),
    ];

void main() {
  setUpAll(() {
    registerFallbackValue(_FakeSimpleRunAgentInput());
    registerFallbackValue(_FakeCancelToken());
    registerFallbackValue(Uri());
  });
  late int runsCreated;
  late MockSoliplexApi api;
  late MockAgUiStreamClient agUiStreamClient;
  late MockLogger logger;
  late RunOrchestrator orchestrator;

  late RunStore runs;

  setUp(() {
    runs = RunStore(_key.threadId);
    runsCreated = 0;
    api = MockSoliplexApi();
    agUiStreamClient = MockAgUiStreamClient();
    logger = MockLogger();
    orchestrator = RunOrchestrator(
      runs: runs,
      llmProvider: AgUiLlmProvider(
        api: api,
        agUiStreamClient: agUiStreamClient,
      ),
      toolRegistry: const ToolRegistry(),
      logger: logger,
    );
  });

  tearDown(() {
    orchestrator.dispose();
  });

  /// Gives each run a test creates an id of its own: [_runId], then
  /// [_secondRunId], and so on.
  void stubCreateRun() {
    when(
      () => api.createRun(any(), any(), parentRunId: any(named: 'parentRunId')),
    ).thenAnswer((_) async {
      runsCreated++;
      return _runInfo(
        runId: runsCreated == 1 ? _runId : '$_runId-$runsCreated',
      );
    });
  }

  void stubRunAgent({required Stream<BaseEvent> stream}) {
    when(
      () => agUiStreamClient.runAgent(
        any(),
        any(),
        cancelToken: any(named: 'cancelToken'),
        resumePolicy: any(named: 'resumePolicy'),
        onReconnectStatus: any(named: 'onReconnectStatus'),
      ),
    ).thenAnswer((_) => _wrap(stream));
  }

  group('happy path', () {
    test('streams to CompletedState', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);

      // Give stream time to complete
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());
      final completed = orchestrator.currentState as CompletedState;
      expect(completed.threadKey, equals(_key));
      expect(completed.runId, equals(_runId));
    });

    test('stateChanges emits transitions', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final states = <RunState>[];
      orchestrator.stateChanges.listen(states.add);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      // Expect: RunningState (initial), then updates per event, CompletedState
      expect(states.first, isA<RunningState>());
      expect(states.last, isA<CompletedState>());
    });

    test('currentState matches last emission', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      RunState? lastEmitted;
      orchestrator.stateChanges.listen((s) => lastEmitted = s);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, equals(lastEmitted));
    });

    test('existingRunId skips createRun', () async {
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      await orchestrator.startRun(
        key: _key,
        userMessage: [const TextPart('Hi')],
        existingRunId: _runId,
      );
      await Future<void>.delayed(Duration.zero);

      verifyNever(
        () =>
            api.createRun(any(), any(), parentRunId: any(named: 'parentRunId')),
      );
      expect(orchestrator.currentState, isA<CompletedState>());
    });

    test('stamps the user message with the run-start server time', () async {
      const startMs = 1782922475841;
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable([
          RunStartedEvent(
            threadId: 'thread-1',
            runId: _runId,
            timestamp: startMs,
          ),
          const TextMessageStartEvent(messageId: 'msg-1'),
          const TextMessageContentEvent(messageId: 'msg-1', delta: 'Hello'),
          const TextMessageEndEvent(messageId: 'msg-1'),
          const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
        ]),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      final completed = orchestrator.currentState as CompletedState;
      final userMessage = completed.conversation.messages
          .whereType<TextMessage>()
          .firstWhere((m) => m.user == ChatUser.user);
      expect(
        userMessage.createdAt,
        DateTime.fromMillisecondsSinceEpoch(startMs, isUtc: true),
      );
    });

    test('leaves the user message undated when the run start has no time',
        () async {
      // No server time to show, and the device clock is not one.
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable([
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
          const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
        ]),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      final completed = orchestrator.currentState as CompletedState;
      final userMessage = completed.conversation.messages
          .whereType<TextMessage>()
          .firstWhere((m) => m.user == ChatUser.user);
      expect(userMessage.createdAt, isNull);
    });
  });

  group('optimistic echo', () {
    // The echo is the only representation of the user's turn on screen while
    // the run is in flight, so dropping `parts` here loses an attached image
    // until a reload replays it from the server.
    test('carries the payload parts in order', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final png = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47]);
      await orchestrator.startRun(
        key: _key,
        userMessage: [
          const TextPart('look at '),
          ImagePart(bytes: png, mimeType: 'image/png'),
          const TextPart(' and say'),
        ],
      );
      await Future<void>.delayed(Duration.zero);

      final echo = _echo(orchestrator);
      expect(echo.parts, hasLength(3));
      expect((echo.parts![1] as ImagePart).mimeType, equals('image/png'));
      // Derived, never carried alongside: the image contributes no text, and
      // the runs join without a separator.
      expect(echo.text, equals('look at  and say'));
    });

    // A lone text run flattens to itself, which is what every caller that
    // sends plain text relies on.
    test('derives text from a single text run', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      expect(_echo(orchestrator).text, equals('Hi'));
    });
  });

  group('error', () {
    test('RunErrorEvent transitions to FailedState(serverError)', () async {
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable([
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
          const RunErrorEvent(message: 'backend error'),
        ]),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<FailedState>());
      final failed = orchestrator.currentState as FailedState;
      expect(failed.reason, equals(FailureReason.serverError));
      expect(failed.error, equals('backend error'));
    });

    test(
      'HTTP 401 TransportError transitions to FailedState(authExpired)',
      () async {
        stubCreateRun();
        stubRunAgent(
          stream: Stream.error(
            const TransportError('Unauthorized', statusCode: 401),
          ),
        );

        await orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Hi')]);
        await Future<void>.delayed(Duration.zero);

        expect(orchestrator.currentState, isA<FailedState>());
        final failed = orchestrator.currentState as FailedState;
        expect(failed.reason, equals(FailureReason.authExpired));
      },
    );

    test(
      'HTTP 429 TransportError transitions to FailedState(rateLimited)',
      () async {
        stubCreateRun();
        stubRunAgent(
          stream: Stream.error(
            const TransportError('Too many requests', statusCode: 429),
          ),
        );

        await orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Hi')]);
        await Future<void>.delayed(Duration.zero);

        expect(orchestrator.currentState, isA<FailedState>());
        final failed = orchestrator.currentState as FailedState;
        expect(failed.reason, equals(FailureReason.rateLimited));
      },
    );

    test(
      'stream ends without terminal event transitions to streamEndedEarly',
      () async {
        stubCreateRun();
        stubRunAgent(
          stream: Stream.fromIterable([
            RunStartedEvent(threadId: 'thread-1', runId: _runId),
            const TextMessageStartEvent(messageId: 'msg-1'),
          ]),
        );

        await orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Hi')]);
        await Future<void>.delayed(Duration.zero);

        expect(orchestrator.currentState, isA<FailedState>());
        final failed = orchestrator.currentState as FailedState;
        expect(failed.reason, equals(FailureReason.streamEndedEarly));
        // runId must be threaded through so terminal-state listeners
        // (e.g., the no-response tracker rekey) can find this run.
        expect(failed.runId, equals(_runId));
      },
    );

    test('createRun throws transitions to FailedState', () async {
      when(
        () =>
            api.createRun(any(), any(), parentRunId: any(named: 'parentRunId')),
      ).thenThrow(const AuthException(message: 'Token expired'));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);

      expect(orchestrator.currentState, isA<FailedState>());
      final failed = orchestrator.currentState as FailedState;
      expect(failed.reason, equals(FailureReason.authExpired));
    });

    test(
      'stream error after RunFinishedEvent does not change CompletedState',
      () async {
        stubCreateRun();
        final controller = StreamController<BaseEvent>();
        stubRunAgent(stream: controller.stream);

        await orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Hi')]);

        controller
          ..add(RunStartedEvent(threadId: 'thread-1', runId: _runId))
          ..add(const TextMessageStartEvent(messageId: 'msg-1'))
          ..add(const TextMessageContentEvent(messageId: 'msg-1', delta: 'Hi'))
          ..add(const TextMessageEndEvent(messageId: 'msg-1'))
          ..add(const RunFinishedEvent(threadId: 'thread-1', runId: _runId));
        await Future<void>.delayed(Duration.zero);

        expect(orchestrator.currentState, isA<CompletedState>());

        // Simulate server TCP close — should NOT cause FailedState.
        controller.addError(
          const NetworkException(message: 'Connection closed'),
        );
        await Future<void>.delayed(Duration.zero);

        expect(orchestrator.currentState, isA<CompletedState>());

        await controller.close();
      },
    );

    test(
      'FailedState.error unwraps SoliplexException to its message',
      () async {
        // The friendly-error rewrite in
        // `ThreadViewState._friendlyMessage` matches
        // `error.startsWith(streamResumeFailedPrefix)`. Without
        // unwrapping, `SoliplexException.toString()` adds a
        // `RuntimeType: ` prefix that defeats the match — the user
        // ends up seeing the raw nested exception text instead of
        // "Connection lost. The response may be incomplete — you
        // can send your message again."
        stubCreateRun();
        final controller = StreamController<BaseEvent>();
        addTearDown(controller.close);
        stubRunAgent(stream: controller.stream);

        await orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Hi')]);
        await Future<void>.delayed(Duration.zero);

        controller.addError(
          const NetworkException(
            message: 'Stream resume failed: transient',
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(orchestrator.currentState, isA<FailedState>());
        final failed = orchestrator.currentState as FailedState;
        expect(
          failed.error,
          equals('Stream resume failed: transient'),
          reason: 'must surface NetworkException.message — not the '
              'type-prefixed toString — so the friendly-message '
              "contract's startsWith check matches",
        );
      },
    );

    test(
        'RunErrorEvent with buffered thinking parks that reasoning in '
        'FailedState.conversation', () async {
      // Locks the cross-layer contract: processEvent parks the outcome, and
      // _mapEventResult must thread it through into the terminal state's
      // conversation. Nothing else holds the reasoning of a run that failed
      // before it spoke.
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable([
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
          const ReasoningStartEvent(messageId: 'r1'),
          const ReasoningMessageStartEvent(messageId: 'r1'),
          const ReasoningMessageContentEvent(
            messageId: 'r1',
            delta: 'partial reasoning',
          ),
          const ReasoningMessageEndEvent(messageId: 'r1'),
          const RunErrorEvent(message: 'boom'),
        ]),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<FailedState>());
      final failed = orchestrator.currentState as FailedState;
      final parked = failed.conversation!.runOutcomes[_runId]!;
      expect(parked.id, equals(noResponseMessageId(_runId)));
      expect(parked.reason, equals(TerminalReason.failed));
      expect(parked.errorDetail, equals('boom'));
      expect(parked.thinkingText, equals('partial reasoning'));
    });

    test(
        'RunErrorEvent with empty thinking records the failure in '
        'FailedState.conversation', () async {
      // A cross-layer contract test: a regression that drops
      // result.conversation in _mapEventResult would not be caught
      // anywhere else.
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable([
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
          const RunErrorEvent(message: 'rate limited'),
        ]),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<FailedState>());
      final failed = orchestrator.currentState as FailedState;
      final parked = failed.conversation!.runOutcomes[_runId]!;
      expect(parked.reason, equals(TerminalReason.failed));
      expect(parked.errorDetail, equals('rate limited'));
    });

    test(
        'RunErrorEvent mid-text-stream commits the partial reply text and '
        'records the failure', () async {
      // Without this commit the half-streamed reply the user was already
      // reading vanishes when streaming resets to AwaitingText.
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable([
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
          const TextMessageStartEvent(messageId: 'msg-1'),
          const TextMessageContentEvent(messageId: 'msg-1', delta: 'partial'),
          const RunErrorEvent(message: 'connection lost'),
        ]),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<FailedState>());
      final failed = orchestrator.currentState as FailedState;
      final messages = failed.conversation!.messages;
      final committed =
          messages.firstWhere((m) => m.id == 'msg-1') as TextMessage;
      expect(committed.text, equals('partial'));
      expect(committed.user, equals(ChatUser.assistant));
      // The failure travels with the run, not as a row beside the reply —
      // whether it needs one depends on what else the thread shows for it.
      expect(
        failed.conversation!.runOutcomes[_runId]!.errorDetail,
        equals('connection lost'),
      );
    });

    test(
        'event with out-of-range timestamp is tolerated; run completes '
        'instead of hanging', () async {
      // An absurd epoch must not throw out of the stream listener (where it
      // would escape the per-event guard and leave the run hung). The
      // timestamp is ignored; the event still processes.
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable([
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
          const TextMessageStartEvent(messageId: 'msg-1'),
          const TextMessageContentEvent(
            messageId: 'msg-1',
            delta: 'hello',
            // One past DateTime's max epoch-ms (kept under 2^53 for web).
            timestamp: 8640000000000001,
          ),
          const TextMessageEndEvent(messageId: 'msg-1'),
          const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
        ]),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());
      final completed = orchestrator.currentState as CompletedState;
      final reply = completed.conversation.messages
          .whereType<TextMessage>()
          .firstWhere((m) => m.id == 'msg-1');
      expect(reply.text, equals('hello'));
    });
  });

  group('cancel', () {
    test('cancelRun transitions to CancelledState', () async {
      stubCreateRun();
      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      controller.add(
        RunStartedEvent(threadId: 'thread-1', runId: _runId),
      );
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<RunningState>());

      orchestrator.cancelRun();

      expect(orchestrator.currentState, isA<CancelledState>());
      final cancelled = orchestrator.currentState as CancelledState;
      expect(cancelled.threadKey, equals(_key));
      expect(cancelled.conversation, isNotNull);

      await controller.close();
    });

    test('cancelRun while idle is a no-op', () {
      expect(orchestrator.currentState, isA<IdleState>());
      orchestrator.cancelRun();
      expect(orchestrator.currentState, isA<IdleState>());
    });

    test('cancelRun on Completed state is a no-op', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<CompletedState>());

      orchestrator.cancelRun();

      expect(orchestrator.currentState, isA<CompletedState>());
    });

    test('cancelRun on Failed state is a no-op', () async {
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable([
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
          const RunErrorEvent(message: 'backend error'),
        ]),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<FailedState>());

      orchestrator.cancelRun();

      expect(orchestrator.currentState, isA<FailedState>());
    });

    test('cancelRun on Cancelled state is a no-op', () async {
      stubCreateRun();
      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      controller.add(
        RunStartedEvent(threadId: 'thread-1', runId: _runId),
      );
      await Future<void>.delayed(Duration.zero);

      orchestrator.cancelRun();
      expect(orchestrator.currentState, isA<CancelledState>());

      orchestrator.cancelRun();
      expect(orchestrator.currentState, isA<CancelledState>());

      await controller.close();
    });

    test(
        'cancelRun on Running with buffered thinking and no reply '
        'parks a cancelled outcome carrying that reasoning', () async {
      stubCreateRun();
      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);

      final staleTs = DateTime.utc(2026).millisecondsSinceEpoch;
      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      controller
        ..add(RunStartedEvent(threadId: 'thread-1', runId: _runId))
        ..add(const ReasoningStartEvent(messageId: 'r1'))
        ..add(const ReasoningMessageStartEvent(messageId: 'r1'))
        ..add(
          const ReasoningMessageContentEvent(
            messageId: 'r1',
            delta: 'considering options',
          ),
        )
        ..add(ReasoningMessageEndEvent(messageId: 'r1', timestamp: staleTs));
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<RunningState>());

      orchestrator.cancelRun();

      final cancelled = orchestrator.currentState as CancelledState;
      final parked = cancelled.conversation!.runOutcomes[_runId]!;
      expect(parked.id, equals(noResponseMessageId(_runId)));
      expect(parked.reason, equals(TerminalReason.cancelled));
      expect(parked.thinkingText, equals('considering options'));
      // The cancel is a client action with no backend event, so the record
      // carries the cancel instant (client now) — not the stale last-event
      // time.
      expect(parked.createdAt, isNotNull);
      expect(parked.createdAt!.isUtc, isTrue);
      expect(parked.createdAt!.isAfter(DateTime.utc(2026, 1, 2)), isTrue);

      await controller.close();
    });

    test(
        'cancelRun mid-text-stream commits the partial reply as a finalized '
        'TextMessage (mirrors RunFinished/RunError behavior)', () async {
      // Without the partial-text commit, a half-streamed reply vanishes
      // when streaming resets to AwaitingText on Stop. The parked outcome
      // is a record, not a message, so the commit is the only path that
      // keeps the text on screen.
      stubCreateRun();
      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);

      final lastChunkTime = DateTime.utc(2026, 1, 1, 12);
      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      controller
        ..add(RunStartedEvent(threadId: 'thread-1', runId: _runId))
        ..add(const TextMessageStartEvent(messageId: 'reply-1'))
        ..add(
          const TextMessageContentEvent(
            messageId: 'reply-1',
            delta: 'half-rendered ',
          ),
        )
        ..add(
          TextMessageContentEvent(
            messageId: 'reply-1',
            delta: 'reply',
            timestamp: lastChunkTime.millisecondsSinceEpoch,
          ),
        );
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<RunningState>());

      orchestrator.cancelRun();

      final cancelled = orchestrator.currentState as CancelledState;
      final committed = cancelled.conversation!.messages
          .whereType<TextMessage>()
          .singleWhere((m) => m.id == 'reply-1');
      expect(committed.text, equals('half-rendered reply'));
      expect(committed.user, equals(ChatUser.assistant));
      // The committed partial is backend content, so it carries the last
      // received backend event time — not a client now().
      expect(committed.createdAt, isNotNull);
      expect(committed.createdAt!.isAtSameMomentAs(lastChunkTime), isTrue);
      // No NoResponseTile — partial-commit is the user-visible signal,
      // and synthesis declines on TextStreaming by design.
      expect(
        cancelled.conversation!.messages.whereType<NoResponseTile>(),
        isEmpty,
      );

      await controller.close();
    });
  });

  group('guard', () {
    test('startRun while running throws StateError', () async {
      stubCreateRun();
      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      controller.add(
        RunStartedEvent(threadId: 'thread-1', runId: _runId),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        () => orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Again')]),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('already active'),
          ),
        ),
      );

      await controller.close();
    });
  });

  group('reset', () {
    test('reset transitions to IdleState', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());

      orchestrator.reset();

      expect(orchestrator.currentState, isA<IdleState>());
    });
  });

  group('the thread the store holds', () {
    test('a send on a history names the run the history ends with', () async {
      final (:provider, :createRunBodies) =
          providerRecordingCreateRunBodies(agUiStreamClient);
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: provider,
        toolRegistry: const ToolRegistry(),
        logger: logger,
      );
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer(
        (invocation) => _wrap(
          Stream.fromIterable(_happyPathEvents(runId: _runIdOf(invocation))),
        ),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);
      final first = orchestrator.currentState as CompletedState;
      runs.merge(
        RunStore.holding(
          _key.threadId,
          ThreadHistory(
            messages: first.conversation.messages,
            transcript: first.conversation.transcript,
          ),
        ),
      );
      await orchestrator.startRun(
        key: _key,
        userMessage: [const TextPart('And again')],
      );
      await Future<void>.delayed(Duration.zero);

      expect(createRunBodies, [
        <String, dynamic>{},
        {'parent_run_id': 'run-1'},
      ]);
    });

    test('prepends cached messages before new user message', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final history = ThreadHistory(
        messages: [
          TextMessage.create(
            id: 'prior-user',
            user: ChatUser.user,
            text: 'First question',
          ),
          TextMessage.create(
            id: 'prior-assistant',
            user: ChatUser.assistant,
            text: 'First answer',
          ),
        ],
      );

      runs.merge(RunStore.holding(_key.threadId, history));
      await orchestrator.startRun(
        key: _key,
        userMessage: [const TextPart('Follow-up')],
      );
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());
      final completed = orchestrator.currentState as CompletedState;
      final messages = completed.conversation.messages;

      // Prior user + prior assistant + new user + streamed assistant = 4
      expect(messages, hasLength(4));
      expect(
        messages[0],
        isA<TextMessage>().having((m) => m.text, 'text', 'First question'),
      );
      expect(
        messages[1],
        isA<TextMessage>().having((m) => m.text, 'text', 'First answer'),
      );
      expect(
        messages[2],
        isA<TextMessage>().having((m) => m.text, 'text', 'Follow-up'),
      );
      expect(
        messages[3],
        isA<TextMessage>().having((m) => m.text, 'text', 'Hello'),
      );
    });

    test('an empty store produces single user message', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());
      final completed = orchestrator.currentState as CompletedState;
      final messages = completed.conversation.messages;

      // New user + streamed assistant = 2
      expect(messages, hasLength(2));
      expect(
        messages.first,
        isA<TextMessage>().having((m) => m.text, 'text', 'Hi'),
      );
    });

    test('aguiState from the store flows to Conversation', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final history = ThreadHistory(
        messages: [
          TextMessage.create(
            id: 'prior-user',
            user: ChatUser.user,
            text: 'Search',
          ),
        ],
        aguiState: const {'key': 'value'},
      );

      runs.merge(RunStore.holding(_key.threadId, history));
      await orchestrator.startRun(
        key: _key,
        userMessage: [const TextPart('More')],
      );
      await Future<void>.delayed(Duration.zero);

      final completed = orchestrator.currentState as CompletedState;
      expect(completed.conversation.aguiState, containsPair('key', 'value'));
    });

    test('runToCompletion sends the held thread', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final history = ThreadHistory(
        messages: [
          TextMessage.create(
            id: 'prior-user',
            user: ChatUser.user,
            text: 'Turn 1',
          ),
          TextMessage.create(
            id: 'prior-assistant',
            user: ChatUser.assistant,
            text: 'Response 1',
          ),
        ],
      );

      runs.merge(RunStore.holding(_key.threadId, history));
      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Turn 2')],
        toolExecutor: (_) async => [],
      );

      expect(result, isA<CompletedState>());
      final completed = result as CompletedState;
      final messages = completed.conversation.messages;

      expect(messages, hasLength(4));
      expect(
        messages[0],
        isA<TextMessage>().having((m) => m.text, 'text', 'Turn 1'),
      );
      expect(
        messages[1],
        isA<TextMessage>().having((m) => m.text, 'text', 'Response 1'),
      );
      expect(
        messages[2],
        isA<TextMessage>().having((m) => m.text, 'text', 'Turn 2'),
      );
    });
  });

  group('stateOverlay', () {
    test('runToCompletion merges stateOverlay into aguiState', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('test')],
        toolExecutor: (_) async => [],
        stateOverlay: {
          'rag': <String, dynamic>{'document_filter': "id = 'abc-123'"},
        },
      );

      expect(result, isA<CompletedState>());
      final completed = result as CompletedState;
      final rag = completed.conversation.aguiState['rag'] as Map;
      expect(rag['document_filter'], "id = 'abc-123'");
    });

    test('runToCompletion merges stateOverlay with the held aguiState',
        () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final history = ThreadHistory(
        messages: const [],
        aguiState: const {
          'rag': <String, dynamic>{
            'sources': <String>['papers', 'notes'],
          },
          'other': 'data',
        },
      );

      runs.merge(RunStore.holding(_key.threadId, history));
      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('test')],
        toolExecutor: (_) async => [],
        stateOverlay: {
          'rag': <String, dynamic>{'document_filter': "id = 'abc-123'"},
        },
      );

      expect(result, isA<CompletedState>());
      final completed = result as CompletedState;
      final rag = completed.conversation.aguiState['rag'] as Map;
      expect(rag['document_filter'], "id = 'abc-123'");
      expect(rag['sources'], ['papers', 'notes']);
      expect(completed.conversation.aguiState['other'], 'data');
    });

    test('a cached sources value no backend accepts goes out as null',
        () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final history = ThreadHistory(
        messages: const [],
        aguiState: const {
          'rag': <String, dynamic>{
            'sources': ['rag', 7],
          },
        },
      );

      runs.merge(RunStore.holding(_key.threadId, history));
      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('test')],
        toolExecutor: (_) async => [],
      );

      final completed = result as CompletedState;
      final rag = completed.conversation.aguiState['rag'] as Map;
      expect(rag['sources'], isNull);
    });

    test('a cached citation entry no backend accepts is not sent', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final history = ThreadHistory(
        messages: const [],
        aguiState: const {
          'rag': <String, dynamic>{
            'citations': <String>[],
            'citation_index': <String, dynamic>{'a': 7},
          },
        },
      );

      runs.merge(RunStore.holding(_key.threadId, history));
      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('test')],
        toolExecutor: (_) async => [],
      );

      final completed = result as CompletedState;
      final rag = completed.conversation.aguiState['rag'] as Map;
      expect(rag['citation_index'], isEmpty);
    });

    test('deep-merges nested maps recursively', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final history = ThreadHistory(
        messages: const [],
        aguiState: const {
          'rag': <String, dynamic>{
            'config': <String, dynamic>{
              'maxChunks': 5,
              'strategy': 'semantic',
            },
          },
        },
      );

      runs.merge(RunStore.holding(_key.threadId, history));
      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('test')],
        toolExecutor: (_) async => [],
        stateOverlay: {
          'rag': <String, dynamic>{
            'config': <String, dynamic>{
              'maxChunks': 10,
            },
          },
        },
      );

      expect(result, isA<CompletedState>());
      final completed = result as CompletedState;
      final config =
          (completed.conversation.aguiState['rag'] as Map)['config'] as Map;
      expect(config['maxChunks'], 10);
      expect(config['strategy'], 'semantic');
    });

    test('overlay replaces non-map with map value', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final history = ThreadHistory(
        messages: const [],
        aguiState: const {
          'rag': 'old-string-value',
        },
      );

      runs.merge(RunStore.holding(_key.threadId, history));
      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('test')],
        toolExecutor: (_) async => [],
        stateOverlay: {
          'rag': <String, dynamic>{'document_filter': "id = 'x-1'"},
        },
      );

      expect(result, isA<CompletedState>());
      final completed = result as CompletedState;
      expect(
        completed.conversation.aguiState['rag'],
        {'document_filter': "id = 'x-1'"},
      );
    });

    test('overlay scalar replaces existing map', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final history = ThreadHistory(
        messages: const [],
        aguiState: const {
          'rag': <String, dynamic>{
            'config': <String, dynamic>{'maxChunks': 5},
          },
        },
      );

      runs.merge(RunStore.holding(_key.threadId, history));
      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('test')],
        toolExecutor: (_) async => [],
        stateOverlay: {
          'rag': <String, dynamic>{'config': null},
        },
      );

      expect(result, isA<CompletedState>());
      final completed = result as CompletedState;
      final rag = completed.conversation.aguiState['rag'] as Map;
      expect(rag['config'], isNull);
    });

    test('overlay list replaces existing list', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final history = ThreadHistory(
        messages: const [],
        aguiState: const {
          'rag': <String, dynamic>{
            'citations': <int>[1, 2, 3],
          },
        },
      );

      runs.merge(RunStore.holding(_key.threadId, history));
      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('test')],
        toolExecutor: (_) async => [],
        stateOverlay: {
          'rag': <String, dynamic>{
            'citations': <int>[99],
          },
        },
      );

      expect(result, isA<CompletedState>());
      final completed = result as CompletedState;
      final rag = completed.conversation.aguiState['rag'] as Map;
      expect(rag['citations'], [99]);
    });

    test('merges untyped map literals correctly', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final history = ThreadHistory(
        messages: const [],
        aguiState: const {
          'rag': <String, dynamic>{
            'existing': 'value',
          },
        },
      );

      runs.merge(RunStore.holding(_key.threadId, history));
      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('test')],
        toolExecutor: (_) async => [],
        stateOverlay: {
          'rag': {'new_key': 'new_value'},
        },
      );

      expect(result, isA<CompletedState>());
      final completed = result as CompletedState;
      final rag = completed.conversation.aguiState['rag'] as Map;
      expect(rag['existing'], 'value');
      expect(rag['new_key'], 'new_value');
    });

    test('empty overlay produces no change', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final history = ThreadHistory(
        messages: const [],
        aguiState: const {
          'rag': <String, dynamic>{
            'sources': <String>['papers'],
          },
        },
      );

      runs.merge(RunStore.holding(_key.threadId, history));
      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('test')],
        toolExecutor: (_) async => [],
        stateOverlay: const {},
      );

      expect(result, isA<CompletedState>());
      final completed = result as CompletedState;
      expect(
        completed.conversation.aguiState['rag'],
        {
          'sources': ['papers'],
        },
      );
    });
  });

  group('tool yielding', () {
    test('pending client tools → ToolYieldingState', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_toolCallEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Weather?')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<ToolYieldingState>());
      final yielding = orchestrator.currentState as ToolYieldingState;
      expect(yielding.pendingToolCalls, hasLength(1));
      expect(yielding.pendingToolCalls.first.name, equals('weather'));
      expect(yielding.toolDepth, equals(0));
    });

    test('no pending client tools → CompletedState', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_toolCallEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());
    });

    test('server-side tools (not in registry) → CompletedState', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(toolName: 'other_tool'),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable(
          _toolCallEvents(toolName: 'server_only_tool'),
        ),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());
    });
  });

  group('a stream that never announces its run', () {
    // The provider returned the run's id before the stream opened, so the run
    // is known before any event is read. A stream that carries no RUN_STARTED
    // must not leave its messages unattributed or its ending unrecorded — the
    // same gap replay closes from the id its events were fetched under.
    List<BaseEvent> withoutRunStarted() => [
          const TextMessageStartEvent(messageId: 'msg-1'),
          const TextMessageContentEvent(messageId: 'msg-1', delta: 'Hello'),
          const TextMessageEndEvent(messageId: 'msg-1'),
          const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
        ];

    test('still names the run on the messages it commits', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(withoutRunStarted()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      final conversation =
          (orchestrator.currentState as CompletedState).conversation;
      final reply = conversation.messages
          .whereType<TextMessage>()
          .firstWhere((m) => m.id == 'msg-1');
      expect(reply.runId, equals(_runId));
    });

    test('still records how the run ended', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(withoutRunStarted()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      final conversation =
          (orchestrator.currentState as CompletedState).conversation;
      expect(conversation.runOutcomes.keys, equals([_runId]));
    });
  });

  test('the optimistic echo takes the run once that run starts', () async {
    // Replay attributes the user message to the run it opened. Live, the echo
    // exists before that run does — so it takes it when the run announces
    // itself, and both paths describe the same message the same way.
    stubCreateRun();
    stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

    await orchestrator.startRun(key: _key, userMessage: [const TextPart('Hi')]);
    await Future<void>.delayed(Duration.zero);

    final conversation =
        (orchestrator.currentState as CompletedState).conversation;
    final echo = conversation.messages
        .whereType<TextMessage>()
        .firstWhere((m) => m.user == ChatUser.user);
    expect(echo.runId, equals(_runId));
  });

  group('parking how a run ended', () {
    // Every path that ends a run parks a candidate, so whoever renders the
    // thread can decide whether the run has anything to show for itself. Four
    // of the six never reach `processEvent` at all, and a rule installed only
    // in its two terminal arms would miss them.

    test('cancelRun during a run parks a cancelled outcome', () async {
      final controller = StreamController<BaseEvent>();
      stubCreateRun();
      stubRunAgent(stream: controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      controller.add(RunStartedEvent(threadId: 'thread-1', runId: _runId));
      await Future<void>.delayed(Duration.zero);
      orchestrator.cancelRun();

      final state = orchestrator.currentState as CancelledState;
      final parked = state.conversation!.runOutcomes[_runId];
      expect(parked, isNotNull);
      expect(parked!.reason, equals(TerminalReason.cancelled));

      await controller.close();
    });

    test('cancelRun during a tool yield parks a cancelled outcome', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_toolCallEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Weather?')]);
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<ToolYieldingState>());

      orchestrator.cancelRun();

      final state = orchestrator.currentState as CancelledState;
      final parked = state.conversation!.runOutcomes[_runId];
      expect(parked, isNotNull);
      expect(parked!.reason, equals(TerminalReason.cancelled));
    });

    test('a stream that ends without a terminal parks a failed outcome',
        () async {
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable([
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
        ]),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      final state = orchestrator.currentState as FailedState;
      final parked = state.conversation!.runOutcomes[_runId];
      expect(parked, isNotNull);
      expect(parked!.reason, equals(TerminalReason.failed));
    });

    test('a transport failure parks a failed outcome', () async {
      final controller = StreamController<BaseEvent>();
      stubCreateRun();
      stubRunAgent(stream: controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      controller.add(RunStartedEvent(threadId: 'thread-1', runId: _runId));
      await Future<void>.delayed(Duration.zero);
      controller.addError(StateError('connection lost'));
      await Future<void>.delayed(Duration.zero);

      final state = orchestrator.currentState as FailedState;
      final parked = state.conversation!.runOutcomes[_runId];
      expect(parked, isNotNull);
      expect(parked!.reason, equals(TerminalReason.failed));

      await controller.close();
    });

    test('a transport failure keeps the reply the user was reading', () async {
      // The failure becomes visible either way; without committing first, the
      // half-read reply disappears at the same moment.
      final controller = StreamController<BaseEvent>();
      stubCreateRun();
      stubRunAgent(stream: controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      controller
        ..add(RunStartedEvent(threadId: 'thread-1', runId: _runId))
        ..add(const TextMessageStartEvent(messageId: 'msg-1'))
        ..add(
          const TextMessageContentEvent(
            messageId: 'msg-1',
            delta: 'Half an ans',
          ),
        );
      await Future<void>.delayed(Duration.zero);
      controller.addError(StateError('connection lost'));
      await Future<void>.delayed(Duration.zero);

      final state = orchestrator.currentState as FailedState;
      final partial = state.conversation!.messages
          .whereType<TextMessage>()
          .firstWhere((m) => m.id == 'msg-1');
      expect(partial.text, equals('Half an ans'));

      await controller.close();
    });

    test('a stream that ends early keeps the reply the user was reading',
        () async {
      final controller = StreamController<BaseEvent>();
      stubCreateRun();
      stubRunAgent(stream: controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      controller
        ..add(RunStartedEvent(threadId: 'thread-1', runId: _runId))
        ..add(const TextMessageStartEvent(messageId: 'msg-1'))
        ..add(
          const TextMessageContentEvent(
            messageId: 'msg-1',
            delta: 'Half an ans',
          ),
        );
      await Future<void>.delayed(Duration.zero);
      await controller.close();
      await Future<void>.delayed(Duration.zero);

      final state = orchestrator.currentState as FailedState;
      final partial = state.conversation!.messages
          .whereType<TextMessage>()
          .firstWhere((m) => m.id == 'msg-1');
      expect(partial.text, equals('Half an ans'));
    });

    test('a stream cancellation parks a cancel, not a failure', () async {
      final controller = StreamController<BaseEvent>();
      stubCreateRun();
      stubRunAgent(stream: controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      controller.add(RunStartedEvent(threadId: 'thread-1', runId: _runId));
      await Future<void>.delayed(Duration.zero);
      controller.addError(const CancelledException());
      await Future<void>.delayed(Duration.zero);

      final state = orchestrator.currentState as CancelledState;
      final parked = state.conversation!.runOutcomes[_runId];
      expect(parked, isNotNull);
      expect(parked!.reason, equals(TerminalReason.cancelled));

      await controller.close();
    });

    test('a second send keeps the outcomes of the runs before it', () async {
      // Every send builds a fresh Conversation from the cached history. A run
      // that ended two turns ago still has to be able to say so.
      final parked = NoResponseTile.cancelled(
        runId: 'run-earlier',
        thinkingText: 'weighing it',
      );
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      runs.merge(
        RunStore.holding(
          _key.threadId,
          ThreadHistory(
            messages: const [],
            runOutcomes: {'run-earlier': parked},
          ),
        ),
      );
      await orchestrator.startRun(
        key: _key,
        userMessage: [const TextPart('Hi')],
      );
      await Future<void>.delayed(Duration.zero);

      final state = orchestrator.currentState as CompletedState;
      expect(state.conversation.runOutcomes['run-earlier'], same(parked));
    });

    test('a run that yields to a client tool withdraws its candidate', () {
      // `processEvent` parks on RUN_FINISHED, before the lifecycle has decided
      // whether the run is over or waiting on a tool. The branch that knows
      // takes it back.
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_toolCallEvents()));

      return orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Weather?')])
          .then((_) => Future<void>.delayed(Duration.zero))
          .then((_) {
            final state = orchestrator.currentState as ToolYieldingState;
            expect(state.conversation.runOutcomes, isEmpty);
          });
    });
  });

  group('submitToolOutputs', () {
    late int callCount;

    void stubRunAgentSequential({
      required Stream<BaseEvent> first,
      required Stream<BaseEvent> second,
    }) {
      callCount = 0;
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((_) {
        callCount++;
        return callCount == 1 ? _wrap(first) : _wrap(second);
      });
    }

    test('resume → Running → Completed', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgentSequential(
        first: Stream.fromIterable(_toolCallEvents()),
        second: Stream.fromIterable(_resumeTextEvents(runId: _secondRunId)),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Weather?')]);
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<ToolYieldingState>());

      await orchestrator.submitToolOutputs(_executedTools());
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());
    });

    test('the resumed tool result names the run that yielded', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgentSequential(
        first: Stream.fromIterable(_toolCallEvents()),
        second: Stream.fromIterable(_resumeTextEvents(runId: _secondRunId)),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Weather?')]);
      await Future<void>.delayed(Duration.zero);
      final yielding = orchestrator.currentState as ToolYieldingState;

      await orchestrator.submitToolOutputs(_executedTools());
      await Future<void>.delayed(Duration.zero);

      final resumed = orchestrator.currentState as CompletedState;
      final toolResult =
          resumed.conversation.messages.whereType<ToolCallMessage>().single;
      expect(toolResult.runId, equals(yielding.runId));
    });

    test('the resumed run names the run that yielded as its parent', () async {
      final (:provider, :createRunBodies) =
          providerRecordingCreateRunBodies(agUiStreamClient);
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: provider,
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubRunAgentSequential(
        first: Stream.fromIterable(_toolCallEvents(runId: 'run-1')),
        second: Stream.fromIterable(_resumeTextEvents(runId: 'run-2')),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Weather?')]);
      await Future<void>.delayed(Duration.zero);
      await orchestrator.submitToolOutputs(_executedTools());
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());
      expect(createRunBodies, [
        <String, dynamic>{},
        {'parent_run_id': 'run-1'},
      ]);
    });

    test('throws when not in ToolYieldingState', () {
      expect(
        () => orchestrator.submitToolOutputs(_executedTools()),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('Not in ToolYieldingState'),
          ),
        ),
      );
    });

    test('throws when disposed', () async {
      orchestrator.dispose();
      expect(
        () => orchestrator.submitToolOutputs(_executedTools()),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('disposed'),
          ),
        ),
      );
    });
  });

  group('tool chain', () {
    test('2 rounds of yield/submit/resume', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      var callCount = 0;
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((invocation) {
        callCount++;
        final runId = _runIdOf(invocation);
        if (callCount <= 2) {
          return _wrap(Stream.fromIterable(_toolCallEvents(runId: runId)));
        }
        return _wrap(Stream.fromIterable(_resumeTextEvents(runId: runId)));
      });

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Weather?')]);
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<ToolYieldingState>());
      final yield1 = orchestrator.currentState as ToolYieldingState;
      expect(yield1.toolDepth, equals(0));

      await orchestrator.submitToolOutputs(_executedTools());
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<ToolYieldingState>());
      final yield2 = orchestrator.currentState as ToolYieldingState;
      expect(yield2.toolDepth, equals(1));

      await orchestrator.submitToolOutputs(_executedTools());
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<CompletedState>());
    });
  });

  group('depth limit', () {
    test('exceed max → FailedState(toolExecutionFailed)', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer(
        (invocation) => _wrap(
          Stream.fromIterable(_toolCallEvents(runId: _runIdOf(invocation))),
        ),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Weather?')]);
      await Future<void>.delayed(Duration.zero);

      for (var i = 0; i < 10; i++) {
        expect(orchestrator.currentState, isA<ToolYieldingState>());
        await orchestrator.submitToolOutputs(_executedTools());
        await Future<void>.delayed(Duration.zero);
      }

      expect(orchestrator.currentState, isA<ToolYieldingState>());
      await orchestrator.submitToolOutputs(_executedTools());

      expect(orchestrator.currentState, isA<FailedState>());
      final failed = orchestrator.currentState as FailedState;
      expect(failed.reason, equals(FailureReason.toolExecutionFailed));
      expect(failed.error, contains('depth limit'));
    });

    test('NetworkException during resume → FailedState(networkLost)', () async {
      // The post-tool-yield resume goes through `_failResume`, which must
      // route via `classifyError` rather than hardcoding
      // `toolExecutionFailed`. A transport drop on the resume should
      // surface as `networkLost` so the UI can render reconnect copy
      // instead of a tool-failure message.
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      var runAgentCallCount = 0;
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((_) {
        runAgentCallCount++;
        if (runAgentCallCount == 1) {
          return _wrap(Stream.fromIterable(_toolCallEvents()));
        }
        return _wrap(
          Stream<BaseEvent>.error(
            const NetworkException(message: 'transport drop on resume'),
          ),
        );
      });

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) async => _executedTools(),
      );

      expect(result, isA<FailedState>());
      final failed = result as FailedState;
      expect(
        failed.reason,
        equals(FailureReason.networkLost),
        reason: 'transport failure during resume must classify as '
            'networkLost, not toolExecutionFailed',
      );
    });
  });

  group('a run that ends while yielding records how it ended', () {
    // Every exit from `ToolYieldingState` ends the run for real. The
    // completion candidate was withdrawn on the way in, so unless each exit
    // records one the run ends with nothing saying it ended — and the
    // reasoning the user watched, which no message carries because the run
    // never spoke, is gone with it.
    late RunOrchestrator yielding;

    setUp(() {
      yielding = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
    });

    tearDown(() => yielding.dispose());

    NoResponseTile parkedOf(RunState state) {
      final conversation = switch (state) {
        FailedState(:final conversation) => conversation,
        CancelledState(:final conversation) => conversation,
        CompletedState(:final conversation) => conversation,
        _ => null,
      };
      expect(conversation, isNotNull, reason: 'no terminal conversation');
      final parked = conversation!.runOutcomes[_runId];
      expect(parked, isNotNull, reason: 'the run recorded nothing');
      return parked!;
    }

    test('a client tool that throws', () async {
      stubRunAgent(stream: Stream.fromIterable(_reasonsThenYields()));

      final result = await yielding.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) async => throw StateError('tool blew up'),
      );

      final parked = parkedOf(result);
      expect(parked.reason, equals(TerminalReason.failed));
      expect(parked.thinkingText, equals('weighing it'));
    });

    test('a resume that never starts', () async {
      // The continuation run is created before anything is subscribed, so a
      // failure here leaves the yield without a run of its own to record the
      // ending — the yielding run is the only one there is.
      var call = 0;
      when(
        () => api.createRun(
          any(),
          any(),
          parentRunId: any(named: 'parentRunId'),
        ),
      ).thenAnswer((_) async {
        call++;
        if (call == 1) return _runInfo();
        throw const NetworkException(message: 'could not create the resume');
      });
      stubRunAgent(stream: Stream.fromIterable(_reasonsThenYields()));

      final result = await yielding.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) async => _executedTools(),
      );

      final parked = parkedOf(result);
      expect(parked.reason, equals(TerminalReason.failed));
      expect(parked.thinkingText, equals('weighing it'));
    });

    test('a tool loop that exceeds its depth', () async {
      yielding = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
        maxToolDepth: 1,
      );
      // The run that goes past the depth is the second, so the thread's
      // initial run takes the first and the created one gets [_runId].
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer(
        (invocation) => _wrap(
          Stream.fromIterable(
            _reasonsThenYields(runId: _runIdOf(invocation)),
          ),
        ),
      );

      final result = await yielding.runToCompletion(
        key: _key,
        existingRunId: 'run-initial',
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) async => _executedTools(),
      );

      final parked = parkedOf(result);
      expect(parked.reason, equals(TerminalReason.failed));
      expect(parked.errorDetail, contains('depth limit'));
      expect(parked.thinkingText, equals('weighing it'));
    });

    test('the orchestrator is disposed while the tool runs', () async {
      stubRunAgent(stream: Stream.fromIterable(_reasonsThenYields()));

      final result = await yielding.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) async {
          yielding.dispose();
          return _executedTools();
        },
      );

      final parked = parkedOf(result);
      expect(parked.reason, equals(TerminalReason.cancelled));
      expect(parked.thinkingText, equals('weighing it'));
    });

    for (final (name, tool) in <(String, List<ToolCallInfo> Function())>[
      ('returns', _executedTools),
      ('throws', () => throw StateError('tool failed')),
    ]) {
      test('a disposal leaves the run to the backend, though the tool $name',
          () async {
        stubRunAgent(stream: Stream.fromIterable(_reasonsThenYields()));
        final executing = Completer<void>();
        final finish = Completer<void>();
        final ended = yielding.runToCompletion(
          key: _key,
          userMessage: [const TextPart('Weather?')],
          toolExecutor: (_) async {
            executing.complete();
            await finish.future;
            return tool();
          },
        );
        await executing.future;

        yielding.dispose();
        finish.complete();

        expect(await ended, isA<CancelledState>());
        expect(runs.records.single.localStatus, isNull);
      });
    }

    test('the user stops it, and keeps what it was reasoning', () async {
      stubRunAgent(stream: Stream.fromIterable(_reasonsThenYields()));

      await yielding
          .startRun(key: _key, userMessage: [const TextPart('Weather?')]);
      await Future<void>.delayed(Duration.zero);
      expect(yielding.currentState, isA<ToolYieldingState>());

      yielding.cancelRun();

      final parked = parkedOf(yielding.currentState);
      expect(parked.reason, equals(TerminalReason.cancelled));
      expect(parked.thinkingText, equals('weighing it'));
    });
  });

  group('disposal ends a run in flight', () {
    test('a run still streaming records that it was stopped', () async {
      // Nothing else can: the stream never reaches a terminal event, and the
      // reasoning the user was watching lives only in the streaming state.
      stubCreateRun();
      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);
      addTearDown(controller.close);

      final pending = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Hi')],
        toolExecutor: (_) async => [],
      );
      await Future<void>.delayed(Duration.zero);
      controller
        ..add(RunStartedEvent(threadId: 'thread-1', runId: _runId))
        ..add(const ReasoningMessageStartEvent(messageId: 'reason-1'))
        ..add(
          const ReasoningMessageContentEvent(
            messageId: 'reason-1',
            delta: 'weighing it',
          ),
        );
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<RunningState>());

      orchestrator.dispose();
      final result = await pending;

      final parked =
          (result as CancelledState).conversation!.runOutcomes[_runId];
      expect(parked, isNotNull, reason: 'the run recorded nothing');
      expect(parked!.reason, equals(TerminalReason.cancelled));
      expect(parked.thinkingText, equals('weighing it'));
    });
  });

  group('cancel during yield', () {
    test('a reset and then a dispose as the run starts waiting ends as reset',
        () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_toolCallEvents()));
      final sub = orchestrator.stateChanges.listen((state) {
        if (state is ToolYieldingState) {
          orchestrator
            ..reset()
            ..dispose();
        }
      });
      addTearDown(sub.cancel);

      final ended = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) => fail('the wait ended before the tool ran'),
      );

      expect(await ended, isA<IdleState>());
    });

    test('a reset and then a dispose while a client tool runs ends as reset',
        () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_toolCallEvents()));
      final executing = Completer<void>();
      final executed = Completer<List<ToolCallInfo>>();

      final ended = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) {
          executing.complete();
          return executed.future;
        },
      );
      await executing.future;
      orchestrator
        ..reset()
        ..dispose();
      executed.complete(_executedTools());

      expect(await ended, isA<IdleState>());
    });

    test('a reset while a client tool runs, then the tool fails, ends as reset',
        () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_toolCallEvents()));
      final executing = Completer<void>();
      final executed = Completer<List<ToolCallInfo>>();

      final ended = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) {
          executing.complete();
          return executed.future;
        },
      );
      await executing.future;
      orchestrator.reset();
      executed.completeError(StateError('tool broke'));

      expect(await ended, isA<IdleState>());
    });

    test('cancelRun → CancelledState', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_toolCallEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Weather?')]);
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<ToolYieldingState>());

      orchestrator.cancelRun();

      expect(orchestrator.currentState, isA<CancelledState>());
      final cancelled = orchestrator.currentState as CancelledState;
      expect(cancelled.conversation, isNotNull);
    });

    test('startRun blocked during ToolYieldingState', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_toolCallEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Weather?')]);
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<ToolYieldingState>());

      expect(
        () => orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Again')]),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('already active'),
          ),
        ),
      );
    });

    test('cancelRun during RunningState cancels the token passed to runAgent',
        () async {
      // Pins the orchestrator → SSE-client cancel handshake: the
      // orchestrator must (a) pass a non-null token to `runAgent`
      // and (b) cancel it on `cancelRun`, so cancellation propagates
      // to the in-flight SSE stream.
      CancelToken? capturedToken;
      final controller = StreamController<BaseEvent>();
      addTearDown(controller.close);
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((invocation) {
        capturedToken = invocation.namedArguments[#cancelToken] as CancelToken?;
        return _wrap(controller.stream);
      });
      stubCreateRun();

      unawaited(
        orchestrator.runToCompletion(
          key: _key,
          userMessage: [const TextPart('Hi')],
          toolExecutor: (_) async => [],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<RunningState>());
      expect(
        capturedToken,
        isNotNull,
        reason: 'orchestrator must pass a non-null cancel token',
      );
      expect(capturedToken!.isCancelled, isFalse);

      orchestrator.cancelRun();

      expect(
        capturedToken!.isCancelled,
        isTrue,
        reason: "cancelRun must propagate to the SSE client's token",
      );
      expect(orchestrator.currentState, isA<CancelledState>());
    });

    test('cancelRun during _resumeStream createRun await yields CancelledState',
        () async {
      // Pins three coupled contracts that fire when the user presses
      // Stop during a tool-yield resume:
      //   - cancelRun's ToolYieldingState arm cancels the live token
      //     so the in-flight createRun await aborts.
      //   - _resumeStream does not call _subscribeToStream after the
      //     await if state has transitioned away from ToolYieldingState
      //     (otherwise CancelledState would be overwritten with
      //     RunningState).
      //   - _driveToolLoop's catch routes a cancel-byproduct exception
      //     to CancelledState, not FailedState.
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      // First runAgent call: tool call events drive us to ToolYieldingState.
      // Second runAgent call: resume; an empty stream is enough. The
      // post-await `_currentState is! ToolYieldingState` guard in
      // `_resumeStream` prevents `_subscribeToStream` from running —
      // if it ran, RunningState would overwrite CancelledState, then
      // `_onStreamDone` would flip to FailedState via the "Stream
      // ended without terminal event" path.
      var runAgentCallCount = 0;
      var resumeStreamSubscribeCount = 0;
      final resumeStreamController = StreamController<BaseEvent>(
        onListen: () => resumeStreamSubscribeCount++,
      );
      addTearDown(resumeStreamController.close);
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((_) {
        runAgentCallCount++;
        if (runAgentCallCount == 1) {
          return _wrap(Stream.fromIterable(_toolCallEvents()));
        }
        return _wrap(resumeStreamController.stream);
      });

      // Block the tool executor so the test can re-stub createRun before
      // _resumeStream fires.
      final toolExecutorTrigger = Completer<void>();
      var toolExecutorCallCount = 0;
      final runFuture = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) async {
          toolExecutorCallCount++;
          await toolExecutorTrigger.future;
          return _executedTools();
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<ToolYieldingState>());

      final resumeCreateRun = Completer<RunInfo>();
      when(
        () =>
            api.createRun(any(), any(), parentRunId: any(named: 'parentRunId')),
      ).thenAnswer((_) => resumeCreateRun.future);

      toolExecutorTrigger.complete();
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<ToolYieldingState>());

      orchestrator.cancelRun();
      expect(
        orchestrator.currentState,
        isA<CancelledState>(),
        reason: 'cancelRun must transition to CancelledState immediately',
      );

      resumeCreateRun.complete(_runInfo(runId: _secondRunId));
      final result = await runFuture;

      expect(
        result,
        isA<CancelledState>(),
        reason: 'state must remain CancelledState; without the post-await '
            'guard, `_subscribeToStream` would overwrite it with '
            'RunningState and the empty resume stream would then flip '
            'to FailedState via `_onStreamDone`',
      );
      expect(runAgentCallCount, equals(2));
      expect(
        resumeStreamSubscribeCount,
        equals(1),
        reason: 'orchestrator must drain the abandoned LlmRunHandle.events '
            'stream so the underlying SSE socket releases — without the '
            'subscribe-then-cancel, the HTTP transport would hold it open',
      );
      expect(
        toolExecutorCallCount,
        equals(1),
        reason: 'the tool must execute exactly once — after the resume drains '
            'on cancel, the loop must not re-enter the tool executor on the '
            'stale ToolYieldingState held by the consumed completer',
      );
    });

    test('reset during _resumeStream createRun await runs the tool once',
        () async {
      // Sibling to the cancelRun-during-resume test: pressing reset (via
      // syncToThread(null) in production) while a tool-yield resume is
      // awaiting createRun must abandon the run without re-executing the
      // tool. reset transitions to the non-terminal IdleState, so without
      // re-minting the consumed completer the loop spins on the stale
      // ToolYieldingState, re-running the tool up to maxToolDepth times
      // before failing on the depth guard.
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      var runAgentCallCount = 0;
      final resumeStreamController = StreamController<BaseEvent>();
      addTearDown(resumeStreamController.close);
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((_) {
        runAgentCallCount++;
        if (runAgentCallCount == 1) {
          return _wrap(Stream.fromIterable(_toolCallEvents()));
        }
        return _wrap(resumeStreamController.stream);
      });

      final toolExecutorTrigger = Completer<void>();
      var toolExecutorCallCount = 0;
      final runFuture = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) async {
          toolExecutorCallCount++;
          await toolExecutorTrigger.future;
          return _executedTools();
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<ToolYieldingState>());

      final resumeCreateRun = Completer<RunInfo>();
      when(
        () =>
            api.createRun(any(), any(), parentRunId: any(named: 'parentRunId')),
      ).thenAnswer((_) => resumeCreateRun.future);

      toolExecutorTrigger.complete();
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<ToolYieldingState>());

      orchestrator.reset();
      expect(
        orchestrator.currentState,
        isA<IdleState>(),
        reason: 'reset must transition to IdleState immediately',
      );

      resumeCreateRun.complete(_runInfo(runId: _secondRunId));
      final result = await runFuture;

      expect(
        result,
        isA<IdleState>(),
        reason: 'reset abandons the run; the loop must settle on IdleState '
            'rather than spinning to a depth-exceeded FailedState',
      );
      expect(
        toolExecutorCallCount,
        equals(1),
        reason: 'the tool must execute exactly once — after reset the loop '
            'must not re-run the tool on the stale ToolYieldingState held by '
            'the consumed completer',
      );
    });

    test(
        'reset during _resumeStream createRun, then createRun fails, ends as '
        'reset', () async {
      // The failure belongs to a resume the reset already abandoned, so it
      // is not the run failing.
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_toolCallEvents()));
      final toolExecutorTrigger = Completer<void>();
      final runFuture = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) async {
          await toolExecutorTrigger.future;
          return _executedTools();
        },
      );
      await Future<void>.delayed(Duration.zero);
      final resumeCreateRun = Completer<RunInfo>();
      when(
        () =>
            api.createRun(any(), any(), parentRunId: any(named: 'parentRunId')),
      ).thenAnswer((_) => resumeCreateRun.future);
      toolExecutorTrigger.complete();
      await Future<void>.delayed(Duration.zero);

      orchestrator.reset();
      resumeCreateRun.completeError(const NetworkException(message: 'down'));

      expect(await runFuture, isA<IdleState>());
    });
  });

  group('cancel during async gap', () {
    test('dispose during startRun await aborts', () async {
      final createRunCompleter = Completer<RunInfo>();
      when(
        () =>
            api.createRun(any(), any(), parentRunId: any(named: 'parentRunId')),
      ).thenAnswer((_) => createRunCompleter.future);
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      // Start run — will suspend on createRun.
      unawaited(
        orchestrator.startRun(key: _key, userMessage: [const TextPart('Hi')]),
      );
      await Future<void>.delayed(Duration.zero);

      // Dispose while awaiting createRun.
      orchestrator.dispose();

      // Complete the createRun after disposal.
      createRunCompleter.complete(_runInfo());
      await Future<void>.delayed(Duration.zero);

      // With AgentLlmProvider, runAgent is called inside startRun()
      // (bundled with createRun), but the orchestrator's disposal check
      // prevents subscribing to the returned stream. The key safety
      // guarantee: no state transitions after disposal.
      expect(orchestrator.currentState, isA<IdleState>());
    });

    test('cancelRun during submitToolOutputs await aborts', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_toolCallEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Weather?')]);
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<ToolYieldingState>());

      // Make the resume createRun hang.
      final resumeCompleter = Completer<RunInfo>();
      when(
        () =>
            api.createRun(any(), any(), parentRunId: any(named: 'parentRunId')),
      ).thenAnswer((_) => resumeCompleter.future);

      unawaited(orchestrator.submitToolOutputs(_executedTools()));
      await Future<void>.delayed(Duration.zero);

      // Cancel while awaiting resume createRun.
      orchestrator.cancelRun();

      // Complete the createRun after cancellation.
      resumeCompleter.complete(_runInfo(runId: _secondRunId));
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CancelledState>());
    });

    test(
      'CancelledException through stream → CancelledState (not FailedState)',
      () async {
        // Pins that `_onStreamError` routes both cancellation shapes
        // to `CancelledState`: `CancelledException` (from our
        // `CancelToken`) and Dart-core `CancellationError` (from
        // `CancelableOperation`). The `CancellationError` arm is
        // exercised by `run_to_completion_test.dart`'s
        // `'completer resolves for CancelledState'`.
        stubCreateRun();
        final controller = StreamController<BaseEvent>();
        addTearDown(controller.close);
        stubRunAgent(stream: controller.stream);

        await orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Hi')]);
        await Future<void>.delayed(Duration.zero);
        expect(orchestrator.currentState, isA<RunningState>());

        controller.addError(const CancelledException(reason: 'user'));
        await Future<void>.delayed(Duration.zero);

        expect(orchestrator.currentState, isA<CancelledState>());
      },
    );

    test(
      'CancelledException from initial startRun → CancelledState',
      () async {
        // Pins that `_handleStartError` routes a cancel during the
        // initial `startRun` await (the IdleState window) to
        // `CancelledState`, not `FailedState`.
        when(
          () => api.createRun(
            any(),
            any(),
            parentRunId: any(named: 'parentRunId'),
          ),
        ).thenThrow(const CancelledException(reason: 'user'));

        await orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Hi')]);

        expect(orchestrator.currentState, isA<CancelledState>());
      },
    );

    test(
        'cancelRun during runToCompletion createRun await yields '
        'CancelledState.preRun (IdleState arm + post-await race close)',
        () async {
      // Stop pressed during a slow createRun while in IdleState.
      // Pins two coupled contracts:
      //   - cancelRun's IdleState arm cancels `_cancelToken` so the
      //     in-flight createRun await aborts (without this arm, the
      //     run continues silently after the response arrives).
      //   - _initializeStream's post-await race close throws
      //     CancelledException when the await resolved before the
      //     token cancellation propagated, so _handleStartError can
      //     route the user's intent to CancelledState.preRun rather
      //     than overwriting it with RunningState via _subscribeToStream.
      final createRunCompleter = Completer<RunInfo>();
      when(
        () =>
            api.createRun(any(), any(), parentRunId: any(named: 'parentRunId')),
      ).thenAnswer((_) => createRunCompleter.future);
      stubRunAgent(stream: const Stream<BaseEvent>.empty());

      final runFuture = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Hi')],
        toolExecutor: (_) async => [],
      );
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<IdleState>());

      orchestrator.cancelRun();

      // Resolve the await *after* cancelRun has cancelled the token,
      // simulating the race where startRun's future already had its
      // value before the cancellation propagated.
      createRunCompleter.complete(_runInfo());
      final result = await runFuture;

      expect(
        result,
        isA<CancelledState>(),
        reason: 'state must be CancelledState; without the IdleState arm '
            'the cancel is dropped, and without the post-await race '
            'close _subscribeToStream would overwrite it with RunningState',
      );
      final cancelled = result as CancelledState;
      expect(
        cancelled.startedRun,
        isFalse,
        reason: 'pre-run cancel: no backend run was in flight from the '
            'orchestrator-state perspective',
      );
    });
  });

  group('graceful SSE close', () {
    test(
      'dispose after RunFinishedEvent does not cancel subscription',
      () async {
        stubCreateRun();

        var subscriptionCancelled = false;
        final controller = StreamController<BaseEvent>(
          onCancel: () => subscriptionCancelled = true,
        );
        stubRunAgent(stream: controller.stream);

        await orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Hi')]);

        // Emit a complete happy-path sequence.
        _happyPathEvents().forEach(controller.add);
        await Future<void>.delayed(Duration.zero);

        expect(orchestrator.currentState, isA<CompletedState>());
        // Reset flag — _handleRunFinished detaches without cancel,
        // but the stream controller may fire onCancel when the sub
        // reference is dropped. We care about the dispose() path.
        subscriptionCancelled = false;

        // Dispose after terminal event — should NOT force-cancel.
        orchestrator.dispose();

        expect(
          subscriptionCancelled,
          isFalse,
          reason: 'dispose() after RunFinishedEvent must not cancel '
              'the subscription to avoid poisoning the server '
              'connection pool',
        );

        await controller.close();
      },
    );

    test('dispose during active run still cancels subscription', () async {
      stubCreateRun();

      var subscriptionCancelled = false;
      final controller = StreamController<BaseEvent>(
        onCancel: () => subscriptionCancelled = true,
      );
      stubRunAgent(stream: controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      controller.add(
        RunStartedEvent(threadId: 'thread-1', runId: _runId),
      );
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<RunningState>());

      // Dispose while stream is active — SHOULD cancel.
      orchestrator.dispose();

      expect(
        subscriptionCancelled,
        isTrue,
        reason: 'dispose() during active run must cancel subscription',
      );

      await controller.close();
    });

    test('RunErrorEvent still force-cancels subscription', () async {
      stubCreateRun();

      var subscriptionCancelled = false;
      final controller = StreamController<BaseEvent>(
        onCancel: () => subscriptionCancelled = true,
      );
      stubRunAgent(stream: controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      controller
        ..add(RunStartedEvent(threadId: 'thread-1', runId: _runId))
        ..add(const RunErrorEvent(message: 'backend error'));
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<FailedState>());
      expect(
        subscriptionCancelled,
        isTrue,
        reason: 'RunErrorEvent should force-cancel to clean up',
      );

      await controller.close();
    });
  });

  group('AG-UI state round-trip', () {
    test('sends the held aguiState to the backend', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: const ToolRegistry(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final history = ThreadHistory(
        messages: [
          TextMessage.create(
            id: 'prior-user',
            user: ChatUser.user,
            text: 'Search',
          ),
        ],
        aguiState: const {'filter': 'docs', 'citations': <String>[]},
      );

      runs.merge(RunStore.holding(_key.threadId, history));
      await orchestrator.startRun(
        key: _key,
        userMessage: [const TextPart('More')],
      );
      await Future<void>.delayed(Duration.zero);

      final captured = verify(
        () => agUiStreamClient.runAgent(
          any(),
          captureAny(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).captured;

      final input = captured.first as SimpleRunAgentInput;
      final state = input.state as Map<String, dynamic>;
      expect(state, containsPair('filter', 'docs'));
      expect(
        state,
        containsPair('citations', <String>[]),
      );
    });

    test('seeds the run with every citation-bearing run-scoped key emptied',
        () async {
      // The premise the whole citation path rests on: because the outbound
      // state carries no `citations`, a namespace with a non-empty `citations`
      // in the run's terminal snapshot populated it during that run, which is
      // what lets the extractor credit a snapshot unscoped. The cumulative
      // index must survive or cited ids stop resolving, and `document_filter`
      // must survive or document filtering silently stops.
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: const ToolRegistry(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      final history = ThreadHistory(
        messages: [
          TextMessage.create(
            id: 'prior-user',
            user: ChatUser.user,
            text: 'Search',
          ),
        ],
        aguiState: const {
          'rag': {
            'citation_index': {
              'chunk-1': {
                'chunk_id': 'chunk-1',
                'content': 'Citation text',
                'document_id': 'doc-1',
                'document_uri': 'https://example.com/doc.pdf',
              },
            },
            'citations': ['chunk-1'],
            'searches': {'q': <dynamic>[]},
            'document_filter': "id = 'doc-1'",
          },
          // Here only `analysis` carries `executions`, so the two namespaces
          // must come back cleared of different key sets.
          'analysis': {
            'citation_index': <String, dynamic>{},
            'citations': ['stale-chunk'],
            'searches': <String, dynamic>{},
            'executions': [
              {'code': 'print(1)', 'stdout': '1'},
            ],
          },
          'bubble-sandbox': {'anything': 1},
        },
      );

      runs.merge(RunStore.holding(_key.threadId, history));
      await orchestrator.startRun(
        key: _key,
        userMessage: [const TextPart('More')],
      );
      await Future<void>.delayed(Duration.zero);

      final captured = verify(
        () => agUiStreamClient.runAgent(
          any(),
          captureAny(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).captured;
      final state =
          (captured.first as SimpleRunAgentInput).state as Map<String, dynamic>;

      final rag = state['rag'] as Map<String, dynamic>;
      expect(rag['citations'], isEmpty);
      expect(rag['searches'], isEmpty);
      expect(rag['citation_index'], hasLength(1));
      expect(rag['document_filter'], "id = 'doc-1'");

      final analysis = state['analysis'] as Map<String, dynamic>;
      expect(analysis['citations'], isEmpty);
      expect(analysis['executions'], isEmpty);

      expect(state['bubble-sandbox'], equals({'anything': 1}));
    });

    test(
      'state accumulated via StateSnapshotEvent survives to resume run',
      () async {
        orchestrator = RunOrchestrator(
          runs: runs,
          llmProvider: AgUiLlmProvider(
            api: api,
            agUiStreamClient: agUiStreamClient,
          ),
          toolRegistry: _registryWith(),
          logger: logger,
        );
        stubCreateRun();
        var callCount = 0;
        when(
          () => agUiStreamClient.runAgent(
            any(),
            captureAny(),
            cancelToken: any(named: 'cancelToken'),
            resumePolicy: any(named: 'resumePolicy'),
            onReconnectStatus: any(named: 'onReconnectStatus'),
          ),
        ).thenAnswer((_) {
          callCount++;
          if (callCount == 1) {
            // First run: emit state snapshot + tool call.
            return _wrap(
              Stream<BaseEvent>.fromIterable([
                RunStartedEvent(threadId: 'thread-1', runId: _runId),
                const StateSnapshotEvent(
                  snapshot: {'rag_context': 'doc-42', 'turn': 1},
                ),
                const ToolCallStartEvent(
                  toolCallId: 'tc-1',
                  toolCallName: 'weather',
                ),
                const ToolCallArgsEvent(
                  toolCallId: 'tc-1',
                  delta: '{"city":"NYC"}',
                ),
                const ToolCallEndEvent(toolCallId: 'tc-1'),
                const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
              ]),
            );
          }
          // Second run: just complete.
          return _wrap(
            Stream.fromIterable(_resumeTextEvents(runId: _secondRunId)),
          );
        });

        await orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Weather?')]);
        await Future<void>.delayed(Duration.zero);
        expect(orchestrator.currentState, isA<ToolYieldingState>());

        await orchestrator.submitToolOutputs(_executedTools());
        await Future<void>.delayed(Duration.zero);
        expect(orchestrator.currentState, isA<CompletedState>());

        // Verify the second runAgent call received the state from the snapshot.
        final captured = verify(
          () => agUiStreamClient.runAgent(
            any(),
            captureAny(),
            cancelToken: any(named: 'cancelToken'),
            resumePolicy: any(named: 'resumePolicy'),
            onReconnectStatus: any(named: 'onReconnectStatus'),
          ),
        ).captured;

        // captured has 2 entries: first call and second call.
        final resumeInput = captured[1] as SimpleRunAgentInput;
        final state = resumeInput.state as Map<String, dynamic>;
        expect(state, containsPair('rag_context', 'doc-42'));
        expect(state, containsPair('turn', 1));
      },
    );

    test('state modified across multiple runs via runToCompletion', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      var callCount = 0;
      when(
        () => agUiStreamClient.runAgent(
          any(),
          captureAny(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((_) {
        callCount++;
        if (callCount == 1) {
          // Run 1: set initial state + yield tool.
          return _wrap(
            Stream<BaseEvent>.fromIterable([
              RunStartedEvent(threadId: 'thread-1', runId: _runId),
              const StateSnapshotEvent(
                snapshot: {'turn': 1, 'docs': <String>[]},
              ),
              const ToolCallStartEvent(
                toolCallId: 'tc-1',
                toolCallName: 'weather',
              ),
              const ToolCallArgsEvent(
                toolCallId: 'tc-1',
                delta: '{"city":"NYC"}',
              ),
              const ToolCallEndEvent(toolCallId: 'tc-1'),
              const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
            ]),
          );
        }
        if (callCount == 2) {
          // Run 2: update state via new snapshot + yield tool again.
          return _wrap(
            Stream<BaseEvent>.fromIterable([
              RunStartedEvent(threadId: 'thread-1', runId: _secondRunId),
              const StateSnapshotEvent(
                snapshot: {
                  'turn': 2,
                  'docs': ['doc-a'],
                },
              ),
              const ToolCallStartEvent(
                toolCallId: 'tc-2',
                toolCallName: 'weather',
              ),
              const ToolCallArgsEvent(
                toolCallId: 'tc-2',
                delta: '{"city":"LA"}',
              ),
              const ToolCallEndEvent(toolCallId: 'tc-2'),
              const RunFinishedEvent(threadId: 'thread-1', runId: _secondRunId),
            ]),
          );
        }
        // Run 3: complete.
        return _wrap(
          Stream.fromIterable(_resumeTextEvents(runId: '$_runId-3')),
        );
      });

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (pending) async {
          return pending
              .map(
                (tc) => tc.copyWith(
                  status: ToolCallStatus.completed,
                  result: 'result',
                ),
              )
              .toList();
        },
      );
      expect(result, isA<CompletedState>());

      final captured = verify(
        () => agUiStreamClient.runAgent(
          any(),
          captureAny(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).captured;

      // 3 calls total.
      expect(captured, hasLength(3));

      // Run 1: initial state should be empty (an empty store).
      final input1 = captured[0] as SimpleRunAgentInput;
      final state1 = input1.state as Map<String, dynamic>;
      expect(state1, isEmpty);

      // Run 2: state from StateSnapshotEvent in run 1.
      final input2 = captured[1] as SimpleRunAgentInput;
      final state2 = input2.state as Map<String, dynamic>;
      expect(state2, containsPair('turn', 1));
      expect(state2['docs'], isEmpty);

      // Run 3: state updated by StateSnapshotEvent in run 2.
      final input3 = captured[2] as SimpleRunAgentInput;
      final state3 = input3.state as Map<String, dynamic>;
      expect(state3, containsPair('turn', 2));
      expect(
        state3['docs'],
        equals(['doc-a']),
      );
    });

    test('empty state sent when the store is empty and no snapshot came',
        () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: const ToolRegistry(),
        logger: logger,
      );
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      final captured = verify(
        () => agUiStreamClient.runAgent(
          any(),
          captureAny(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).captured;

      final input = captured.first as SimpleRunAgentInput;
      final state = input.state as Map<String, dynamic>;
      expect(state, isEmpty);
    });
  });

  group('dispose', () {
    test('cleans up resources', () async {
      orchestrator.dispose();

      expect(
        () => orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Hi')]),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('disposed'),
          ),
        ),
      );
    });

    test('stateChanges stream closes on dispose', () async {
      final done = Completer<void>();
      orchestrator.stateChanges.listen(null, onDone: done.complete);

      orchestrator.dispose();

      await expectLater(done.future, completes);
    });

    test('dispose during active run does not throw', () async {
      stubCreateRun();
      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<RunningState>());

      // Dispose while the stream is still open — should not throw.
      orchestrator.dispose();

      // Emitting after dispose should be silently ignored.
      controller.addError(Exception('connection closed'));
      await controller.close();
    });

    test('double dispose is a no-op', () {
      orchestrator
        ..dispose()
        ..dispose(); // Second call should not throw.
    });
  });

  group('citation extraction', () {
    // A run's cited set arrives either in one terminal StateSnapshotEvent or,
    // for a thread recorded before the backend switched carriers, as
    // StateDeltaEvents whose post-delta `citations` is that contribution's
    // absolute set. Either way `citations` is run-scoped — the turn seeds it
    // empty — while `citation_index` is session-cumulative, so an id cited by
    // an earlier run still resolves.
    StateDeltaEvent namespaceDelta(
      String namespace, {
      required Map<String, Map<String, dynamic>> citationIndex,
      required List<String> citations,
      Map<String, dynamic>? searches,
    }) =>
        StateDeltaEvent(
          delta: [
            {
              'op': 'add',
              'path': '/$namespace',
              'value': {
                'citation_index': citationIndex,
                'citations': citations,
                if (searches != null) 'searches': searches,
              },
            },
          ],
        );

    StateDeltaEvent ragDelta({
      required Map<String, Map<String, dynamic>> citationIndex,
      required List<String> citations,
      Map<String, dynamic>? searches,
    }) =>
        namespaceDelta(
          'rag',
          citationIndex: citationIndex,
          citations: citations,
          searches: searches,
        );

    Map<String, dynamic> citation(
      String chunkId, {
      String documentId = 'doc-1',
      List<String>? pictureRefs,
    }) =>
        {
          'chunk_id': chunkId,
          'content': 'Citation text',
          'document_id': documentId,
          'document_uri': 'https://example.com/doc.pdf',
          if (pictureRefs != null) 'picture_refs': pictureRefs,
        };

    /// One retrieval row carrying an inline figure's base64 bytes, shaped like
    /// a `rag.searches` entry.
    Map<String, dynamic> figureSearch(
      String documentId,
      String ref,
      String base64Bytes,
    ) =>
        {
          'q': [
            {
              'content': 'row',
              'document_id': documentId,
              'image_data': {ref: base64Bytes},
            },
          ],
        };

    List<BaseEvent> citationEvents() => [
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
          const TextMessageStartEvent(messageId: 'msg-1'),
          const TextMessageContentEvent(messageId: 'msg-1', delta: 'Answer'),
          ragDelta(
            citationIndex: {'chunk-1': citation('chunk-1')},
            citations: ['chunk-1'],
          ),
          const TextMessageEndEvent(messageId: 'msg-1'),
          const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
        ];

    test('populates messageStates with citations on CompletedState', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(citationEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Search')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());
      final completed = orchestrator.currentState as CompletedState;
      final messageStates = completed.conversation.messageStates;

      expect(messageStates, hasLength(1));
      final entry = messageStates.values.first;
      expect(entry.runId, _runId);
      expect(entry.sourceReferences, hasLength(1));
      expect(entry.sourceReferences[0].chunkId, 'chunk-1');
    });

    test('resolves the citations a run made before it was cancelled', () async {
      // Stopping a turn midway keeps the answer streamed so far, and that text
      // can already name the chunks it cited: their sources must survive the
      // cancel for the answer to show them as numbers.
      stubCreateRun();
      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Search')]);
      citationEvents()
          .where((e) => e is! TextMessageEndEvent && e is! RunFinishedEvent)
          .forEach(controller.add);
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<RunningState>());

      orchestrator.cancelRun();

      final cancelled = orchestrator.currentState as CancelledState;
      final entry = cancelled.conversation!.messageStates.values.single;
      expect(entry.sourceReferences.single.chunkId, 'chunk-1');

      await controller.close();
    });

    test("credits citations from the run's terminal state snapshot", () async {
      // The backend carries a run's cited set in one StateSnapshotEvent
      // emitted just before RUN_FINISHED, with no deltas at all.
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable(<BaseEvent>[
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
          const TextMessageStartEvent(messageId: 'msg-1'),
          const TextMessageContentEvent(messageId: 'msg-1', delta: 'Answer'),
          const TextMessageEndEvent(messageId: 'msg-1'),
          StateSnapshotEvent(
            snapshot: {
              'rag': {
                'citation_index': {'chunk-1': citation('chunk-1')},
                'citations': ['chunk-1'],
              },
            },
          ),
          const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
        ]),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Search')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());
      final completed = orchestrator.currentState as CompletedState;
      final refs =
          completed.conversation.messageStates.values.first.sourceReferences;

      expect(refs, hasLength(1));
      expect(refs[0].chunkId, 'chunk-1');
    });

    test('populates messageStates with runId even without citations', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(_happyPathEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());
      final completed = orchestrator.currentState as CompletedState;
      final messageStates = completed.conversation.messageStates;

      expect(messageStates, hasLength(1));
      final entry = messageStates.values.first;
      expect(entry.runId, _runId);
      expect(entry.sourceReferences, isEmpty);
    });

    test('unions citations across multiple deltas in one run', () async {
      // Two skill invocations in a single run. The backend clears citations at
      // each invocation start, so each delta carries only that invocation's
      // set; the union is the run's complete cited set (Issue 2).
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable(<BaseEvent>[
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
          const TextMessageStartEvent(messageId: 'msg-1'),
          const TextMessageContentEvent(messageId: 'msg-1', delta: 'Answer'),
          ragDelta(
            citationIndex: {'chunk-1': citation('chunk-1')},
            citations: ['chunk-1'],
          ),
          ragDelta(
            citationIndex: {
              'chunk-1': citation('chunk-1'),
              'chunk-2': citation('chunk-2'),
            },
            citations: ['chunk-2'],
          ),
          const TextMessageEndEvent(messageId: 'msg-1'),
          const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
        ]),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Search')]);
      await Future<void>.delayed(Duration.zero);

      final completed = orchestrator.currentState as CompletedState;
      final refs =
          completed.conversation.messageStates.values.first.sourceReferences;
      expect(refs, hasLength(2));
      expect(
        refs.map((r) => r.chunkId),
        containsAll(<String>['chunk-1', 'chunk-2']),
      );
    });

    test('keeps an earlier invocation figure after a later one wipes searches',
        () async {
      // Two skill invocations in one run. Invocation 1 cites chunk-1, whose
      // inline figure bytes ride its searches; invocation 2 cites chunk-2 and
      // REPLACES the rag block, so searches no longer holds chunk-1's figure.
      // The turn-level figure accumulator must preserve it.
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable(<BaseEvent>[
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
          const TextMessageStartEvent(messageId: 'msg-1'),
          const TextMessageContentEvent(messageId: 'msg-1', delta: 'Answer'),
          ragDelta(
            citationIndex: {
              'chunk-1': citation('chunk-1', pictureRefs: ['#/pictures/0']),
            },
            citations: ['chunk-1'],
            searches: figureSearch('doc-1', '#/pictures/0', 'aGVsbG8='),
          ),
          ragDelta(
            citationIndex: {
              'chunk-1': citation('chunk-1', pictureRefs: ['#/pictures/0']),
              'chunk-2': citation('chunk-2', documentId: 'doc-2'),
            },
            citations: ['chunk-2'],
            searches: const {
              'q': [
                {'content': 'row', 'document_id': 'doc-2'},
              ],
            },
          ),
          const TextMessageEndEvent(messageId: 'msg-1'),
          const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
        ]),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Search')]);
      await Future<void>.delayed(Duration.zero);

      final completed = orchestrator.currentState as CompletedState;
      final refs =
          completed.conversation.messageStates.values.first.sourceReferences;
      final chunk1 = refs.firstWhere((r) => r.chunkId == 'chunk-1');
      expect(chunk1.figures, hasLength(1));
      expect(chunk1.figures.single.ref, '#/pictures/0');
      expect(chunk1.figures.single.bytes, utf8.encode('hello'));
    });

    test('credits both carriers when a snapshot and a delta share one run',
        () async {
      // A run can carry both: the terminal snapshot, and a delta from the
      // feedback tool. rag's cumulative citation_index still resolves a chunk a
      // prior turn cited, but rag was not invoked this run, so its run-scoped
      // citations comes back as the turn seeded it — empty — and only the
      // analysis namespace the delta touched may be credited.
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable(<BaseEvent>[
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
          const StateSnapshotEvent(
            snapshot: {
              'rag': {
                'citation_index': {
                  'seed-chunk': {
                    'chunk_id': 'seed-chunk',
                    'content': 'Seed citation',
                    'document_id': 'doc-seed',
                    'document_uri': 'https://example.com/seed.pdf',
                  },
                },
                'citations': <String>[],
              },
            },
          ),
          const TextMessageStartEvent(messageId: 'msg-1'),
          const TextMessageContentEvent(messageId: 'msg-1', delta: 'Answer'),
          namespaceDelta(
            'analysis',
            citationIndex: {'chunk-2': citation('chunk-2')},
            citations: ['chunk-2'],
          ),
          const TextMessageEndEvent(messageId: 'msg-1'),
          const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
        ]),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Analyze')]);
      await Future<void>.delayed(Duration.zero);

      final completed = orchestrator.currentState as CompletedState;
      final refs =
          completed.conversation.messageStates.values.first.sourceReferences;
      expect(refs.map((r) => r.chunkId), ['chunk-2']);
    });

    test('credits nothing when the terminal snapshot cites nothing', () async {
      // The snapshot's cumulative citation_index can resolve a chunk, but the
      // run cited none. Credit follows what `citations` says was cited, not
      // what the index happens to be able to resolve.
      stubCreateRun();
      stubRunAgent(
        stream: Stream.fromIterable(<BaseEvent>[
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
          const StateSnapshotEvent(
            snapshot: {
              'rag': {
                'citation_index': {
                  'seed-chunk': {
                    'chunk_id': 'seed-chunk',
                    'content': 'Seed citation',
                    'document_id': 'doc-seed',
                    'document_uri': 'https://example.com/seed.pdf',
                  },
                },
                'citations': <String>[],
              },
            },
          ),
          const TextMessageStartEvent(messageId: 'msg-1'),
          const TextMessageContentEvent(messageId: 'msg-1', delta: 'Answer'),
          const TextMessageEndEvent(messageId: 'msg-1'),
          const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
        ]),
      );

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Search')]);
      await Future<void>.delayed(Duration.zero);

      final completed = orchestrator.currentState as CompletedState;
      final entry = completed.conversation.messageStates.values.first;
      expect(entry.runId, _runId);
      expect(entry.sourceReferences, isEmpty);
    });

    test('extracts citations at ToolYieldingState', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();

      final toolCallWithCitations = <BaseEvent>[
        RunStartedEvent(threadId: 'thread-1', runId: _runId),
        ragDelta(
          citationIndex: {'chunk-1': citation('chunk-1')},
          citations: ['chunk-1'],
        ),
        const ToolCallStartEvent(
          toolCallId: 'tc-1',
          toolCallName: 'weather',
        ),
        const ToolCallArgsEvent(
          toolCallId: 'tc-1',
          delta: '{"city":"NYC"}',
        ),
        const ToolCallEndEvent(toolCallId: 'tc-1'),
        const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
      ];

      stubRunAgent(stream: Stream.fromIterable(toolCallWithCitations));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Weather?')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<ToolYieldingState>());
      final yielding = orchestrator.currentState as ToolYieldingState;
      final messageStates = yielding.conversation.messageStates;

      expect(messageStates, hasLength(1));
      expect(messageStates.values.first.sourceReferences, hasLength(1));
    });

    test('citations accumulate across tool-resume cycle', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      var callCount = 0;
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((_) {
        callCount++;
        if (callCount == 1) {
          // Invocation 1 cites chunk-1.
          return _wrap(
            Stream<BaseEvent>.fromIterable([
              RunStartedEvent(threadId: 'thread-1', runId: _runId),
              ragDelta(
                citationIndex: {'chunk-1': citation('chunk-1')},
                citations: ['chunk-1'],
              ),
              const ToolCallStartEvent(
                toolCallId: 'tc-1',
                toolCallName: 'weather',
              ),
              const ToolCallArgsEvent(
                toolCallId: 'tc-1',
                delta: '{"city":"NYC"}',
              ),
              const ToolCallEndEvent(toolCallId: 'tc-1'),
              const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
            ]),
          );
        }
        // Invocation 2 clears citations and cites only chunk-2; the index
        // stays session-cumulative.
        return _wrap(
          Stream<BaseEvent>.fromIterable([
            RunStartedEvent(threadId: 'thread-1', runId: _secondRunId),
            const TextMessageStartEvent(messageId: 'msg-2'),
            const TextMessageContentEvent(messageId: 'msg-2', delta: 'Done'),
            ragDelta(
              citationIndex: {
                'chunk-1': citation('chunk-1'),
                'chunk-2': citation('chunk-2'),
              },
              citations: ['chunk-2'],
            ),
            const TextMessageEndEvent(messageId: 'msg-2'),
            const RunFinishedEvent(threadId: 'thread-1', runId: _secondRunId),
          ]),
        );
      });

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Search')],
        toolExecutor: (pending) async {
          return pending
              .map(
                (tc) => tc.copyWith(
                  status: ToolCallStatus.completed,
                  result: 'result',
                ),
              )
              .toList();
        },
      );

      expect(result, isA<CompletedState>());
      final completed = result as CompletedState;
      final messageStates = completed.conversation.messageStates;

      expect(messageStates, hasLength(1));
      final entry = messageStates.values.first;
      expect(entry.sourceReferences, hasLength(2));
      expect(entry.sourceReferences[0].chunkId, 'chunk-1');
      expect(entry.sourceReferences[1].chunkId, 'chunk-2');
    });

    test("keeps both runs' figures across a snapshot-carried tool resume",
        () async {
      // A turn spanning two runs, each carrying its cited set in its own
      // terminal snapshot. `citation_index` is session-cumulative, so run 1's
      // chunk still resolves from run 2's snapshot — but `searches` is cleared
      // per run, so run 2's snapshot holds none of run 1's figure bytes. The
      // turn accumulator is the only thing that can still supply them, which
      // makes this the case where a lost merge is silent: the citation renders
      // with its text intact and its image missing.
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      var callCount = 0;
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((_) {
        callCount++;
        if (callCount == 1) {
          return _wrap(
            Stream<BaseEvent>.fromIterable([
              RunStartedEvent(threadId: 'thread-1', runId: _runId),
              const ToolCallStartEvent(
                toolCallId: 'tc-1',
                toolCallName: 'weather',
              ),
              const ToolCallArgsEvent(
                toolCallId: 'tc-1',
                delta: '{"city":"NYC"}',
              ),
              const ToolCallEndEvent(toolCallId: 'tc-1'),
              StateSnapshotEvent(
                snapshot: {
                  'rag': {
                    'citation_index': {
                      'chunk-1':
                          citation('chunk-1', pictureRefs: ['#/pictures/0']),
                    },
                    'citations': ['chunk-1'],
                    'searches':
                        figureSearch('doc-1', '#/pictures/0', 'aGVsbG8='),
                  },
                },
              ),
              const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
            ]),
          );
        }
        return _wrap(
          Stream<BaseEvent>.fromIterable([
            RunStartedEvent(threadId: 'thread-1', runId: _secondRunId),
            const TextMessageStartEvent(messageId: 'msg-2'),
            const TextMessageContentEvent(messageId: 'msg-2', delta: 'Done'),
            StateSnapshotEvent(
              snapshot: {
                'rag': {
                  'citation_index': {
                    'chunk-1':
                        citation('chunk-1', pictureRefs: ['#/pictures/0']),
                    'chunk-2': citation(
                      'chunk-2',
                      documentId: 'doc-2',
                      pictureRefs: ['#/pictures/0'],
                    ),
                  },
                  'citations': ['chunk-2'],
                  'searches': figureSearch('doc-2', '#/pictures/0', 'd29ybGQ='),
                },
              },
            ),
            const TextMessageEndEvent(messageId: 'msg-2'),
            const RunFinishedEvent(threadId: 'thread-1', runId: _secondRunId),
          ]),
        );
      });

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Search')],
        toolExecutor: (pending) async => pending
            .map(
              (tc) => tc.copyWith(
                status: ToolCallStatus.completed,
                result: 'result',
              ),
            )
            .toList(),
      );

      final completed = result as CompletedState;
      final refs =
          completed.conversation.messageStates.values.first.sourceReferences;

      expect(refs.map((r) => r.chunkId), ['chunk-1', 'chunk-2']);
      expect(refs[0].figures.single.bytes, base64Decode('aGVsbG8='));
      expect(refs[1].figures.single.bytes, base64Decode('d29ybGQ='));
    });

    test('duplicate chunks across segments are deduplicated', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      stubCreateRun();
      var callCount = 0;
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((_) {
        callCount++;
        if (callCount == 1) {
          // Invocation 1 cites chunk-1 and chunk-2.
          return _wrap(
            Stream<BaseEvent>.fromIterable([
              RunStartedEvent(threadId: 'thread-1', runId: _runId),
              ragDelta(
                citationIndex: {
                  'chunk-1': citation('chunk-1'),
                  'chunk-2': citation('chunk-2'),
                },
                citations: ['chunk-1', 'chunk-2'],
              ),
              const ToolCallStartEvent(
                toolCallId: 'tc-1',
                toolCallName: 'weather',
              ),
              const ToolCallArgsEvent(
                toolCallId: 'tc-1',
                delta: '{"city":"NYC"}',
              ),
              const ToolCallEndEvent(toolCallId: 'tc-1'),
              const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
            ]),
          );
        }
        // Invocation 2 re-cites chunk-2 (duplicate) and adds chunk-3.
        return _wrap(
          Stream<BaseEvent>.fromIterable([
            RunStartedEvent(threadId: 'thread-1', runId: _secondRunId),
            const TextMessageStartEvent(messageId: 'msg-2'),
            const TextMessageContentEvent(
              messageId: 'msg-2',
              delta: 'Done',
            ),
            ragDelta(
              citationIndex: {
                'chunk-1': citation('chunk-1'),
                'chunk-2': citation('chunk-2'),
                'chunk-3': citation('chunk-3'),
              },
              citations: ['chunk-2', 'chunk-3'],
            ),
            const TextMessageEndEvent(messageId: 'msg-2'),
            const RunFinishedEvent(threadId: 'thread-1', runId: _secondRunId),
          ]),
        );
      });

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Search')],
        toolExecutor: (pending) async {
          return pending
              .map(
                (tc) => tc.copyWith(
                  status: ToolCallStatus.completed,
                  result: 'result',
                ),
              )
              .toList();
        },
      );

      expect(result, isA<CompletedState>());
      final completed = result as CompletedState;
      final refs =
          completed.conversation.messageStates.values.first.sourceReferences;

      // chunk-2 appeared in both segments; should appear only once.
      expect(refs, hasLength(3));
      expect(refs[0].chunkId, 'chunk-1');
      expect(refs[1].chunkId, 'chunk-2');
      expect(refs[2].chunkId, 'chunk-3');
    });

    test('reset clears citation state', () async {
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(citationEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Search')]);
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<CompletedState>());

      orchestrator.reset();

      stubRunAgent(
        stream: Stream.fromIterable(_happyPathEvents(runId: _secondRunId)),
      );
      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());
      final completed = orchestrator.currentState as CompletedState;
      final entry = completed.conversation.messageStates.values.last;
      expect(entry.sourceReferences, isEmpty);
    });

    test("does not leak a prior turn's citations into the next turn", () async {
      // Two turns back-to-back with no reset between them. Turn 1 cites
      // chunk-1; turn 2 cites nothing, but chunk-1 is still in turn 2's
      // cumulative citation_index. A turn starts with no citations, so turn
      // 2 shows no sources. Otherwise turn 1's id would resolve against turn
      // 2's state and leak in.
      stubCreateRun();
      stubRunAgent(stream: Stream.fromIterable(citationEvents()));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Search')]);
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<CompletedState>());

      stubRunAgent(
        stream: Stream.fromIterable(<BaseEvent>[
          RunStartedEvent(threadId: 'thread-1', runId: _secondRunId),
          StateSnapshotEvent(
            snapshot: {
              'rag': {
                'citation_index': {'chunk-1': citation('chunk-1')},
                'citations': <String>[],
              },
            },
          ),
          const TextMessageStartEvent(messageId: 'msg-2'),
          const TextMessageContentEvent(messageId: 'msg-2', delta: 'Answer'),
          const TextMessageEndEvent(messageId: 'msg-2'),
          const RunFinishedEvent(threadId: 'thread-1', runId: _secondRunId),
        ]),
      );
      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Again')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());
      final completed = orchestrator.currentState as CompletedState;
      final entry = completed.conversation.messageStates.values.last;
      expect(entry.sourceReferences, isEmpty);
    });

    test('preserves runId on RunErrorEvent', () async {
      stubCreateRun();

      final events = <BaseEvent>[
        RunStartedEvent(threadId: 'thread-1', runId: _runId),
        const TextMessageStartEvent(messageId: 'msg-1'),
        const TextMessageContentEvent(messageId: 'msg-1', delta: 'Partial'),
        const RunErrorEvent(message: 'server error'),
      ];
      stubRunAgent(stream: Stream.fromIterable(events));

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Search')]);
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<FailedState>());
      final failed = orchestrator.currentState as FailedState;
      final messageStates = failed.conversation!.messageStates;
      expect(messageStates, hasLength(1));
      expect(messageStates.values.first.runId, _runId);
    });

    test('preserves runId on stream error', () async {
      stubCreateRun();

      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Search')]);
      controller.add(
        RunStartedEvent(threadId: 'thread-1', runId: _runId),
      );
      await Future<void>.delayed(Duration.zero);

      controller.addError(Exception('network lost'));
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<FailedState>());
      final failed = orchestrator.currentState as FailedState;
      final messageStates = failed.conversation!.messageStates;
      expect(messageStates, hasLength(1));
      expect(messageStates.values.first.runId, _runId);

      await controller.close();
    });

    test('preserves runId on cancelRun', () async {
      stubCreateRun();

      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Search')]);
      controller.add(
        RunStartedEvent(threadId: 'thread-1', runId: _runId),
      );
      await Future<void>.delayed(Duration.zero);

      orchestrator.cancelRun();

      expect(orchestrator.currentState, isA<CancelledState>());
      final cancelled = orchestrator.currentState as CancelledState;
      final messageStates = cancelled.conversation!.messageStates;
      expect(messageStates, hasLength(1));
      expect(messageStates.values.first.runId, _runId);

      await controller.close();
    });
  });

  group('live drop tiles', () {
    test(
      'DecodeFailed yields a DroppedEventMessage(decode); run still '
      'finishes and the tracker never sees the failure',
      () async {
        stubCreateRun();
        final controller = StreamController<DecodeOutcome>();
        when(
          () => agUiStreamClient.runAgent(
            any(),
            any(),
            cancelToken: any(named: 'cancelToken'),
            resumePolicy: any(named: 'resumePolicy'),
            onReconnectStatus: any(named: 'onReconnectStatus'),
          ),
        ).thenAnswer((_) => controller.stream);

        final trackerEvents = <BaseEvent>[];
        final trackerSub = orchestrator.baseEvents.listen(trackerEvents.add);
        addTearDown(trackerSub.cancel);

        await orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Hi')]);
        // Backend run-started, then an undecodable payload, then a
        // structurally-valid text turn, then RunFinished.
        controller
          ..add(
            DecodedEvent(
              RunStartedEvent(threadId: 'thread-1', runId: _runId),
              const {'type': 'RUN_STARTED'},
            ),
          )
          ..add(
            const DecodeFailed(
              FormatException('boom'),
              <String, dynamic>{'type': 'GIBBERISH', 'foo': 'bar'},
            ),
          )
          ..add(
            const DecodedEvent(
              TextMessageStartEvent(messageId: 'msg-1'),
              {'type': 'TEXT_MESSAGE_START'},
            ),
          )
          ..add(
            const DecodedEvent(
              TextMessageContentEvent(
                messageId: 'msg-1',
                delta: 'Hello',
              ),
              {'type': 'TEXT_MESSAGE_CONTENT'},
            ),
          )
          ..add(
            const DecodedEvent(
              TextMessageEndEvent(messageId: 'msg-1'),
              {'type': 'TEXT_MESSAGE_END'},
            ),
          )
          ..add(
            const DecodedEvent(
              RunFinishedEvent(threadId: 'thread-1', runId: _runId),
              {'type': 'RUN_FINISHED'},
            ),
          );
        await Future<void>.delayed(Duration.zero);

        expect(orchestrator.currentState, isA<CompletedState>());
        final completed = orchestrator.currentState as CompletedState;
        final messages = completed.conversation.messages;
        // Drop tile must sit between the user input and the assistant
        // reply, not be flushed at run-end.
        expect(
          messages.map((m) => m.runtimeType).toList(),
          equals([TextMessage, DroppedEventMessage, TextMessage]),
        );
        final drops = messages.whereType<DroppedEventMessage>().toList();
        expect(drops, hasLength(1));
        expect(drops.single.source, equals(DropSource.decode));
        expect(drops.single.runId, equals(_runId));
        expect(drops.single.id, startsWith('dropped-$_runId-'));
        expect(drops.single.rawPayload, containsPair('type', 'GIBBERISH'));
        // The reply still landed.
        expect(
          messages.whereType<TextMessage>().where((m) => m.text == 'Hello'),
          hasLength(1),
        );
        // Tracker never saw the DecodeFailed payload — only events
        // whose application-layer processing succeeded reach
        // baseEvents, keeping the tracker consistent with the
        // conversation.
        expect(
          trackerEvents.map((e) => e.runtimeType).toList(),
          equals([
            RunStartedEvent,
            TextMessageStartEvent,
            TextMessageContentEvent,
            TextMessageEndEvent,
            RunFinishedEvent,
          ]),
        );

        await controller.close();
      },
    );

    test(
      'a processEvent throw yields DroppedEventMessage(eventProcessing); '
      'subsequent events still process',
      () async {
        stubCreateRun();
        final controller = StreamController<DecodeOutcome>();
        when(
          () => agUiStreamClient.runAgent(
            any(),
            any(),
            cancelToken: any(named: 'cancelToken'),
            resumePolicy: any(named: 'resumePolicy'),
            onReconnectStatus: any(named: 'onReconnectStatus'),
          ),
        ).thenAnswer((_) => controller.stream);

        final trackerEvents = <BaseEvent>[];
        final trackerSub = orchestrator.baseEvents.listen(trackerEvents.add);
        addTearDown(trackerSub.cancel);

        await orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Hi')]);
        controller
          ..add(
            DecodedEvent(
              RunStartedEvent(threadId: 'thread-1', runId: _runId),
              const {'type': 'RUN_STARTED'},
            ),
          )
          // Non-Map snapshot triggers the cast throw inside
          // _processStateSnapshot — the wrapper catches it.
          ..add(
            const DecodedEvent(
              StateSnapshotEvent(snapshot: ['not', 'a', 'map']),
              {
                'type': 'STATE_SNAPSHOT',
                'snapshot': ['not', 'a', 'map'],
              },
            ),
          )
          ..add(
            const DecodedEvent(
              TextMessageStartEvent(messageId: 'msg-1'),
              {'type': 'TEXT_MESSAGE_START'},
            ),
          )
          ..add(
            const DecodedEvent(
              TextMessageContentEvent(
                messageId: 'msg-1',
                delta: 'survived',
              ),
              {'type': 'TEXT_MESSAGE_CONTENT'},
            ),
          )
          ..add(
            const DecodedEvent(
              TextMessageEndEvent(messageId: 'msg-1'),
              {'type': 'TEXT_MESSAGE_END'},
            ),
          )
          ..add(
            const DecodedEvent(
              RunFinishedEvent(threadId: 'thread-1', runId: _runId),
              {'type': 'RUN_FINISHED'},
            ),
          );
        await Future<void>.delayed(Duration.zero);

        expect(orchestrator.currentState, isA<CompletedState>());
        final completed = orchestrator.currentState as CompletedState;
        final messages = completed.conversation.messages;
        final drops = messages.whereType<DroppedEventMessage>().toList();
        expect(drops, hasLength(1));
        expect(drops.single.source, equals(DropSource.eventProcessing));
        expect(drops.single.rawPayload, containsPair('type', 'STATE_SNAPSHOT'));
        // The text turn that arrived after the throw still rendered.
        expect(
          messages.whereType<TextMessage>().where((m) => m.text == 'survived'),
          hasLength(1),
        );
        // The throwing StateSnapshotEvent never reaches baseEvents —
        // a tracker observing the stream stays consistent with the
        // conversation, which never reflected the bad snapshot.
        expect(
          trackerEvents.map((e) => e.runtimeType).toList(),
          equals([
            RunStartedEvent,
            TextMessageStartEvent,
            TextMessageContentEvent,
            TextMessageEndEvent,
            RunFinishedEvent,
          ]),
        );

        await controller.close();
      },
    );

    test(
      'live DecodeFailed with String rawData preserves it on the tile',
      () async {
        // Top-level JSON parse failures arrive with `rawData: String`.
        // The orchestrator must pass that through unmodified — the tile
        // widget renders the raw bytes so a developer can inspect the
        // wire content the parser rejected.
        stubCreateRun();
        final controller = StreamController<DecodeOutcome>();
        when(
          () => agUiStreamClient.runAgent(
            any(),
            any(),
            cancelToken: any(named: 'cancelToken'),
            resumePolicy: any(named: 'resumePolicy'),
            onReconnectStatus: any(named: 'onReconnectStatus'),
          ),
        ).thenAnswer((_) => controller.stream);

        await orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Hi')]);
        controller
          ..add(
            DecodedEvent(
              RunStartedEvent(threadId: 'thread-1', runId: _runId),
              const {'type': 'RUN_STARTED'},
            ),
          )
          ..add(
            const DecodeFailed(
              FormatException('Unexpected character'),
              'not valid json at all',
            ),
          )
          ..add(
            const DecodedEvent(
              RunFinishedEvent(threadId: 'thread-1', runId: _runId),
              {'type': 'RUN_FINISHED'},
            ),
          );
        await Future<void>.delayed(Duration.zero);

        final completed = orchestrator.currentState as CompletedState;
        final drop = completed.conversation.messages
            .whereType<DroppedEventMessage>()
            .single;
        expect(drop.rawPayload, equals('not valid json at all'));

        await controller.close();
      },
    );

    test(
      'live drop tile ids align with the replay formula at the same '
      'event position',
      () async {
        // Live mints `dropped-${runId}-${eventIndex}` from a per-event
        // counter; replay mints `dropped-${runId}-${i}` from the loop
        // index over backend-stored events. Both formulas must produce
        // the same id for the same backend event so reload reconstructs
        // the same drop set. This pins the live counter's positional
        // invariant; the replay-side companion is in
        // `soliplex_api_test.dart`'s `replay drop tile ids are
        // deterministic across reloads`.
        stubCreateRun();
        final controller = StreamController<DecodeOutcome>();
        when(
          () => agUiStreamClient.runAgent(
            any(),
            any(),
            cancelToken: any(named: 'cancelToken'),
            resumePolicy: any(named: 'resumePolicy'),
            onReconnectStatus: any(named: 'onReconnectStatus'),
          ),
        ).thenAnswer((_) => controller.stream);

        await orchestrator
            .startRun(key: _key, userMessage: [const TextPart('Hi')]);
        // Outcome positions: 0 RunStarted, 1 DecodeFailed, 2 TextStart,
        // 3 STATE_SNAPSHOT (throws inside processEvent), 4 RunFinished.
        controller
          ..add(
            DecodedEvent(
              RunStartedEvent(threadId: 'thread-1', runId: _runId),
              const {'type': 'RUN_STARTED'},
            ),
          )
          ..add(
            const DecodeFailed(
              FormatException('boom'),
              {'type': 'GIBBERISH'},
            ),
          )
          ..add(
            const DecodedEvent(
              TextMessageStartEvent(messageId: 'msg-1'),
              {'type': 'TEXT_MESSAGE_START'},
            ),
          )
          ..add(
            const DecodedEvent(
              StateSnapshotEvent(snapshot: ['not', 'a', 'map']),
              {
                'type': 'STATE_SNAPSHOT',
                'snapshot': ['not', 'a', 'map'],
              },
            ),
          )
          ..add(
            const DecodedEvent(
              RunFinishedEvent(threadId: 'thread-1', runId: _runId),
              {'type': 'RUN_FINISHED'},
            ),
          );
        await Future<void>.delayed(Duration.zero);

        final completed = orchestrator.currentState as CompletedState;
        final drops = completed.conversation.messages
            .whereType<DroppedEventMessage>()
            .map((m) => m.id)
            .toList();
        // Replay over the same backend events would mint these same
        // ids — `dropped-<runId>-<positional-index>` aligns the live
        // counter to the replay loop's `i`.
        expect(
          drops,
          equals(['dropped-$_runId-1', 'dropped-$_runId-3']),
        );

        await controller.close();
      },
    );

    test('logs a decode failure that arrives after the run ended', () async {
      // There is no run left to show its tile on, so the log is the only
      // trace of it.
      stubCreateRun();
      final controller = StreamController<DecodeOutcome>();
      addTearDown(controller.close);
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((_) => controller.stream);

      await orchestrator
          .startRun(key: _key, userMessage: [const TextPart('Hi')]);
      controller
        ..add(
          DecodedEvent(
            RunStartedEvent(threadId: 'thread-1', runId: _runId),
            const {'type': 'RUN_STARTED'},
          ),
        )
        ..add(
          const DecodedEvent(
            RunFinishedEvent(threadId: 'thread-1', runId: _runId),
            {'type': 'RUN_FINISHED'},
          ),
        )
        ..add(
          const DecodeFailed(
            FormatException('boom', '{"text": "what the user typed"}'),
            {'type': 'LATE'},
          ),
        );
      await Future<void>.delayed(Duration.zero);

      expect(orchestrator.currentState, isA<CompletedState>());
      final logged = verify(
        () => logger.error(
          any(),
          stackTrace: any(named: 'stackTrace'),
          attributes: captureAny(named: 'attributes'),
        ),
      ).captured.single as Map<String, Object?>;
      // Described rather than forwarded: a decode failure can carry its
      // payload.
      expect(logged['failure'], 'FormatException: boom');
    });
  });

  group('history sent', () {
    // One response: a client tool call, then text. Runs it, has the call
    // answered by [execute], and describes the history the resume sent.
    Future<List<String>> resumedHistory(
      ToolCallInfo Function(ToolCallInfo) execute,
    ) async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
        sendFullHistory: () => true,
      );
      stubCreateRun();
      var call = 0;
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((_) {
        call++;
        return _wrap(
          Stream.fromIterable(
            call == 1
                ? [
                    RunStartedEvent(threadId: 'thread-1', runId: _runId),
                    const TextMessageStartEvent(messageId: 'p'),
                    const TextMessageEndEvent(messageId: 'p'),
                    const ToolCallStartEvent(
                      toolCallId: 'call_0',
                      toolCallName: 'weather',
                      parentMessageId: 'p',
                    ),
                    const ToolCallArgsEvent(toolCallId: 'call_0', delta: '{}'),
                    const ToolCallEndEvent(toolCallId: 'call_0'),
                    const TextMessageStartEvent(messageId: 't'),
                    const TextMessageContentEvent(
                      messageId: 't',
                      delta: 'Checking',
                    ),
                    const TextMessageEndEvent(messageId: 't'),
                    const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
                  ]
                : _resumeTextEvents(runId: _secondRunId),
          ),
        );
      });

      await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (pending) async =>
            [for (final tc in pending) execute(tc)],
      );

      final captured = verify(
        () => agUiStreamClient.runAgent(
          any(),
          captureAny(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).captured;
      final resumed = (captured[1]! as SimpleRunAgentInput).messages!;
      return [
        for (final m in resumed)
          switch (m) {
            UserMessage() => 'user',
            AssistantMessage(:final id, :final toolCalls) =>
              '$id:${toolCalls?.length ?? 0}',
            ToolMessage(:final toolCallId, :final content) =>
              '$toolCallId=$content',
            _ => m.runtimeType.toString(),
          },
      ];
    }

    test(
        'a resume carries its own turn when another run was loaded while it '
        'streamed', () async {
      RunRecord stored(
        String runId,
        List<Message> input, {
        required bool finished,
      }) =>
          RunRecord(
            runId: runId,
            parentRunId: null,
            input: [for (final message in input) message.toJson()],
            state: {'sentTo': runId},
            events: [
              if (finished)
                for (final event in <BaseEvent>[
                  RunStartedEvent(threadId: 'thread-1', runId: runId),
                  TextMessageStartEvent(messageId: 'a-$runId'),
                  TextMessageContentEvent(messageId: 'a-$runId', delta: 'Yes'),
                  TextMessageEndEvent(messageId: 'a-$runId'),
                  RunFinishedEvent(threadId: 'thread-1', runId: runId),
                ])
                  DecodedEvent(event, const {}),
            ],
            created: DateTime.utc(2026),
            finished: finished,
          );
      final earlierQuestion = UserMessage(id: 'q-earlier', content: 'Before?');
      final earlier = stored('run-0', [earlierQuestion], finished: true);
      runs.merge(RunStore('thread-1', records: [earlier]));
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
        sendFullHistory: () => true,
      );
      stubCreateRun();
      final first = StreamController<BaseEvent>();
      final sent = <SimpleRunAgentInput>[];
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((call) {
        sent.add(call.positionalArguments[1] as SimpleRunAgentInput);
        return _wrap(
          sent.length == 1
              ? first.stream
              : Stream.fromIterable(_resumeTextEvents(runId: _secondRunId)),
        );
      });

      final ended = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) async => _executedTools(),
      );
      final events = _toolCallEvents();
      events.take(events.length - 1).forEach(first.add);
      await pumpEventQueue();
      runs.merge(
        RunStore(
          'thread-1',
          records: [
            earlier,
            stored(_runId, const [], finished: false),
            stored(
              'run-elsewhere',
              [UserMessage(id: 'q-elsewhere', content: 'Elsewhere?')],
              finished: true,
            ),
          ],
        ),
      );
      first.add(events.last);
      unawaited(first.close());
      expect(await ended, isA<CompletedState>());

      final resumed = sent.last;
      expect(
        [for (final message in resumed.messages!) message.toJson()['content']],
        ['Before?', 'Yes', 'Weather?', isNull, '72°F, sunny'],
      );
      expect(resumed.state, {'sentTo': 'run-0'});
    });

    test('a resume sends the result after the text that followed its call',
        () async {
      // The result follows the text, as the events ordered them.
      expect(
        await resumedHistory(
          (tc) =>
              tc.copyWith(status: ToolCallStatus.completed, result: 'Sunny'),
        ),
        ['user', 'p:1', 't:0', 'call_0=Sunny'],
      );
    });

    test('a resume sends a failed call its error, so the model can respond',
        () async {
      expect(
        await resumedHistory(
          (tc) => tc.copyWith(status: ToolCallStatus.failed, result: 'Offline'),
        ),
        ['user', 'p:1', 't:0', 'call_0=Offline'],
      );
    });
  });

  group('a run that does not finish', () {
    // What streamed before the run ended: a search and its result.
    final searched = <BaseEvent>[
      RunStartedEvent(threadId: 'thread-1', runId: _runId),
      const TextMessageStartEvent(messageId: 'p'),
      const TextMessageEndEvent(messageId: 'p'),
      const ToolCallStartEvent(
        toolCallId: 'call_0',
        toolCallName: 'search',
        parentMessageId: 'p',
      ),
      const ToolCallArgsEvent(toolCallId: 'call_0', delta: '{}'),
      const ToolCallEndEvent(toolCallId: 'call_0'),
      ToolCallResultEvent(
        messageId: 'r',
        toolCallId: 'call_0',
        content: 'evidence',
      ),
    ];

    // The state snapshot the backend sends just before a run's terminal
    // event, recording the search.
    const finalState = StateSnapshotEvent(
      snapshot: {
        'rag': {
          'evidence': {
            'question': 1,
            'in_progress': true,
            'latest_evidence_epoch': 1,
          },
        },
      },
    );

    Future<(RunState, List<Message>)> endRun(
      void Function(StreamController<BaseEvent>) end,
    ) async {
      stubCreateRun();
      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);
      final done = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('What is an installation?')],
        toolExecutor: (pending) async => pending,
      );
      await Future<void>.delayed(Duration.zero);
      searched.forEach(controller.add);
      await Future<void>.delayed(Duration.zero);
      end(controller);
      final state = await done;
      await controller.close();
      final sent = (verify(
        () => agUiStreamClient.runAgent(
          any(),
          captureAny(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).captured.single as SimpleRunAgentInput)
          .messages!;
      return (state, sent);
    }

    List<Message> transcriptOf(RunState state) => switch (state) {
          CancelledState(:final conversation?) ||
          FailedState(:final conversation?) =>
            conversation.transcript.messages,
          _ => fail('expected a run that did not finish, got $state'),
        };

    // Without a terminal event, what a run streamed is not sent again.
    test('keeps only what it was sent when stopped', () async {
      final (state, sent) = await endRun((_) => orchestrator.cancelRun());

      expect(state, isA<CancelledState>());
      expect(
        transcriptOf(state).map((m) => m.toJson()),
        sent.map((m) => m.toJson()),
      );
    });

    test('keeps only what it was sent when its stream broke off', () async {
      final (state, sent) = await endRun(
        (c) => c.addError(const NetworkException(message: 'connection reset')),
      );

      expect(state, isA<FailedState>());
      expect(
        transcriptOf(state).map((m) => m.toJson()),
        sent.map((m) => m.toJson()),
      );
    });

    test('lacks its reply when a lost connection broke its stream', () async {
      await endRun(
        (c) => c.addError(const NetworkException(message: 'connection reset')),
      );

      expect(runs.lacksLatestRun, isTrue);
    });

    test('lacks nothing a reload can bring when its stream just ended',
        () async {
      await endRun((c) => unawaited(c.close()));

      expect(orchestrator.currentState, isA<FailedState>());
      expect(runs.lacksLatestRun, isFalse);
    });

    test('keeps only what it was sent when stopped after its state snapshot',
        () async {
      final (state, sent) = await endRun((c) {
        c.add(finalState);
        unawaited(
          Future<void>.delayed(Duration.zero)
              .then((_) => orchestrator.cancelRun()),
        );
      });

      expect(state, isA<CancelledState>());
      expect(
        transcriptOf(state).map((m) => m.id),
        sent.map((m) => m.id),
      );
    });

    // The backend sends the run's state snapshot before its error, so the
    // state records the search.
    test('keeps what it streamed when the backend ended it with an error',
        () async {
      final (state, sent) = await endRun(
        (c) => c
          ..add(finalState)
          ..add(const RunErrorEvent(message: 'provider failed')),
      );

      expect(state, isA<FailedState>());
      expect(
        transcriptOf(state).map((m) => m.id),
        [...sent.map((m) => m.id), 'p', 'r'],
      );
    });
  });
}
