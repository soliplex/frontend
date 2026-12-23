import 'dart:async';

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

/// Adapts a test event stream to the orchestrator's `DecodeOutcome`
/// contract. Hand-written events have no source JSON, so `rawJson` is
/// `const {}`.
Stream<DecodeOutcome> _wrap(Stream<BaseEvent> s) =>
    s.map<DecodeOutcome>((e) => DecodedEvent(e, const {}));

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

RunInfo _runInfo() =>
    RunInfo(id: _runId, threadId: _key.threadId, createdAt: DateTime(2026));

List<BaseEvent> _happyPathEvents() => [
      RunStartedEvent(threadId: 'thread-1', runId: _runId),
      const TextMessageStartEvent(messageId: 'msg-1'),
      const TextMessageContentEvent(messageId: 'msg-1', delta: 'Hello'),
      const TextMessageEndEvent(messageId: 'msg-1'),
      const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
    ];

List<BaseEvent> _toolCallEvents({String toolName = 'weather'}) => [
      RunStartedEvent(threadId: 'thread-1', runId: _runId),
      ToolCallStartEvent(toolCallId: 'tc-1', toolCallName: toolName),
      const ToolCallArgsEvent(toolCallId: 'tc-1', delta: '{"city":"NYC"}'),
      const ToolCallEndEvent(toolCallId: 'tc-1'),
      const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
    ];

List<BaseEvent> _resumeTextEvents() => [
      RunStartedEvent(threadId: 'thread-1', runId: _runId),
      const TextMessageStartEvent(messageId: 'msg-2'),
      const TextMessageContentEvent(messageId: 'msg-2', delta: 'Sunny'),
      const TextMessageEndEvent(messageId: 'msg-2'),
      const RunFinishedEvent(threadId: 'thread-1', runId: _runId),
    ];

ToolRegistry _registryWith({String toolName = 'weather'}) {
  return const ToolRegistry().register(
    ClientTool(
      definition: Tool(name: toolName, description: 'A test tool'),
      executor: (_, __) async => 'result',
    ),
  );
}

List<ToolCallInfo> _executedTools() => [
      const ToolCallInfo(
        id: 'tc-1',
        name: 'weather',
        arguments: '{"city":"NYC"}',
        status: ToolCallStatus.completed,
        result: '72°F, sunny',
      ),
    ];

Future<List<ToolCallInfo>> _defaultToolExecutor(
  List<ToolCallInfo> pending,
) async {
  return pending
      .map(
        (tc) => tc.copyWith(
          status: ToolCallStatus.completed,
          result: '72°F, sunny',
        ),
      )
      .toList();
}

