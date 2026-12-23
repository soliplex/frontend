import 'dart:async';

import 'package:mocktail/mocktail.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_agent/src/orchestration/run_orchestrator.dart';
import 'package:test/test.dart';

import '../helpers/create_run_bodies.dart';

class _MockAgUiStreamClient extends Mock implements AgUiStreamClient {}

class _MockLogger extends Mock implements Logger {}

class _FakeInput extends Fake implements SimpleRunAgentInput {}

class _FakeCancelToken extends Fake implements CancelToken {}

const ThreadKey _key =
    (serverId: 'default', roomId: 'room-1', threadId: 'thread-1');

final _started = RunStartedEvent(threadId: 'thread-1', runId: 'run');
const _finished = RunFinishedEvent(threadId: 'thread-1', runId: 'run');
const _snapshot = StateSnapshotEvent(snapshot: <String, dynamic>{});

List<BaseEvent> _reply(String messageId) => [
      TextMessageStartEvent(messageId: messageId),
      TextMessageContentEvent(messageId: messageId, delta: 'Hello'),
      TextMessageEndEvent(messageId: messageId),
    ];

List<BaseEvent> _answers(String messageId) =>
    [_started, ..._reply(messageId), _finished];

/// A run that finishes waiting on a call of the client tool `weather` for each
/// of [callIds].
List<BaseEvent> _callsWeather(
  String messageId, {
  List<String> callIds = const ['call_0'],
}) =>
    [
      _started,
      TextMessageStartEvent(messageId: messageId),
      TextMessageEndEvent(messageId: messageId),
      for (final callId in callIds) ...[
        ToolCallStartEvent(
          toolCallId: callId,
          toolCallName: 'weather',
          parentMessageId: messageId,
        ),
        ToolCallEndEvent(toolCallId: callId),
      ],
      _finished,
    ];

Stream<DecodeOutcome> _streamed(List<BaseEvent> events) =>
    Stream.fromIterable([for (final e in events) DecodedEvent(e, const {})]);

/// A run the backend refuses.
Stream<DecodeOutcome> _refused() =>
    Stream.error(const ApiException(message: 'no', statusCode: 422));

Future<List<ToolCallInfo>> _executeTools(List<ToolCallInfo> pending) async => [
      for (final call in pending)
        call.copyWith(status: ToolCallStatus.completed, result: 'Sunny'),
    ];

final ToolRegistry _weatherRegistry = const ToolRegistry().register(
  ClientTool(
    definition: const Tool(name: 'weather', description: 'A test tool'),
    executor: (_, __) async => 'Sunny',
  ),
);

/// A user message by its text, a tool result by its call and content, and
/// anything else by its id, since the ids of the first two are minted by the
/// client.
String? _label(Message message) => switch (message) {
      UserMessage(:final content) => content,
      ToolMessage(:final toolCallId, :final content) =>
        '$toolCallId returned $content',
      _ => message.id,
    };

/// The parent a run was created with, and the messages it was sent.
String _request(Object? createRunBody, SimpleRunAgentInput input) {
  final parent = (createRunBody! as Map)['parent_run_id'] ?? 'no parent';
  return '$parent: ${input.messages!.map(_label).join(', ')}';
}

