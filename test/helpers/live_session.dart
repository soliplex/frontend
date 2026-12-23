import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
// ignore: implementation_imports
import 'package:soliplex_agent/src/orchestration/run_orchestrator.dart';
import 'package:soliplex_client/soliplex_client.dart'
    show AgUiStreamClient, HttpTransport, SoliplexApi, UrlBuilder;

import 'package:soliplex_frontend/src/modules/room/execution_tracker_extension.dart';

import 'fakes.dart' show FakeSoliplexApi;
import 'test_logger.dart';

/// Real sessions over scripted AG-UI streams, and real history replayed from
/// stored events: the two paths a thread's contents arrive by, with nothing
/// mocked between the events and what the room reads.

class _MockApi extends Mock implements SoliplexApi {}

class _MockStreamClient extends Mock implements AgUiStreamClient {}

class _MockRuntime extends Mock implements AgentRuntime {}

class _MockHttpTransport extends Mock implements HttpTransport {}

class _FakeInput extends Fake implements SimpleRunAgentInput {}

class _FakeCancelToken extends Fake implements CancelToken {}

/// Call from `setUpAll` in any test that uses [startLiveSession] or
/// [storedHistory].
void registerLiveSessionFallbacks() {
  registerFallbackValue(_FakeInput());
  registerFallbackValue(_FakeCancelToken());
  registerFallbackValue(const (serverId: 'f', roomId: 'f', threadId: 'f'));
  registerFallbackValue(Uri.parse('https://example.com'));
  registerFallbackValue(CancelToken());
}

/// A session running [runId], fed by [events], with its band registry
/// attached as the room attaches one, unless `startLiveSession` was given a
/// `foldObserver`, which observes in its place. `sent` collects the input each
/// of its runs was sent, in order, and `parents` the parent each was created
/// with.
typedef LiveSession = ({
  AgentSession session,
  RunOrchestrator orchestrator,
  ExecutionTrackerExtension trackers,
  StreamController<Map<String, dynamic>> events,
  List<SimpleRunAgentInput> sent,
  List<String?> parents,
});

/// [event] as the stream client delivers it: sent as JSON text, decoded by
/// [decodeMapSafely], the boundary replay crosses too.
DecodeOutcome overTheWire(Map<String, dynamic> event) =>
    decodeMapSafely(jsonDecode(jsonEncode(event)) as Map<String, dynamic>);

