import 'package:meta/meta.dart';
import 'package:soliplex_agent/src/models/thread_key.dart';
import 'package:soliplex_client/soliplex_client.dart';

/// Handle for an active LLM run.
///
/// Returned by [AgentLlmProvider.startRun] and
/// [AgentLlmProvider.followRun]. The [events] stream yields
/// [DecodeOutcome]s — `DecodedEvent` for structurally-valid AG-UI events,
/// `RetiredEvent` for a retired `THINKING_*` type, and `DecodeFailed` for
/// payloads the live decoder couldn't parse. Backends that synthesize events
/// in-process emit only `DecodedEvent`s; the AG-UI backend can emit any of
/// them as it parses the SSE stream.
@immutable
class LlmRunHandle {
  /// Creates an [LlmRunHandle].
  const LlmRunHandle({required this.runId, required this.events});

  /// Unique identifier for this run.
  final String runId;

  /// Stream of decode outcomes for the run.
  ///
  /// `DecodedEvent` arrivals terminate with `RunFinishedEvent` on success
  /// or `RunErrorEvent` on failure. The stream may also end without a
  /// terminal event (network loss), which `RunOrchestrator` handles as a
  /// failure. `DecodeFailed` arrivals surface as drop tiles in the
  /// conversation, and `RetiredEvent` arrivals are skipped; either way the
  /// run continues processing subsequent events.
  final Stream<DecodeOutcome> events;
}

/// Contract for backends that can drive agent runs.
///
/// Two construction paths:
/// - **AG-UI backend:** `AgUiLlmProvider` wraps `SoliplexApi` +
///   `AgUiStreamClient` for SSE-driven runs.
/// - **Direct SDK:** providers wrapping `soliplex_completions`
///   synthesize AG-UI events from LLM responses in-process.
///
/// `RunOrchestrator` depends only on this interface, decoupling it from
/// any specific backend.
abstract interface class AgentLlmProvider {
  /// Whether the backend stores the runs it is sent and fills in the history
  /// of the parent a run names. When true, a run's input may hold only the
  /// messages added since its parent ended; when false, it always holds the
  /// whole conversation, since nothing else has it.
  bool get storesRuns;

  /// Start a run and return the event stream: on [existingRunId] when
  /// given, a run the backend created that nothing is known to have been
  /// sent on. The handle's `runId` is [existingRunId] exactly when the send
  /// went on that run; it differs only when the provider found that run
  /// started and sent on a run it created instead.
  ///
  /// The provider handles run creation internally. The returned
  /// `LlmRunHandle.events` stream yields `DecodeOutcome`s that
  /// `RunOrchestrator` projects into conversation state.
  ///
  /// [onReconnectStatus] receives SSE reconnect lifecycle updates from
  /// the AG-UI backend (the only provider that can drop and resume
  /// mid-run). Other providers ignore the callback. Optional — null
  /// means no reconnect surfacing.
  ///
  /// [parentRunId] names the run whose conversation [input] extends, for a
  /// backend that [storesRuns] to build the history from; null names none, and
  /// [input] then holds the whole conversation.
  /// It is ignored with [existingRunId], unless the provider finds that run
  /// already started and creates one in its place, and by providers that run
  /// in-process, which record no runs.
  Future<LlmRunHandle> startRun({
    required ThreadKey key,
    required SimpleRunAgentInput input,
    String? existingRunId,
    String? parentRunId,
    CancelToken? cancelToken,
    void Function(ReconnectStatus)? onReconnectStatus,
  });

  /// Follow run [runId], already going on the backend, and return its event
  /// stream from its first event: the ones it has stored, then the rest.
  ///
  /// Starts nothing and sends nothing, so it never creates a run. Only a
  /// backend that stores runs can follow one; a provider that runs in-process
  /// throws [UnsupportedError].
  LlmRunHandle followRun({
    required ThreadKey key,
    required String runId,
    CancelToken? cancelToken,
    void Function(ReconnectStatus)? onReconnectStatus,
  });
}