void main() {
  setUpAll(() {
    registerFallbackValue(_FakeInput());
    registerFallbackValue(_FakeCancelToken());
    registerFallbackValue(Uri());
  });

  late RunOrchestrator orchestrator;

  tearDown(() => orchestrator.dispose());

  group('a backend that stores runs is sent', () {
    late List<SimpleRunAgentInput> inputs;
    late List<Object?> createRunBodies;
    late List<Stream<DecodeOutcome>> streams;
    late bool sendFullHistory;

    setUp(() {
      final client = _MockAgUiStreamClient();
      final recording = providerRecordingCreateRunBodies(client);
      createRunBodies = recording.createRunBodies;
      inputs = [];
      streams = [];
      sendFullHistory = false;
      when(
        () => client.runAgent(
          any(),
          any(),
          cancelToken: any(named: 'cancelToken'),
          resumePolicy: any(named: 'resumePolicy'),
          onReconnectStatus: any(named: 'onReconnectStatus'),
        ),
      ).thenAnswer((invocation) {
        inputs.add(invocation.positionalArguments[1] as SimpleRunAgentInput);
        return streams.removeAt(0);
      });
      orchestrator = RunOrchestrator(
        llmProvider: recording.provider,
        toolRegistry: _weatherRegistry,
        logger: _MockLogger(),
        runs: RunStore(_key.threadId),
        sendFullHistory: () => sendFullHistory,
      );
    });

    /// A run that streams [events] and is then stopped by the user.
    Stream<DecodeOutcome> stoppedAfter(List<BaseEvent> events) async* {
      yield* _streamed(events);
      await Future<void>.delayed(Duration.zero);
      orchestrator.cancelRun();
    }

    /// A run that streams [events] and then loses its connection.
    Stream<DecodeOutcome> cutOffAfter(List<BaseEvent> events) async* {
      yield* _streamed(events);
      throw const NetworkException(message: 'connection reset');
    }

    /// Sends [text], its runs streaming [runs] in order.
    Future<void> send(String text, List<Stream<DecodeOutcome>> runs) async {
      streams.addAll(runs);
      await orchestrator.runToCompletion(
        key: _key,
        userMessage: [TextPart(text)],
        toolExecutor: _executeTools,
      );
    }

    Future<void> act(List<Stream<DecodeOutcome>> runs) async {
      streams.addAll(runs);
      await orchestrator.runToCompletion(
        key: _key,
        userMessage: const [],
        toolExecutor: _executeTools,
        a2uiUserAction: const {'name': 'submit'},
      );
    }

    /// Each run as [_request] describes it.
    List<String> requests() => [
          for (final (index, input) in inputs.indexed)
            _request(createRunBodies[index], input),
        ];

    test('the new message after a run that finished', () async {
      await send('One', [_streamed(_answers('a1'))]);
      await send('Two', [_streamed(_answers('a2'))]);
      await send('Three', [_streamed(_answers('a3'))]);

      expect(requests(), [
        'no parent: One',
        'run-1: Two',
        'run-2: Three',
      ]);
    });

    test('the tool results after a run that waited on a client tool', () async {
      await send('Weather?', [
        _streamed(_callsWeather('a1')),
        _streamed(_answers('a2')),
      ]);
      await send('Thanks', [_streamed(_answers('a3'))]);

      expect(requests(), [
        'no parent: Weather?',
        'run-1: call_0 returned Sunny',
        'run-2: Thanks',
      ]);
    });

    test('the new message after a run ended by RUN_ERROR', () async {
      await send('One', [
        _streamed([
          _started,
          ..._reply('a1'),
          const RunErrorEvent(message: ''),
        ]),
      ]);
      await send('Two', [_streamed(_answers('a2'))]);

      expect(requests().last, 'run-1: Two');
    });

    for (final (name, end) in [
      ('stopped', stoppedAfter),
      ('cut off', cutOffAfter),
    ]) {
      test('the message of a run $name before its snapshot, then the new one',
          () async {
        await send('One', [_streamed(_answers('a1'))]);
        await send('Two', [
          end([_started, ..._reply('a2')]),
        ]);
        await send('Three', [_streamed(_answers('a3'))]);

        expect(requests().last, 'run-1: Two, Three');
      });
    }

    test('no reply of a run stopped after its snapshot', () async {
      await send('One', [_streamed(_answers('a1'))]);
      await send('Two', [
        stoppedAfter([_started, ..._reply('a2'), _snapshot]),
      ]);
      await send('Three', [_streamed(_answers('a3'))]);

      expect(requests().last, 'run-1: Two, Three');
    });

    test('the message of a refused run, then the new one', () async {
      await send('One', [_streamed(_answers('a1'))]);
      await send('Two', [_refused()]);
      await send('Three', [_streamed(_answers('a3'))]);

      expect(requests().last, 'run-1: Two, Three');
    });

    for (final (name, resume) in [
      ('stopped', () => stoppedAfter([_started, ..._reply('a2')])),
      ('cut off', () => cutOffAfter([_started, ..._reply('a2')])),
      ('refused', _refused),
    ]) {
      test('the tool result of a resume that was $name, then the new message',
          () async {
        await send('Weather?', [_streamed(_callsWeather('a1')), resume()]);
        await send('Thanks', [_streamed(_answers('a3'))]);

        expect(requests().last, 'run-1: call_0 returned Sunny, Thanks');
      });
    }

    test('every message, naming no parent, when no run has ended', () async {
      await send('One', [
        stoppedAfter([_started]),
      ]);
      await send('Two', [_streamed(_answers('a2'))]);

      expect(requests().last, 'no parent: One, Two');
    });

    test('no message for an A2UI action, which its forwardedProps carry',
        () async {
      await send('One', [_streamed(_answers('a1'))]);
      await act([_streamed(_answers('a2'))]);
      await send('Two', [_streamed(_answers('a3'))]);

      expect(requests().sublist(1), [
        'run-1: ',
        'run-2: Two',
      ]);
      expect(inputs[1].forwardedProps, {
        'a2uiAction': {
          'userAction': {'name': 'submit'},
        },
      });
    });

    test("a stopped A2UI action's message, then the new one", () async {
      await send('One', [_streamed(_answers('a1'))]);
      await act([
        stoppedAfter([_started, ..._reply('a2')]),
      ]);
      await send('Two', [_streamed(_answers('a3'))]);

      expect(
        requests().last,
        'run-1: A2UI user action:\n{"name":"submit"}, Two',
      );
    });

    test('the results of two calls in one run under different ids', () async {
      await send('Weather?', [
        _streamed(_callsWeather('a1', callIds: ['call_0', 'call_1'])),
        _streamed(_answers('a2')),
      ]);

      expect(
        requests().last,
        'run-1: call_0 returned Sunny, call_1 returned Sunny',
      );
      expect({for (final m in inputs.last.messages!) m.id}, hasLength(2));
    });

    test('tool results under their own ids when a call id is reused', () async {
      await send('Weather?', [
        _streamed(_callsWeather('a1')),
        _streamed(_callsWeather('a2')),
        _streamed(_answers('a3')),
      ]);

      final results = [
        for (final input in inputs.skip(1))
          input.messages!.single as ToolMessage,
      ];
      expect([for (final r in results) r.toolCallId], ['call_0', 'call_0']);
      expect({for (final r in results) r.id}, hasLength(2));
    });

    group('and is asked for full history,', () {
      setUp(() => sendFullHistory = true);

      test('the whole transcript on every run, naming the same parent',
          () async {
        await send('Weather?', [
          _streamed(_callsWeather('a1')),
          _streamed(_answers('a2')),
        ]);
        await send('Thanks', [_streamed(_answers('a3'))]);

        expect(requests(), [
          'no parent: Weather?',
          'run-1: Weather?, a1, call_0 returned Sunny',
          'run-2: Weather?, a1, call_0 returned Sunny, a2, Thanks',
        ]);
      });

      test('what each turn asks for when it changes between turns', () async {
        sendFullHistory = false;
        await send('One', [_streamed(_answers('a1'))]);
        await send('Two', [_streamed(_answers('a2'))]);
        sendFullHistory = true;
        await send('Three', [_streamed(_answers('a3'))]);
        sendFullHistory = false;
        await send('Four', [_streamed(_answers('a4'))]);

        expect(requests(), [
          'no parent: One',
          'run-1: Two',
          'run-2: One, a1, Two, a2, Three',
          'run-3: Four',
        ]);
      });

      test('what each run asks for when it changes mid-turn', () async {
        Stream<DecodeOutcome> changesThenCallsWeather() async* {
          sendFullHistory = true;
          yield* _streamed(_callsWeather('a1'));
        }

        sendFullHistory = false;
        await send('Weather?', [
          changesThenCallsWeather(),
          _streamed(_answers('a2')),
        ]);

        expect(requests(), [
          'no parent: Weather?',
          'run-1: Weather?, a1, call_0 returned Sunny',
        ]);
      });

      test('the whole transcript by startRun and submitToolOutputs', () async {
        streams.addAll([
          _streamed(_answers('a1')),
          _streamed(_callsWeather('a2')),
          _streamed(_answers('a3')),
        ]);

        await orchestrator
            .startRun(key: _key, userMessage: [const TextPart('One')]);
        await Future<void>.delayed(Duration.zero);
        await orchestrator.startRun(
          key: _key,
          userMessage: [const TextPart('Weather?')],
        );
        await Future<void>.delayed(Duration.zero);
        final waiting = orchestrator.currentState as ToolYieldingState;
        await orchestrator
            .submitToolOutputs(await _executeTools(waiting.pendingToolCalls));
        await Future<void>.delayed(Duration.zero);

        expect(requests(), [
          'no parent: One',
          'run-1: One, a1, Weather?',
          'run-2: One, a1, Weather?, a2, call_0 returned Sunny',
        ]);
      });
    });
  });

  group('an in-process provider is sent the whole transcript', () {
    late List<int> messageCounts;

    setUp(() => messageCounts = []);

    Future<void> twoTurns(AgentLlmProvider provider) async {
      orchestrator = RunOrchestrator(
        llmProvider: provider,
        toolRegistry: const ToolRegistry(),
        logger: _MockLogger(),
        runs: RunStore(_key.threadId),
      );
      for (final text in ['One', 'Two']) {
        await orchestrator.runToCompletion(
          key: _key,
          userMessage: [TextPart(text)],
          toolExecutor: _executeTools,
        );
      }
    }

    test('by ChatFnLlmProvider', () async {
      await twoTurns(
        ChatFnLlmProvider(
          chatFn: (messages, {systemPrompt, maxTokens}) async {
            messageCounts.add(messages.length);
            return 'Hello';
          },
        ),
      );

      // The first question, its answer and the second question.
      expect(messageCounts, [1, 3]);
    });

    test('by StreamingLlmProvider', () async {
      await twoTurns(
        StreamingLlmProvider(
          chatFn: ({
            required messages,
            tools,
            systemPrompt,
            maxTokens,
            abortTrigger,
          }) async* {
            messageCounts.add(messages.length);
            yield const LlmTextDelta('Hello');
            yield const LlmDone();
          },
        ),
      );

      expect(messageCounts, [1, 3]);
    });
  });
}