/// Starts a session on [key] whose backend answers with [runId] and then
/// streams whatever is added to `events`, each event the JSON the backend
/// sends. Yield once before adding any.
///
/// [thread] is the state the runtime holds of the thread, whose runs a real
/// send builds its conversation on. [toolRegistry] holds the client tools the
/// session runs itself; each run that resumes after them is answered by the
/// next of [laterRuns]. [foldObserver], when given, observes the session's run
/// fold in place of its band registry, which then builds no band.
LiveSession startLiveSession({
  required ThreadKey key,
  required String runId,
  String prompt = 'Q',
  ThreadState? thread,
  ToolRegistry toolRegistry = const ToolRegistry(),
  List<({String runId, List<Map<String, dynamic>> events})> laterRuns =
      const [],
  RunFoldObserver? foldObserver,
}) {
  final api = _MockApi();
  final streamClient = _MockStreamClient();
  final events = StreamController<Map<String, dynamic>>();
  final runIds = [runId, for (final run in laterRuns) run.runId];
  final parents = <String?>[];
  when(() =>
          api.createRun(any(), any(), parentRunId: any(named: 'parentRunId')))
      .thenAnswer((invocation) async {
    parents.add(invocation.namedArguments[#parentRunId] as String?);
    return RunInfo(
      id: runIds.removeAt(0),
      threadId: key.threadId,
      createdAt: DateTime.utc(2026),
    );
  });
  final streams = [
    events.stream,
    for (final run in laterRuns) Stream.fromIterable(run.events),
  ];
  final sent = <SimpleRunAgentInput>[];
  when(
    () => streamClient.runAgent(
      any(),
      any(),
      cancelToken: any(named: 'cancelToken'),
      resumePolicy: any(named: 'resumePolicy'),
      onReconnectStatus: any(named: 'onReconnectStatus'),
    ),
  ).thenAnswer((invocation) {
    sent.add(invocation.positionalArguments[1] as SimpleRunAgentInput);
    return streams.removeAt(0).map(overTheWire);
  });

  final threadState = thread ?? ThreadState(key.threadId);
  final orchestrator = RunOrchestrator(
    runs: threadState.runs,
    llmProvider: AgUiLlmProvider(api: api, agUiStreamClient: streamClient),
    toolRegistry: toolRegistry,
    logger: testLogger('orchestrator'),
    // Each run then sends what the backend stores for it, parent's messages
    // included, so a replay can be fed the inputs as sent.
    sendFullHistory: () => true,
  );
  final trackers = ExecutionTrackerExtension(logger: testLogger('ext'));
  final runtime = _MockRuntime();
  when(() => runtime.ensureThreadState(any())).thenReturn(threadState);
  // Built directly rather than through `AgentRuntime.spawn`: every mock
  // between the events and the room's inputs is fidelity these tests exist to
  // avoid spending.
  // ignore: invalid_use_of_internal_member
  final session = AgentSession(
    threadKey: key,
    ephemeral: false,
    depth: 0,
    runtime: runtime,
    orchestrator: orchestrator,
    toolRegistry: toolRegistry,
    coordinator: SessionCoordinator(
      [if (foldObserver == null) trackers else _FoldObserving(foldObserver)],
      logger: testLogger('coord'),
    ),
    logger: testLogger('session'),
  );
  unawaited(
    session.start(userMessage: [TextPart(prompt)]),
  );
  return (
    session: session,
    orchestrator: orchestrator,
    trackers: trackers,
    events: events,
    sent: sent,
    parents: parents,
  );
}

/// Observes a session's run fold with [observer] from attach to dispose.
class _FoldObserving extends SessionExtension {
  _FoldObserving(this.observer);

  final RunFoldObserver observer;
  void Function()? _stop;

  @override
  Future<void> onAttach(AgentSession session) async =>
      _stop = session.observeRunFold(observer);

  @override
  List<ClientTool> get tools => const [];

  @override
  void onDispose() => _stop?.call();
}

/// A run as the backend stores it: its id, the turn's user message — stored
/// as run input under an id the live echo never sees — and its events.
typedef StoredRun = ({
  String runId,
  String userMessageId,
  String prompt,
  List<BaseEvent> events,
});

/// The history the backend serves for [runs], every one of them finished and
/// each created with the one before as its parent, decoded by the real client,
/// which tells [observer] each step of its replay. [onServed] is told each run
/// as the backend serves it.
Future<ThreadHistory> storedHistory(
  List<StoredRun> runs, {
  RunFoldObserver? observer,
  void Function(StoredRunJson run)? onServed,
}) async {
  final read = await storedRuns(runs, onServed: onServed);
  return read.read(observer: observer);
}

/// [runs] as [storedHistory] serves them, read by the real client and not yet
/// folded.
Future<RunStore> storedRuns(
  List<StoredRun> runs, {
  void Function(StoredRunJson run)? onServed,
}) =>
    storedRunsFromJson(onServed: onServed, [
      for (final (index, run) in runs.indexed)
        (
          runId: run.runId,
          parentRunId: index == 0 ? null : runs[index - 1].runId,
          runInput: {
            'messages': [
              {'role': 'user', 'id': run.userMessageId, 'content': run.prompt},
            ],
          },
          events: [for (final event in run.events) event.toJson()],
        ),
    ]);

/// A run as the backend stores it, in JSON: its id, the run it was created
/// with as its parent, its input, and its events, which may include one the
/// client cannot decode.
typedef StoredRunJson = ({
  String runId,
  String? parentRunId,
  Map<String, dynamic> runInput,
  List<Map<String, dynamic>> events,
});

/// The runs as the backend stores them once each is sent its `runInput`: a run
/// sent none of its parent's messages is stored with all of them in front.
List<StoredRunJson> _withParentMessages(List<StoredRunJson> runs) {
  final stored = <String, StoredRunJson>{};
  for (final run in runs) {
    final before = switch (stored[run.parentRunId]) {
      final parent? => _messagesAfter(parent),
      null => const <Map<String, dynamic>>[],
    };
    final sent = _messagesSentTo(run);
    final idsBefore = {for (final message in before) message['id']};
    final sentHistory =
        sent.any((message) => idsBefore.contains(message['id']));
    stored[run.runId] = sentHistory
        ? run
        : (
            runId: run.runId,
            parentRunId: run.parentRunId,
            runInput: {
              ...run.runInput,
              'messages': [...before, ...sent],
            },
            events: run.events,
          );
  }
  return [...stored.values];
}

List<Map<String, dynamic>> _messagesSentTo(StoredRunJson run) =>
    (run.runInput['messages'] as List<dynamic>).cast<Map<String, dynamic>>();

/// The messages of [run]'s input, then those the backend rebuilds from its
/// text, tool call and activity snapshot events. As there, a tool call that
/// names no parent message is left out. Other events add nothing.
List<Map<String, dynamic>> _messagesAfter(StoredRunJson run) {
  final messages = <Object?, Map<String, dynamic>>{
    for (final message in _messagesSentTo(run)) message['id']: {...message},
  };
  final arguments = <Object?, StringBuffer>{};
  final calls = <Object?, Map<String, dynamic>>{};
  for (final event in run.events) {
    final messageId = event['messageId'];
    final toolCallId = event['toolCallId'];
    switch (event['type']) {
      case 'TEXT_MESSAGE_START':
        messages[messageId] = {
          'role': 'assistant',
          'id': messageId,
          'content': '',
        };
      case 'TEXT_MESSAGE_CONTENT':
        final message = messages[messageId]!;
        message['content'] = '${message['content']}${event['delta']}';
      case 'TOOL_CALL_START':
        arguments[toolCallId] = StringBuffer();
        calls[toolCallId] = event;
        if (event['parentMessageId'] case final parentId?) {
          messages[parentId] ??= {'role': 'assistant', 'id': parentId};
        }
      case 'TOOL_CALL_ARGS':
        arguments[toolCallId]!.write(event['delta']);
      case 'TOOL_CALL_END':
        final call = calls[toolCallId]!;
        final message = messages[call['parentMessageId']];
        if (message == null) continue;
        message['toolCalls'] = [
          ...?message['toolCalls'] as List<dynamic>?,
          {
            'id': toolCallId,
            'type': 'function',
            'function': {
              'name': call['toolCallName'],
              'arguments': '${arguments[toolCallId]}',
            },
          },
        ];
      case 'TOOL_CALL_RESULT':
        messages[messageId] = {
          'role': 'tool',
          'id': messageId,
          'toolCallId': toolCallId,
          'content': event['content'],
        };
      case 'ACTIVITY_SNAPSHOT':
        messages[messageId] = {
          'role': 'activity',
          'id': messageId,
          'activityType': event['activityType'],
          'content': event['content'],
        };
    }
  }
  return [...messages.values];
}

/// The history the backend serves for [runs], every one of them finished and
/// each created a minute after the one before, decoded by the real client,
/// which tells [observer] each step of its replay. [onServed] is told each run
/// as the backend serves it.
Future<ThreadHistory> storedHistoryFromJson(
  List<StoredRunJson> runs, {
  RunFoldObserver? observer,
  void Function(StoredRunJson run)? onServed,
}) async {
  final read = await storedRunsFromJson(runs, onServed: onServed);
  return read.read(observer: observer);
}

/// [runs] as [storedHistoryFromJson] serves them, read by the real client and
/// not yet folded.
Future<RunStore> storedRunsFromJson(
  List<StoredRunJson> runs, {
  void Function(StoredRunJson run)? onServed,
}) async {
  final transport = _MockHttpTransport();
  final api = SoliplexApi(
    transport: transport,
    urlBuilder: UrlBuilder('https://api.example.com/api/v1'),
  );
  addTearDown(api.close);
  when(() => transport.close()).thenReturn(null);

  // Sent as JSON text, as the transport receives it, so a value the wire
  // cannot carry (a typed list, say) does not reach replay.
  void stub(String path, Map<String, dynamic> body) {
    final wire = jsonDecode(jsonEncode(body)) as Map<String, dynamic>;
    when(
      () => transport.request<Map<String, dynamic>>(
        'GET',
        Uri.parse('https://api.example.com/api/v1$path'),
        cancelToken: any(named: 'cancelToken'),
        fromJson: any(named: 'fromJson'),
        body: any(named: 'body'),
        headers: any(named: 'headers'),
        timeout: any(named: 'timeout'),
      ),
    ).thenAnswer((_) async => wire);
  }

  final served = _withParentMessages(runs);
  stub('/rooms/r/agui/t', {
    'room_id': 'r',
    'thread_id': 't',
    'runs': {
      for (final (index, run) in served.indexed)
        run.runId: {
          'run_id': run.runId,
          'created': DateTime.utc(2026, 1, 7, 1, index).toIso8601String(),
          'finished': DateTime.utc(2026, 1, 7, 1, index, 30).toIso8601String(),
          if (run.parentRunId case final parent?) 'parent_run_id': parent,
          'run_input': run.runInput,
        },
    },
  });
  for (final run in served) {
    stub('/rooms/r/agui/t/${run.runId}', {
      'run_id': run.runId,
      'run_input': run.runInput,
      'events': run.events,
    });
    onServed?.call(run);
  }

  return api.getThreadRuns('r', 't');
}

/// A backend whose thread is [stored], served through the real client on every
/// request. Until [stored] is set it serves what [FakeSoliplexApi] does.
class StoredHistoryApi extends FakeSoliplexApi {
  List<StoredRun>? stored;

  @override
  Future<RunStore> getThreadRuns(
    String roomId,
    String threadId, {
    CancelToken? cancelToken,
  }) async {
    final runs = stored;
    if (nextThreadHistoryError != null || runs == null) {
      return super.getThreadRuns(roomId, threadId, cancelToken: cancelToken);
    }
    return storedRuns(runs);
  }
}
