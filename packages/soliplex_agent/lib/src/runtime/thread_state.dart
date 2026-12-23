import 'package:soliplex_client/soliplex_client.dart'
    show RunFoldObserver, RunStore, StateBus, ThreadHistory;

/// Per-thread state owned by `AgentRuntime` and keyed by `ThreadKey`. It
/// outlives the thread's sessions.
class ThreadState {
  /// Constructs the state of thread [threadId], with no runs.
  ///
  /// The [bus] is owned by the [ThreadState]; disposing the state
  /// disposes the bus.
  ThreadState(String threadId) : runs = RunStore(threadId);

  /// Per-thread reactive document. AG-UI events feed in via
  /// [StateBus.setAgentState] and [StateBus.update]; surfaces read
  /// via [StateBus.project].
  final StateBus bus = StateBus();

  /// The thread's runs, read from the backend and streamed here: what the
  /// thread shows, and what its next send carries.
  final RunStore runs;

  /// The thread's initial run while nothing has been sent on it, as far as the
  /// backend and [runs] say: from the newest [load], or from the thread's
  /// creation. A send takes it, so two sends do not share it, and gives it back
  /// when it fails with nothing sent on it.
  String? unusedInitialRunId;

  /// Merges [read], the thread's runs as the backend has them now, into [runs]
  /// and returns what they come to, with [observer] told each run. A run
  /// stopped here stays stopped until the backend has finished it.
  ThreadHistory load(RunStore read, {required RunFoldObserver? observer}) {
    runs.merge(read);
    final history = runs.read(observer: observer);
    if (history.aguiState.isNotEmpty) bus.setAgentState(history.aguiState);
    final unused = read.unusedInitialRunId;
    unusedInitialRunId = unused == null || wasSentOn(unused) ? null : unused;
    return history;
  }

  /// Whether [runs] holds something sent on run [runId]. A second send on it
  /// would replace the record of the first.
  bool wasSentOn(String runId) =>
      runs.records.any((run) => run.runId == runId && run.wasSent);

  /// Tear down. Disposes the underlying [bus]. Idempotent — the bus's
  /// own [StateBus.dispose] guards against double-dispose internally.
  void dispose() {
    bus.dispose();
  }
}