void main() {
  setUpAll(() {
    registerFallbackValue(_FakeSimpleRunAgentInput());
    registerFallbackValue(_FakeCancelToken());
    registerFallbackValue(Uri());
  });

  late MockSoliplexApi api;
  late MockAgUiStreamClient agUiStreamClient;
  late MockLogger logger;
  late RunOrchestrator orchestrator;

  late RunStore runs;

  setUp(() {
    runs = RunStore(_key.threadId);
    api = MockSoliplexApi();
    agUiStreamClient = MockAgUiStreamClient();
    logger = MockLogger();
  });

  tearDown(() {
    orchestrator.dispose();
  });

  void stubCreateRun() {
    when(
      () => api.createRun(any(), any(), parentRunId: any(named: 'parentRunId')),
    ).thenAnswer((_) async => _runInfo());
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
    ).thenAnswer(
      (_) => stream.map<DecodeOutcome>((e) => DecodedEvent(e, const {})),
    );
  }

  group('runToCompletion', () {
    test('happy path: SSE → CompletedState', () async {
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

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Hi')],
        toolExecutor: _defaultToolExecutor,
      );

      expect(result, isA<CompletedState>());
      final completed = result as CompletedState;
      expect(completed.threadKey, equals(_key));
      expect(completed.runId, equals(_runId));
    });

    test('stream error after RunFinished does not change result', () async {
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

      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);

      final resultFuture = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Hi')],
        toolExecutor: _defaultToolExecutor,
      );

      controller
        ..add(RunStartedEvent(threadId: 'thread-1', runId: _runId))
        ..add(const TextMessageStartEvent(messageId: 'msg-1'))
        ..add(const TextMessageContentEvent(messageId: 'msg-1', delta: 'Done'))
        ..add(const TextMessageEndEvent(messageId: 'msg-1'))
        ..add(const RunFinishedEvent(threadId: 'thread-1', runId: _runId))
        // TCP close error arrives after terminal event.
        ..addError(const NetworkException(message: 'Connection closed'));
      await controller.close();

      final result = await resultFuture;
      expect(result, isA<CompletedState>());
    });

    test('tool yield: SSE → ToolYielding → resume → Completed', () async {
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
        return callCount == 1
            ? _wrap(Stream.fromIterable(_toolCallEvents()))
            : _wrap(Stream.fromIterable(_resumeTextEvents()));
      });

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: _defaultToolExecutor,
      );

      expect(result, isA<CompletedState>());
    });

    test('multiple tool cycles (depth 3)', () async {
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
        // First 3 calls yield tools, 4th completes with text.
        if (callCount <= 3) {
          return _wrap(Stream.fromIterable(_toolCallEvents()));
        }
        return _wrap(Stream.fromIterable(_resumeTextEvents()));
      });

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: _defaultToolExecutor,
      );

      expect(result, isA<CompletedState>());
      expect(callCount, equals(4));
    });

    test('each resumed run names the run before it as its parent', () async {
      final (:provider, :createRunBodies) =
          providerRecordingCreateRunBodies(agUiStreamClient);
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: provider,
        toolRegistry: _registryWith(),
        logger: logger,
      );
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
        // Two runs yield to the tool, the third answers.
        return callCount <= 2
            ? _wrap(Stream.fromIterable(_toolCallEvents()))
            : _wrap(Stream.fromIterable(_resumeTextEvents()));
      });

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: _defaultToolExecutor,
      );

      expect(result, isA<CompletedState>());
      expect(createRunBodies, [
        <String, dynamic>{},
        {'parent_run_id': 'run-1'},
        {'parent_run_id': 'run-2'},
      ]);
    });

    test('tool depth exceeded → FailedState', () async {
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
      // Always yield tools — will hit depth limit.
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((_) => _wrap(Stream.fromIterable(_toolCallEvents())));

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: _defaultToolExecutor,
      );

      expect(result, isA<FailedState>());
      final failed = result as FailedState;
      expect(failed.reason, equals(FailureReason.toolExecutionFailed));
      expect(failed.error, contains('depth limit'));
    });

    test('cancel during SSE → CancelledState', () async {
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
      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);

      final future = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Hi')],
        toolExecutor: _defaultToolExecutor,
      );

      // Emit RunStarted so we're in RunningState.
      controller.add(
        RunStartedEvent(threadId: 'thread-1', runId: _runId),
      );
      await Future<void>.delayed(Duration.zero);

      // Cancel while SSE stream is active.
      orchestrator.cancelRun();

      final result = await future;
      expect(result, isA<CancelledState>());

      await controller.close();
    });

    test('cancel during tool execution → CancelledState', () async {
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

      final toolCompleter = Completer<List<ToolCallInfo>>();

      final future = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) => toolCompleter.future,
      );

      // Wait for the tool executor to be called.
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // Cancel while tool is executing.
      orchestrator.cancelRun();

      // Complete the tool executor — should be ignored.
      toolCompleter.complete(_executedTools());

      final result = await future;
      expect(result, isA<CancelledState>());
    });

    test('dispose during tool execution → CancelledState', () async {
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

      final toolCompleter = Completer<List<ToolCallInfo>>();

      final future = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) => toolCompleter.future,
      );

      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // Dispose while tool is executing.
      orchestrator.dispose();

      // Complete the tool executor after dispose.
      toolCompleter.complete(_executedTools());

      final result = await future;
      expect(result, isA<CancelledState>());
    });

    test('tool executor throws → FailedState', () async {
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

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (_) async => throw Exception('tool crash'),
      );

      expect(result, isA<FailedState>());
      final failed = result as FailedState;
      expect(failed.reason, equals(FailureReason.toolExecutionFailed));
      expect(failed.error, contains('tool crash'));
    });

    test('resume API throws → FailedState (R4)', () async {
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
      );
      var callCount = 0;
      when(
        () => api.createRun(
          any(),
          any(),
          parentRunId: any(named: 'parentRunId'),
        ),
      ).thenAnswer((_) async {
        callCount++;
        if (callCount > 1) throw Exception('resume API error');
        return _runInfo();
      });
      stubRunAgent(stream: Stream.fromIterable(_toolCallEvents()));

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: _defaultToolExecutor,
      );

      expect(result, isA<FailedState>());
      final failed = result as FailedState;
      expect(failed.error, contains('resume API error'));
    });
  });

  group('runToCompletion mutual exclusion (R3)', () {
    test('startRun throws during active runToCompletion', () async {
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
      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);

      final future = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Hi')],
        toolExecutor: _defaultToolExecutor,
      );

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
            contains('runToCompletion'),
          ),
        ),
      );

      // Clean up.
      orchestrator.cancelRun();
      await future;
      await controller.close();
    });

    test('submitToolOutputs throws during active runToCompletion', () async {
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
      final controller = StreamController<BaseEvent>();
      stubRunAgent(stream: controller.stream);

      final future = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Hi')],
        toolExecutor: _defaultToolExecutor,
      );

      controller.add(
        RunStartedEvent(threadId: 'thread-1', runId: _runId),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        () => orchestrator.submitToolOutputs(_executedTools()),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('runToCompletion'),
          ),
        ),
      );

      orchestrator.cancelRun();
      await future;
      await controller.close();
    });
  });

  group('runToCompletion epoch guard', () {
    test('stale onDone from old subscription ignored', () async {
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

      // First stream: yields tools, then closes.
      // Second stream: happy path text.
      var callCount = 0;
      final firstController = StreamController<BaseEvent>();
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
        if (callCount == 1) return _wrap(firstController.stream);
        return _wrap(Stream.fromIterable(_resumeTextEvents()));
      });

      final future = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: _defaultToolExecutor,
      );

      // Emit tool call events on first stream.
      _toolCallEvents().forEach(firstController.add);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // The tool executor runs and resume subscribes to second stream.
      // Now close the first stream (stale onDone).
      await firstController.close();
      await Future<void>.delayed(Duration.zero);

      final result = await future;
      // Should complete successfully — stale onDone was ignored.
      expect(result, isA<CompletedState>());
    });
  });

  group('runToCompletion completer resolution (R1)', () {
    test('completer resolves for CompletedState', () async {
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

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Hi')],
        toolExecutor: _defaultToolExecutor,
      );

      expect(result, isA<CompletedState>());
    });

    test('completer resolves for FailedState', () async {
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
      stubRunAgent(
        stream: Stream<BaseEvent>.fromIterable([
          RunStartedEvent(threadId: 'thread-1', runId: _runId),
          const RunErrorEvent(message: 'backend error'),
        ]),
      );

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Hi')],
        toolExecutor: _defaultToolExecutor,
      );

      expect(result, isA<FailedState>());
    });

    test('completer resolves for CancelledState', () async {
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
      stubRunAgent(stream: Stream.error(const CancellationError('cancelled')));

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Hi')],
        toolExecutor: _defaultToolExecutor,
      );

      expect(result, isA<CancelledState>());
    });

    test('completer resolves for ToolYieldingState (loop continues)', () async {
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
        return callCount == 1
            ? _wrap(Stream.fromIterable(_toolCallEvents()))
            : _wrap(Stream.fromIterable(_resumeTextEvents()));
      });

      // Verify the intermediate ToolYieldingState was emitted.
      final states = <RunState>[];
      orchestrator.stateChanges.listen(states.add);

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: _defaultToolExecutor,
      );

      expect(result, isA<CompletedState>());
      expect(states.whereType<ToolYieldingState>(), hasLength(1));
    });
  });

  group('runToCompletion cancellation', () {
    test('cancelRun cancels the token handed to the provider', () async {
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

      final controller = StreamController<BaseEvent>();
      addTearDown(controller.close);
      CancelToken? sentToProvider;
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((invocation) {
        sentToProvider =
            invocation.namedArguments[#cancelToken] as CancelToken?;
        return controller.stream
            .map<DecodeOutcome>((e) => DecodedEvent(e, const {}));
      });

      final run = orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: _defaultToolExecutor,
      );
      controller.add(RunStartedEvent(threadId: 'thread-1', runId: _runId));
      await Future<void>.delayed(Duration.zero);
      expect(orchestrator.currentState, isA<RunningState>());
      expect(sentToProvider, isNotNull);
      expect(sentToProvider!.isCancelled, isFalse);

      orchestrator.cancelRun();

      // The transport learns of the cancel through this token; without it
      // the socket is only torn down by the subscription cancel.
      expect(sentToProvider!.isCancelled, isTrue);
      expect(await run, isA<CancelledState>());
    });
  });

  group('runToCompletion forwardedProps', () {
    const lowBandwidth = {'agui_sse_delivery': 'low_bandwidth'};
    const serverDefault = <String, dynamic>{};

    late Map<String, dynamic> resolved;
    late List<Object?> sent;

    setUp(() {
      resolved = lowBandwidth;
      sent = [];
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
        forwardedProps: () => resolved,
      );
      stubCreateRun();
    });

    /// Answers the runs in order with [streams], recording what each sent.
    void stubRuns(List<List<BaseEvent>> streams) {
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((invocation) {
        final input = invocation.positionalArguments[1] as SimpleRunAgentInput;
        sent.add(input.toJson()['forwardedProps']);
        return _wrap(Stream.fromIterable(streams[sent.length - 1]));
      });
    }

    test("a resumed run carries the turn's forwardedProps", () async {
      stubRuns([_toolCallEvents(), _resumeTextEvents()]);

      final result = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Weather?')],
        toolExecutor: (pending) {
          resolved = serverDefault;
          return _defaultToolExecutor(pending);
        },
      );

      expect(result, isA<CompletedState>());
      expect(sent, [lowBandwidth, lowBandwidth]);
    });

    test('a throwing resolver fails the turn', () async {
      orchestrator.dispose();
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
        forwardedProps: () => throw StateError('resolver failed'),
      );

      final failed = await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Hi')],
        toolExecutor: _defaultToolExecutor,
      );

      expect(failed, isA<FailedState>());
      expect(sent, isEmpty);
    });

    test('the next turn reads the resolver again', () async {
      stubRuns([_happyPathEvents(), _happyPathEvents()]);

      await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Hi')],
        toolExecutor: _defaultToolExecutor,
      );
      resolved = serverDefault;
      await orchestrator.runToCompletion(
        key: _key,
        userMessage: [const TextPart('Again')],
        toolExecutor: _defaultToolExecutor,
      );

      expect(sent, [lowBandwidth, serverDefault]);
    });
  });

  group('runToCompletion an A2UI action', () {
    const lowBandwidth = {'agui_sse_delivery': 'low_bandwidth'};
    const userAction = <String, dynamic>{
      'name': 'submit_name',
      'surfaceId': 'surface_call_1',
      'context': {'name': 'Ada'},
    };

    late List<SimpleRunAgentInput> sent;

    setUp(() {
      sent = [];
      orchestrator = RunOrchestrator(
        runs: runs,
        llmProvider: AgUiLlmProvider(
          api: api,
          agUiStreamClient: agUiStreamClient,
        ),
        toolRegistry: _registryWith(),
        logger: logger,
        forwardedProps: () => lowBandwidth,
      );
      stubCreateRun();
    });

    void stubRuns(List<List<BaseEvent>> streams) {
      when(
        () => agUiStreamClient.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((invocation) {
        sent.add(invocation.positionalArguments[1] as SimpleRunAgentInput);
        return _wrap(Stream.fromIterable(streams[sent.length - 1]));
      });
    }

    Future<RunState> act() => orchestrator.runToCompletion(
          key: _key,
          userMessage: const [],
          toolExecutor: _defaultToolExecutor,
          a2uiUserAction: userAction,
        );

    test("the run carries the action beside the turn's forwardedProps",
        () async {
      stubRuns([_happyPathEvents()]);

      await act();

      expect(sent.single.forwardedProps, {
        ...lowBandwidth,
        'a2uiAction': {'userAction': userAction},
      });
      // The backend appends the action message to this run's input itself.
      expect(sent.single.messages, isEmpty);
    });

    test('the action message, as the backend stores it, opens the turn',
        () async {
      stubRuns([_happyPathEvents()]);

      final result = await act() as CompletedState;

      final expected = a2uiActionMessage(
        runId: _runId,
        userAction: userAction,
      );
      final shown = result.conversation.messages.first as TextMessage;
      expect(shown.id, expected.id);
      expect(shown.name, expected.name);
      expect(isA2uiActionMessage(shown), isTrue);
      expect(a2uiUserActionOf(shown), userAction);
      final wire = result.conversation.transcript.messages.first as UserMessage;
      expect(wire.id, expected.id);
      expect(wire.name, expected.name);
    });

    test('a run resuming the turn carries neither the action nor its message',
        () async {
      stubRuns([_toolCallEvents(), _resumeTextEvents()]);

      final result = await act();

      expect(sent, hasLength(2));
      expect(sent.last.forwardedProps, lowBandwidth);
      expect(sent.last.messages!.single, isA<ToolMessage>());
      final transcript =
          (result as CompletedState).conversation.transcript.messages;
      expect(
        transcript.whereType<UserMessage>().single.id,
        a2uiActionMessage(runId: _runId, userAction: userAction).id,
      );
    });
  });
}
