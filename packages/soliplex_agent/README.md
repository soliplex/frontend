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
keeps the thread's history, and the next `spawn` on that thread sends it
before the new prompt.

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

To continue a thread stored on the server, read its runs with
`SoliplexApi.getThreadRuns` and pass them to the thread's `ThreadState.load`
before spawning on that thread. `load` merges them with the runs this app
streamed and returns what they come to. A run stopped here stays stopped,
whatever the server has of it.

`load` returns a `ThreadHistory`, defined in `soliplex_client`. It contains:

- `transcript` -- the AG-UI messages a run sends as the thread's history,
  built from the thread's events
- `messages` -- prior `ChatMessage`s in chronological order, for display
- `aguiState` -- AG-UI state (e.g. citation history) to restore
- `messageStates` -- per-message metadata (sources/citations)
- `runs` -- the id of each run whose events are held, in run order
- `runOutcomes` -- how each run that ended ended, keyed by run id
- `runInProgress` -- the thread's newest run when the backend is still
  going on it, with the message that started it; null when there is none a
  client can follow. It is in none of the fields above.

A run still going on the backend (one another device sent, or this app sent
before it restarted) can be followed to its end with `runtime.follow`. The
session renders and ends as one `spawn` starts, without creating a run, and
once it ends the next `spawn` on the thread sends its turn.

Pass a `RunFoldObserver` to `load` to be told each step of each run, for
rebuilding its work (steps, tool calls, activities).

```dart
final read = await api.getThreadRuns('chat', threadId);
final key = (serverId: runtime.serverId, roomId: 'chat', threadId: threadId);
final history = runtime.ensureThreadState(key).load(read, observer: null);
if (history.runInProgress case final run?) {
  final session = await runtime.follow(
    roomId: 'chat',
    threadId: threadId,
    run: run,
  );
  await session.result;
}
```
