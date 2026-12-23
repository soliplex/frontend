# soliplex_agent

Pure Dart agent orchestration for Soliplex AI runtime.

## Quick Start

```bash
cd packages/soliplex_agent
dart pub get
dart test
dart format . --set-exit-if-changed
dart analyze --fatal-infos
```

## Architecture

### Runtime

- `AgentRuntime` -- top-level facade; spawns and manages `AgentSession` instances
- `AgentSession` -- single autonomous interaction; automates the tool-execution loop
- `AgentSessionState` -- enum representing the public lifecycle (spawning, running, completed, ...)

### Run (single-run state machine)

- `RunOrchestrator` -- drives one AG-UI run: starts the SSE stream, processes events, yields for tool calls
- `RunState` -- sealed hierarchy (Idle, Running, ToolYielding, Completed, Failed, Cancelled)
- `ErrorClassifier` -- maps low-level exceptions to `FailureReason`

### Models

- `AgentResult` -- sealed result (AgentSuccess, AgentFailure, AgentTimedOut)
- `FailureReason` -- categorised failure enum (network, timeout, cancelled, ...)
- `ThreadKey` -- typedef record `(serverId, roomId, threadId)` identifying a conversation

### Host

- `HostApi` -- abstract interface for platform callbacks (e.g. data-frame, chart)
- `PlatformConstraints` -- abstract interface describing platform limits
- `NativePlatformConstraints` / `WebPlatformConstraints` -- concrete implementations
- `FakeHostApi` -- test double

### Tools

- `ToolRegistryResolver` -- typedef for a factory function that returns a `ToolRegistry` per room

## Dependencies

- `soliplex_client` -- REST API, AG-UI client, domain models
- `soliplex_logging` -- structured logging
- `meta` -- annotations

## Example

```dart
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_client/soliplex_client.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

Future<void> main() async {
  // 1. Build dependencies
  final api = SoliplexApi(/* ... */);
  final agUiClient = AgUiClient(/* ... */);
  final logger = LogManager.instance.getLogger('example');

  // 2. Create runtime
  final runtime = AgentRuntime(
    connection: ServerConnection(
      serverId: 'default',
      api: api,
      agUiStreamClient: agUiClient,
    ),
    toolRegistryResolver: (_) async => const ToolRegistry(),
    platform: const NativePlatformConstraints(),
    logger: logger,
  );

  // 3. Spawn a session and await the result
  final session = await runtime.spawn(
    roomId: 'plain',
    prompt: [const TextPart('Hello!')],
  );

  final result = await session.result;
  switch (result) {
    case AgentSuccess(:final output):
      print('Success: $output');
    case AgentFailure(:final reason):
      print('Failed: $reason');
    case AgentTimedOut():
      print('Timed out');
  }

  await runtime.dispose();
}
```

### Multi-turn conversations

Spawn the next turn on the same thread. When a session ends, the runtime
keeps the thread's history, and the next `spawn` on that thread extends it.

```dart
// Turn 1
final s1 = await runtime.spawn(
  roomId: 'chat',
  prompt: [const TextPart('Hi!')],
);
final r1 = await s1.result;

// Turn 2 — carries forward turn 1 context
final s2 = await runtime.spawn(
  roomId: 'chat',
  prompt: [const TextPart('What did I just say?')],
  threadId: s1.threadKey.threadId,
);
final r2 = await s2.result;
```

Each run names as its parent the newest run in the conversation whose
`RUN_FINISHED` or `RUN_ERROR` arrived, and sends only the messages added since
that run ended. The backend fills in the rest from the history it stores, which
needs a backend with soliplex/soliplex#1622. An older backend answers without
the thread's context and reports no error. Two settings make a run send the
whole transcript instead:

- `AgentRuntime(sendFullHistory: ...)` -- a callback read for each run.
  If it returns true, the run sends the whole transcript.
- `AgentLlmProvider.storesRuns` -- a getter each provider declares. A provider
  returns false when its backend stores no runs, as the in-process
  `ChatFnLlmProvider` and `StreamingLlmProvider` do.

To continue a thread stored on the server, read its runs with
`SoliplexApi.getThreadRuns` and pass them to the thread's `ThreadState.load`
before spawning on that thread. `load` merges them with the runs this app
streamed and returns what they come to. A run stopped here stays stopped
until the server has finished it.

`load` returns a `ThreadHistory`, defined in `soliplex_client`. It contains:

- `transcript` -- the thread's history as AG-UI messages, built from the
  thread's events
- `messages` -- prior `ChatMessage`s in chronological order, for display
- `aguiState` -- AG-UI state (e.g. citation history) to restore
- `messageStates` -- per-message metadata (sources/citations)
- `runOutcomes` -- how each run that ended ended, keyed by run id
- `runInProgressId` -- the thread's newest run when the backend is still
  going on it; null otherwise. `messages` and `transcript` hold its question.
  Nothing it streamed is in any field.

A run still going on the backend (one another device sent, or this app sent
before it restarted) can be followed to its end with `runtime.follow`. The
session renders and ends as one `spawn` starts, without creating a run, and
once it ends the next `spawn` on the thread extends its history.

Pass a `RunFoldObserver` to `load` to be told each step of each run, for
rebuilding its work (steps, tool calls, activities).

```dart
final read = await api.getThreadRuns('chat', threadId);
final key = (serverId: runtime.serverId, roomId: 'chat', threadId: threadId);
final history = runtime.ensureThreadState(key).load(read, observer: null);
if (history.runInProgressId case final runId?) {
  final session = await runtime.follow(
    roomId: 'chat',
    threadId: threadId,
    runId: runId,
  );
  await session.result;
}
```
