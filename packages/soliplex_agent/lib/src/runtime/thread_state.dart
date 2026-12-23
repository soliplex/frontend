import 'package:meta/meta.dart';
import 'package:soliplex_client/soliplex_client.dart' show RunStore, StateBus;

/// Per-thread state owned by `AgentRuntime` and keyed by `ThreadKey`. It
/// outlives the thread's sessions.
@immutable
class ThreadState {
  /// Constructs the state of thread [threadId], with a fresh [bus] and no
  /// runs.
  ///
  /// The [bus] is owned by the [ThreadState]; disposing the state
  /// disposes the bus.
  ThreadState(String threadId, {StateBus? bus})
      : bus = bus ?? StateBus(),
        runs = RunStore(threadId);

  /// Per-thread reactive document. AG-UI events feed in via
  /// [StateBus.setAgentState] and [StateBus.update]; surfaces read
  /// via [StateBus.project].
  final StateBus bus;

  /// The thread's runs, read from the backend and streamed here: what the
  /// thread shows, and what its next send carries.
  final RunStore runs;

  /// Tear down. Disposes the underlying [bus]. Idempotent — the bus's
  /// own [StateBus.dispose] guards against double-dispose internally.
  void dispose() {
    bus.dispose();
  }
}
