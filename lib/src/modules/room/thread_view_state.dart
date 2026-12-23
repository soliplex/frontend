import 'dart:async' show StreamController, unawaited;

import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../auth/auth_session.dart';
import '../auth/auth_tokens.dart';
import 'composer_draft.dart';
import 'composer_persistence.dart';
import 'context_usage_controller.dart';
import 'execution_bands.dart';
import 'execution_tracker.dart';
import 'execution_tracker_extension.dart';
import 'human_approval_extension.dart';
import '../../shared/markdown/launch_markdown_link.dart';
import '../../stores/run_registry.dart';
import 'send_error.dart';
import 'session_spawner.dart';

export 'send_error.dart';

final Logger _logger =
    LogManager.instance.getLogger('soliplex.thread_view_state');

sealed class ThreadViewStatus {}

class MessagesLoading extends ThreadViewStatus {}

class MessagesLoaded extends ThreadViewStatus {
  MessagesLoaded({
    required this.messages,
    required this.messageStates,
    this.runOutcomes = const {},
  });
  final List<ChatMessage> messages;
  final Map<String, MessageState> messageStates;

  /// How each run that ended ended, keyed by run id.
  ///
  /// Insertion-ordered, and read that way by the timeline: the order runs were
  /// recorded is the order they ended.
  final Map<String, NoResponseTile> runOutcomes;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MessagesLoaded &&
          identical(messages, other.messages) &&
          identical(messageStates, other.messageStates) &&
          identical(runOutcomes, other.runOutcomes);

  @override
  int get hashCode => Object.hash(messages, messageStates, runOutcomes);
}

class MessagesFailed extends ThreadViewStatus {
  MessagesFailed(this.error);
  final Object error;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MessagesFailed && identical(error, other.error);

  @override
  int get hashCode => error.hashCode;
}

/// Callback invoked when thread history is loaded from the server.
///
/// Provides the thread ID and what the thread's runs come to, so the screen can
/// restore the thread's selections.
typedef HistoryLoadedCallback = void Function(
  String threadId,
  ThreadHistory history,
);

/// What is known of whether a view holds its thread's newest run, which the
/// next send builds on.
sealed class _Freshness {
  const _Freshness();
}

/// The view's first load has not ended.
final class _CheckingLatest extends _Freshness {
  const _CheckingLatest();
}

/// The view holds the newest run.
final class _HoldsLatest extends _Freshness {
  const _HoldsLatest();
}

/// The view may lack the newest run.
final class MissingLatest extends _Freshness {
  /// The last load failed with [error].
  MissingLatest.loadFailed(Object error)
      : reason = error is SoliplexException ? error.message : error.toString(),
        canRetry = retryCanLoad(error),
        connectionLost = error is NetworkException;

  /// The load read the thread, and a lost connection hid the newest run's end.
  const MissingLatest.connectionLost()
      : reason = 'The connection was lost.',
        canRetry = true,
        connectionLost = true;

  /// Why, as the user reads it.
  final String reason;

  /// Whether loading the thread again may bring the newest run.
  final bool canRetry;

  /// Whether a lost connection is why. The thread then takes no message until a
  /// load ends another way.
  final bool connectionLost;
}

/// Whether loading a thread again may succeed after a load failed with
/// [error]. Access that is refused, a thread or room that is gone, and a
/// response of the wrong shape fail the same way each time.
bool retryCanLoad(Object error) => switch (error) {
      PermissionDeniedException() ||
      NotFoundException() ||
      MalformedResponseException() =>
        false,
      _ => true,
    };

class ThreadViewState {
  ThreadViewState({
    required ServerConnection connection,
    required AuthSession auth,
    required String roomId,
    required this.threadId,
    required ThreadState thread,
    required RunRegistry registry,
    required Future<AgentSession> Function(String runId) followRun,
    required ReadonlySignal<int?> contextWindow,
    this.onHistoryLoaded,
  })  : _connection = connection,
        _auth = auth,
        _roomId = roomId,
        _thread = thread,
        _registry = registry,
        _followRun = followRun,
        contextUsage = ContextUsageController(
          api: connection.api,
          roomId: roomId,
          threadId: threadId,
          contextWindow: contextWindow,
        ) {
    _authUnsub = _auth.session.subscribe(_onAuthChanged);
    // What this app holds of the thread shows at once. The fetch still runs,
    // for what the backend has recorded since.
    _restore();
    unawaited(_fetch());
  }

  final ServerConnection _connection;
  final AuthSession _auth;
  final String _roomId;
  final String threadId;

  /// The thread's runs, which this shows and the next send carries.
  final ThreadState _thread;
  final HistoryLoadedCallback? onHistoryLoaded;
  final RunRegistry _registry;

  /// Starts a session following a run still going on the backend.
  final Future<AgentSession> Function(String runId) _followRun;

  /// This thread's context reading. Built and disposed with the view, so it
  /// can never outlive, or be shared across, the view whose history, runs
  /// and sends feed it.
  final ContextUsageController contextUsage;

  ThreadKey get threadKey => (
        serverId: _connection.serverId,
        roomId: _roomId,
        threadId: threadId,
      );

  CancelToken? _cancelToken;
  final Signal<AgentSession?> _activeSession = Signal<AgentSession?>(null);

  /// The message the attached session was sent, when the caller passed it;
  /// null for a session attached without one (restored from the registry,
  /// or a followed run).
  List<MessagePart>? _attachedPrompt;

  /// The A2UI user action the attached session answers, when the caller
  /// started it from one.
  Map<String, dynamic>? _attachedA2uiAction;
  void Function()? _runStateUnsub;
  void Function()? _reconnectStatusUnsub;
  void Function()? _authUnsub;
  bool _isDisposed = false;

  /// Whether [_follow] is waiting for its session: the view offers Stop, but
  /// has no session to stop yet.
  bool _settingUpFollow = false;

  /// Whether Stop was pressed while [_settingUpFollow], so the session is
  /// stopped as soon as it exists.
  bool _stopOnceFollowing = false;

  late final SessionSpawner _spawner = SessionSpawner(auth: _auth);

  final Signal<ThreadViewStatus> _messages =
      Signal<ThreadViewStatus>(MessagesLoading());
  ReadonlySignal<ThreadViewStatus> get messages => _messages;

  final Signal<_Freshness> _freshness =
      Signal<_Freshness>(const _CheckingLatest());

  /// Whether the thread is loaded and no lost connection hides its newest run.
  /// The composer and the A2UI surfaces are shut while one does: a send would
  /// leave that run out of the conversation for good. A load that failed
  /// another way leaves them open, since loading again may never succeed.
  late final ReadonlySignal<bool> takesMessages = computed(
    () =>
        _messages.value is MessagesLoaded &&
        switch (_freshness.value) {
          _CheckingLatest() => false,
          _HoldsLatest() => true,
          MissingLatest(:final connectionLost) => !connectionLost,
        },
  );

  /// Why the messages shown may lack the thread's latest, or null when they do
  /// not or that is not known yet.
  late final ReadonlySignal<MissingLatest?> missingLatest = computed(
    () => switch ((_messages.value, _freshness.value)) {
      (MessagesLoaded(), final MissingLatest missing) => missing,
      _ => null,
    },
  );

  final Signal<StreamingState?> _streamingState = Signal<StreamingState?>(null);
  ReadonlySignal<StreamingState?> get streamingState => _streamingState;

  final Signal<String?> _activeRunId = Signal<String?>(null);

  /// The run in flight, or null when none is. A run that has ended is not
  /// owed a tile saying so while it is still going, and the timeline needs to
  /// know which one that is.
  ReadonlySignal<String?> get activeRunId => _activeRunId;

  final Signal<int> _runsEnded = Signal<int>(0);

  /// How many runs on this view have reached a terminal state: completed,
  /// failed, or cancelled. Disposing the view is not one, though it clears
  /// [activeRunId]: a thread left mid-run keeps running in the background.
  ReadonlySignal<int> get runsEnded => _runsEnded;

  /// Tracks the session lifecycle: null → spawning → running → null.
  /// Driven by [_spawner] during spawn (via its state-transition callback)
  /// and updated directly here for attach, running, and detach transitions.
  final Signal<AgentSessionState?> _sessionState =
      Signal<AgentSessionState?>(null);
  ReadonlySignal<AgentSessionState?> get sessionState => _sessionState;

  final Signal<SendError?> _lastSendError = Signal<SendError?>(null);
  ReadonlySignal<SendError?> get lastSendError => _lastSendError;

  /// The A2UI surfaces this thread's agent has shown, kept here rather than
  /// in the tiles that draw them, so what the user typed into one survives
  /// its tile scrolling away. Built on first use and disposed with the view:
  /// a thread opened again draws its surfaces afresh from their activities.
  ///
  /// The address an `openUrl` action names goes to [a2uiUrlsToOpen].
  late final A2uiSurfaceStore a2uiSurfaces = A2uiSurfaceStore(
    catalog: soliplexA2uiCatalog(openUrl: _a2uiUrlsToOpen.add),
  );

  final StreamController<Uri> _a2uiUrlsToOpen = StreamController.broadcast();

  /// The addresses the `openUrl` actions on [a2uiSurfaces] ask to open. The
  /// view has no screen to ask the user from, so whoever shows the surfaces
  /// asks, and hands an address the user confirmed to [openA2uiUrl]. An
  /// address asked for while nothing listens is dropped.
  ///
  /// Read once and kept: the controller's `stream` getter builds a new object
  /// on each read, and `A2uiScope` tells another view's stream from this one
  /// with `identical`.
  late final Stream<Uri> a2uiUrlsToOpen = _a2uiUrlsToOpen.stream;

  final Signal<bool> _a2uiUrlNotOpened = Signal<bool>(false);

  /// Whether the last address [openA2uiUrl] tried failed to open, which the
  /// room shows as a banner until [dismissA2uiUrlNotOpened] or an address
  /// that opens. A browser reports every address it may try as opened, so
  /// on the web this is never set.
  ReadonlySignal<bool> get a2uiUrlNotOpened => _a2uiUrlNotOpened;

  /// Opens [url], an address from [a2uiUrlsToOpen] the user confirmed.
  Future<void> openA2uiUrl(Uri url) async {
    _a2uiUrlNotOpened.value = !await launchMarkdownLink(url.toString());
  }

  void dismissA2uiUrlNotOpened() => _a2uiUrlNotOpened.value = false;

  /// Whether a send can start a turn now, from the composer, a suggestion or
  /// an A2UI surface: no session holds the thread, and it [takesMessages].
  late final ReadonlySignal<bool> canSend =
      computed(() => _sessionState.value == null && takesMessages.value);

  bool _hasSent = false;

  /// Whether a run sent from this view has begun. Nothing the thread shows
  /// from then on is new to the user.
  bool get hasSent => _hasSent;

  /// Mirror of the active session's reconnect lifecycle. `null` means
  /// no reconnect activity. UI surfaces this for [Reconnecting] and
  /// [Reconnected] only — [ReconnectFailed] flows through
  /// [lastSendError] with friendly copy applied.
  final Signal<ReconnectStatus?> _reconnectStatus =
      Signal<ReconnectStatus?>(null);
  ReadonlySignal<ReconnectStatus?> get reconnectStatus => _reconnectStatus;

  /// Clears the reconnect banner. The "Reconnected" tile also auto-
  /// dismisses; this is for explicit user dismissal.
  void dismissReconnectStatus() => _reconnectStatus.value = null;

  final Signal<Set<ThreadStateWarning>> _stateWarnings =
      Signal<Set<ThreadStateWarning>>(const {});

  /// What the thread-state banner shows; empty hides it.
  ///
  /// Extended by this view's first successful history load and by a send
  /// whose outgoing state gives rise to a warning, and cleared by
  /// [dismissStateWarnings]. Later loads leave it alone, so a dismissed banner
  /// does not return on a history refresh.
  ReadonlySignal<Set<ThreadStateWarning>> get stateWarnings => _stateWarnings;

  bool _loadWarningsShown = false;

  void dismissStateWarnings() {
    if (_isDisposed) return;
    _logger.info(
      'Thread state warnings dismissed',
      attributes: {'threadId': threadId},
    );
    _stateWarnings.value = const {};
  }

  // Persists historical trackers from loaded thread history and from
  // completed sessions (absorbed in _detachSession). Plain map — the live
  // registry lives inside ExecutionTrackerExtension, which outlives the
  // view when the session runs in the background.
  final Map<String, ExecutionTracker> _historicalTrackers = {};

  /// Returns all execution trackers for this thread: historical (from loaded
  /// thread history) merged with any live trackers from the active session.
  ///
  /// The session's turn has one band that no message has claimed, and it moves
  /// from run to run, so a historical one under any of the turn's runs is
  /// stale.
  Map<String, ExecutionTracker> get executionTrackers {
    final ext = _activeSession.value?.getExtension<ExecutionTrackerExtension>();
    if (ext == null) return Map.unmodifiable(_historicalTrackers);
    final stale = {for (final runId in ext.runs) noResponseMessageId(runId)};
    return {
      for (final MapEntry(:key, :value) in _historicalTrackers.entries)
        if (!stale.contains(key)) key: value,
      ...ext.trackers,
    };
  }

  /// Pending approval for the active session, or `null` when no session is
  /// attached, the session has no `HumanApprovalExtension`, or nothing is
  /// pending. Updates across session swaps via `computed`.
  late final ReadonlySignal<ApprovalRequest?> pendingApproval = computed(() {
    final session = _activeSession.value;
    return session?.getExtension<HumanApprovalExtension>()?.stateSignal.value;
  });

  /// Whether the cancel/stop affordance should take effect.
  ///
  /// True when a spawn or a follow is being set up (a Stop then is queued
  /// until the follow's session exists), or when the active session's
  /// orchestrator is in a state from which [cancelRun] can actually
  /// transition to [CancelledState]. False during the IdleState window
  /// between session attach and the first SSE event, where [cancelRun]
  /// would be a silent no-op.
  late final ReadonlySignal<bool> isCancellable = computed(() {
    if (_sessionState.value == AgentSessionState.spawning &&
        _activeSession.value == null) {
      return true;
    }
    final session = _activeSession.value;
    if (session == null) return false;
    return switch (session.runState.value) {
      RunningState() => true,
      ToolYieldingState() => true,
      IdleState() => false,
      CompletedState() => false,
      FailedState() => false,
      CancelledState() => false,
    };
  });

  /// Resolves [request] on the active session's [HumanApprovalExtension]
  /// with [approved]. No-op if no session is attached, the session has no
  /// extension, or [request] is not the currently pending request.
  void respondToApproval(ApprovalRequest request, bool approved) {
    _activeSession.value
        ?.getExtension<HumanApprovalExtension>()
        ?.respond(request, approved);
  }

  /// Reads the reason on file for [runId]. Null means the run carries no
  /// reason — either no record at all, or a record that never had one.
  ///
  /// Throws whatever the request threw: a note that could not be read is not
  /// an absent note, and the write that follows is an upsert, so the caller
  /// must be able to tell the two apart. A 401 is funnelled the way
  /// [submitFeedback] funnels it before the throw continues, so a dead grant
  /// does not leave the user reading "couldn't check" on a signed-in screen.
  Future<String?> fetchRunFeedback(String runId) async {
    try {
      final record =
          await _connection.api.getRunFeedback(_roomId, threadId, runId);
      _logger.info(
        'Read the feedback on file for a run',
        attributes: {
          'runId': runId,
          'hasRecord': record != null,
          'hasReason': record?.reason != null,
        },
      );
      return record?.reason;
    } on AuthException {
      _auth.markSessionExpired();
      rethrow;
    }
  }

  /// Submits feedback for [runId] and answers whether the record landed.
  ///
  /// Does not throw for a rejected write: callers show the outcome instead. A
  /// caller with nothing to show can ignore the answer, which is why this
  /// stays assignable to the `void`-returning callback the message wire
  /// carries — a `Future<bool>`-returning function is a subtype of a
  /// `void`-returning one.
  Future<bool> submitFeedback(
    String runId,
    FeedbackType feedback,
    String? reason,
  ) async {
    // The whole handler sits inside the guard: markSessionExpired writes a
    // signal and notifies subscribers, so it can throw, and this future is
    // discarded by the message wire — an escape there is unhandled.
    try {
      await _connection.api
          .submitFeedback(_roomId, threadId, runId, feedback, reason: reason);
      _logger.info(
        'Submitted feedback for a run',
        attributes: {
          'runId': runId,
          'feedback': feedback.name,
          'hasReason': reason != null,
        },
      );
      return true;
    } on Object catch (e, st) {
      // These requests carry a body — the user's own free text — so an
      // exception that echoes what the server rejected would render that text
      // into the exportable log buffer. Only a NetworkException, whose host
      // and OS error are the whole diagnosis, is forwarded whole; anything
      // else keeps its shape plus the status code, which is a protocol
      // constant rather than a value the server chose.
      _logger.warning(
        e is AuthException
            ? 'submitFeedback hit AuthException; '
                'funneling to markSessionExpired'
            : 'Feedback submission failed',
        error: e is NetworkException ? e : null,
        stackTrace: st,
        attributes: {
          if (e is ApiException) 'statusCode': e.statusCode,
          if (e is! NetworkException) 'failure': describeFailure(e),
        },
      );
      if (e is AuthException) _auth.markSessionExpired();
      return false;
    }
  }

  void clearSendError() => _lastSendError.value = null;

  Future<void> refresh() => _fetch();

  Future<void> sendMessage(
    List<MessagePart> prompt,
    AgentRuntime runtime, {
    Map<String, dynamic>? stateOverlay,
  }) =>
      _send(prompt, runtime, stateOverlay: stateOverlay);

  /// Starts a turn answering what the user did on an A2UI surface:
  /// [userAction], as `A2uiSurfaceAction.userAction` reports it.
  ///
  /// Turned away, as [sendMessage] is, unless the view [canSend]. The turn has
  /// no typed message, so a failure puts nothing back in the composer: an
  /// empty draft is neither restored nor saved.
  Future<void> sendA2uiAction(
    Map<String, dynamic> userAction,
    AgentRuntime runtime, {
    Map<String, dynamic>? stateOverlay,
  }) =>
      _send(
        const [],
        runtime,
        stateOverlay: stateOverlay,
        a2uiUserAction: userAction,
      );

  Future<void> _send(
    List<MessagePart> prompt,
    AgentRuntime runtime, {
    Map<String, dynamic>? stateOverlay,
    Map<String, dynamic>? a2uiUserAction,
  }) {
    // The spawner's own re-entrancy guard only covers in-flight spawns;
    // this blocks overlapping sends when a prior session is attached, and a
    // send that would leave the newest run out.
    if (!canSend.value) return Future<void>.value();
    // Counted here, past the guard, rather than where the composer sends:
    // a suggestion tap is a send too, and a send turned away is not.
    contextUsage.sendStarted(prompt);
    // The next run is sent the state the newest run left, with its run-scoped
    // keys emptied. So once a run has emptied a thread's citations, a send
    // from it triggers nothing.
    if (!_isDisposed) {
      final triggered = outgoingStateWarnings(_thread.runs.history);
      if (triggered.isNotEmpty) {
        _logger.info(
          'Thread state warnings raised by a send',
          attributes: {
            'threadId': threadId,
            'warnings': [for (final w in triggered) w.name],
          },
        );
        _stateWarnings.value = {..._stateWarnings.value, ...triggered};
      }
    }
    return _spawner.spawn(
      spawnFn: () => runtime.spawn(
        roomId: _roomId,
        prompt: prompt,
        threadId: threadId,
        stateOverlay: stateOverlay,
        a2uiUserAction: a2uiUserAction,
      ),
      errorSignal: _lastSendError,
      prompt: prompt,
      a2uiUserAction: a2uiUserAction,
      isDisposed: () => _isDisposed,
      onAuthExpired: _persistComposer,
      onSpawned: (session) {
        _registry.register(threadKey, session);
        if (_isDisposed) return;
        _attachSession(
          session,
          prompt: prompt,
          a2uiUserAction: a2uiUserAction,
        );
      },
      onStateTransition: (state) {
        if (_isDisposed) return;
        _sessionState.value = state;
        // The spawner comes back to null when a spawn did not succeed --
        // no session, or one that threw on the way to being attached. A
        // session that attached hands off to its own terminal state.
        if (state == null) contextUsage.sendEnded(null);
      },
    );
  }

  /// Attaches [session]. [prompt], the message it was sent, goes back to the
  /// composer if the session fails before sending it.
  void attachSession(AgentSession session, {List<MessagePart>? prompt}) {
    _attachSession(session, prompt: prompt);
  }

  void cancelRun() {
    if (_isDisposed) return;
    if (_spawner.cancel()) {
      _sessionState.value = null;
      // Cancelled before the spawn returned, so its id never reaches us
      // even if the backend went on to name one. Nothing here will
      // report on the send.
      contextUsage.sendEnded(null);
      return;
    }
    if (_settingUpFollow) {
      _stopOnceFollowing = true;
      return;
    }
    _activeSession.value?.cancel();
  }

  void _attachSession(
    AgentSession session, {
    List<MessagePart>? prompt,
    Map<String, dynamic>? a2uiUserAction,
  }) {
    if (_isDisposed) return;
    _cancelToken?.cancel('session attached');
    // A spawn into a new thread attaches the session the view already
    // restored from the registry. Detaching it would absorb its live bands
    // as historical while the session still moves them to other keys.
    if (identical(session, _activeSession.value)) {
      _attachedPrompt = prompt;
      _attachedA2uiAction = a2uiUserAction;
      return;
    }
    _detachSession();
    _activeSession.value = session;
    _attachedPrompt = prompt;
    _attachedA2uiAction = a2uiUserAction;
    _sessionState.value = session.state;
    _runStateUnsub = session.runState.subscribe(_onRunState);
    // `subscribe` fires synchronously with the new session's current
    // value — null for fresh sessions, the live status for sessions
    // restored from the registry. Either way, the mirror is up to date
    // without an explicit reset (which would erase a live status from
    // a restored session).
    _reconnectStatusUnsub =
        session.reconnectStatus.subscribe(_onReconnectStatus);
  }

  void _onReconnectStatus(ReconnectStatus? status) {
    if (_isDisposed) return;
    _reconnectStatus.value = status;
  }

  void _onRunState(RunState runState) {
    switch (runState) {
      // The turn is as active while it waits on a client tool as while it
      // streams, and a view restored during the wait sees only the wait.
      case RunningState(:final conversation, :final streaming, :final runId) ||
            ToolYieldingState(
              :final conversation,
              :final streaming,
              :final runId,
            ):
        if (_attachedPrompt != null) _hasSent = true;
        final current = _messages.value;
        if (current is! MessagesLoaded ||
            !identical(current.messages, conversation.messages)) {
          _messages.value = _messagesLoaded(conversation);
        }
        _streamingState.value = streaming;
        // The reading takes it only when the message count moved, so
        // streamed text costs a comparison, not an estimate.
        contextUsage.runProgressed(conversation.transcript);
        _activeRunId.value = runId;
        // The run this session drives is the thread's newest.
        _freshness.value = const _HoldsLatest();
        _sessionState.value = AgentSessionState.running;
      case CompletedState(:final conversation, :final runId):
        _detachSession();
        _takeFreshness();
        _messages.value = _messagesLoaded(conversation);
        unawaited(contextUsage.runCompleted(runId, conversation.transcript));
        _runsEnded.value++;
        _logger.debug(
          'run ended',
          attributes: {
            'threadId': threadId,
            'runId': runId,
            'outcome': 'completed',
            'runsEnded': _runsEnded.value,
          },
        );
      case FailedState(
          :final conversation,
          :final reason,
          :final error,
          :final runId,
        ):
        // A failure with no run ended before the message was sent, so no
        // run holds it, and it goes back to the composer.
        final unsent = runId == null ? _attachedPrompt : null;
        final action = _attachedA2uiAction;
        final formUnsent = runId == null && action != null;
        _detachSession();
        contextUsage.sendEnded(conversation?.transcript);
        if (reason == FailureReason.authExpired) {
          // The redirect to sign-in drops the composer, so the message is
          // kept in storage, as the spawner keeps one refused at spawn.
          if (unsent != null) _persistComposer(unsent);
          // Funnel to the per-server auth funnel so the route guard
          // (and any lobby UX) can react. The screen also surfaces a
          // banner so the user sees what happened before the redirect.
          _auth.markSessionExpired();
        }
        final serverSide = reason == FailureReason.internalError ||
            reason == FailureReason.serverError;
        if (serverSide || action != null) {
          // Ties the failure to the thread, the run once one exists and, for
          // a form, its action. The orchestrator logs the thrown error on its
          // start, stream, resume and tool paths, but nothing for a backend's
          // RUN_ERROR, whose message reaches only this record; so a server
          // error carries its reason here, included on trust. An internal
          // error's text can echo what it failed on, so it is left off. A
          // form's other failures, such as an expired sign-in or a lost
          // connection, are warnings.
          final message = 'Thread run failed: ${reason.name}';
          final attributes = {
            'threadId': threadId,
            'runId': runId,
            if (reason == FailureReason.serverError) 'error': error,
            if (action != null) ...a2uiActionLogAttributes(action),
          };
          if (serverSide) {
            _logger.error(message, attributes: attributes);
          } else {
            _logger.warning(message, attributes: attributes);
          }
        }
        if (runId != null) _takeFreshness();
        // The offer to load the thread again stands in for the error of a run
        // whose connection was lost, not for a message that no run holds.
        if (runId == null || missingLatest.value == null) {
          final friendly = _friendlyMessage(reason, error);
          _lastSendError.value = SendError(
            formUnsent
                ? unsentFormMessage(friendly, canRetry: _formCanRetry(reason))
                : friendly,
            unsentText: unsent == null ? null : encodeComposerDraft(unsent),
          );
        }
        if (conversation != null) {
          _messages.value = _messagesLoaded(conversation);
        } else if (reason != FailureReason.authExpired) {
          _loadUnlessLoaded();
        }
        _runsEnded.value++;
        _logger.debug(
          'run ended',
          attributes: {
            'threadId': threadId,
            'runId': runId,
            'outcome': 'failed',
            'runsEnded': _runsEnded.value,
          },
        );
      case CancelledState(:final conversation, :final runId):
        _detachSession();
        if (runId != null) _takeFreshness();
        if (conversation != null) {
          _messages.value = _messagesLoaded(conversation);
        } else {
          _loadUnlessLoaded();
        }
        contextUsage.sendEnded(conversation?.transcript);
        _runsEnded.value++;
        _logger.debug(
          'run ended',
          attributes: {
            'threadId': threadId,
            'runId': runId,
            'outcome': 'cancelled',
            'runsEnded': _runsEnded.value,
          },
        );
      case IdleState():
        break;
    }
  }

  MessagesLoaded _messagesLoaded(Conversation conversation) => MessagesLoaded(
        messages: conversation.messages,
        messageStates: conversation.messageStates,
        runOutcomes: conversation.runOutcomes,
      );

  void _detachSession() {
    // Absorb live trackers from the extension before clearing the session
    // reference, so historical data persists after the session ends.
    _holdBands(executionTrackers);
    _runStateUnsub?.call();
    _runStateUnsub = null;
    _reconnectStatusUnsub?.call();
    _reconnectStatusUnsub = null;
    _activeSession.value = null;
    _attachedPrompt = null;
    _attachedA2uiAction = null;
    _streamingState.value = null;
    _activeRunId.value = null;
    _sessionState.value = null;
    // Preserve `Reconnected` so its banner-side auto-dismiss runs.
    // Other states have no auto-dismiss; clear them here.
    if (_reconnectStatus.value is! Reconnected) {
      _reconnectStatus.value = null;
    }
  }

  /// Whether a form whose run failed for [reason] before it began can be sent
  /// again from its own button. The form keeps what the user typed and takes
  /// input again once the session detaches, unless the redirect to sign-in
  /// takes the user away; and a backend that refused the user refuses again.
  static bool _formCanRetry(FailureReason reason) => switch (reason) {
        FailureReason.authExpired || FailureReason.permissionDenied => false,
        FailureReason.serverError ||
        FailureReason.networkLost ||
        FailureReason.streamEndedEarly ||
        FailureReason.streamResumeFailed ||
        FailureReason.rateLimited ||
        FailureReason.toolExecutionFailed ||
        FailureReason.internalError ||
        FailureReason.cancelled =>
          true,
      };

  /// Translates orchestrator failure copy into user-facing copy.
  ///
  /// `streamResumeFailed` failures get a friendly base message, and a failure
  /// with blank text says it gave none rather than showing a blank banner;
  /// other failures pass through unchanged.
  String _friendlyMessage(FailureReason reason, String error) {
    if (reason != FailureReason.streamResumeFailed) {
      return error.trim().isEmpty
          ? 'The run failed without giving a reason.'
          : error;
    }
    return 'Connection lost. The response may be incomplete — '
        'you can send your message again.';
  }

  void _restore() {
    if (_thread.runs.records.isNotEmpty) {
      _showFolded((bands) => _thread.runs.read(observer: bands));
    }
    final session = _registry.activeSession(threadKey);
    if (session != null) {
      _attachSession(session);
      return;
    }
    switch (_registry.completedOutcome(threadKey)) {
      case CompletedRun(:final runId) when runId == _transcript.lastRunId:
        unawaited(contextUsage.runCompleted(runId, _transcript));
      case FailedRun(:final error, :final reason, :final runId):
        // As the live FailedState arm: the load under way reads a run whose
        // connection was lost, or offers to try again. A load may have read
        // the whole of the run since it failed here.
        final history = _thread.runs.history;
        final recovered = runId != null &&
            history.runOutcomes[runId]?.reason != TerminalReason.failed;
        if (!_thread.runs.lacksLatestRun && !recovered) {
          _lastSendError.value =
              SendError(_friendlyMessage(reason, error.toString()));
        }
        contextUsage.sendEnded(_transcript);
      // A completed run that is no longer the newest is left to the load to
      // measure: its count does not cover the runs after it.
      case CompletedRun() || CancelledRun():
        contextUsage.sendEnded(_transcript);
      case null:
        break;
    }
  }

  /// What the thread's next send carries.
  Transcript get _transcript => _thread.runs.conversation.transcript;

  Future<void> _fetch() async {
    if (_isDisposed) return;
    _cancelToken?.cancel('re-fetch');
    final token = CancelToken();
    _cancelToken = token;

    if (_messages.value is! MessagesLoaded) {
      _messages.value = MessagesLoading();
    }

    try {
      final read = await _connection.api.getThreadRuns(
        _roomId,
        threadId,
        cancelToken: token,
      );
      if (token.isCancelled) return;
      _cancelToken = null;
      final history =
          _showFolded((bands) => _thread.load(read, observer: bands));
      _takeFreshness();
      if (!_loadWarningsShown) {
        _loadWarningsShown = true;
        final warnings = threadStateWarnings(history);
        if (warnings.isNotEmpty) {
          _logger.info(
            'Thread state warnings on load',
            attributes: {
              'threadId': threadId,
              'warnings': [for (final w in warnings) w.name],
            },
          );
        }
        _stateWarnings.value = {..._stateWarnings.value, ...warnings};
      }
      onHistoryLoaded?.call(threadId, history);
      contextUsage.historyLoaded(history);
      if (history.runInProgressId case final runId?) {
        unawaited(_follow(runId));
      }
    } on PermissionDeniedException catch (error) {
      if (token.isCancelled) return;
      _loadFailed(error);
      _logger.warning(
        _messages.value is MessagesLoaded
            ? 'Thread history refresh forbidden (403), keeping stale messages'
            : 'Thread history forbidden (403)',
        error: error,
      );
      if (_messages.value is! MessagesLoaded) {
        _messages.value = MessagesFailed(error);
      }
    } on AuthException catch (error) {
      if (token.isCancelled) return;
      _loadFailed(error);
      _logger.warning(
        'Thread history hit AuthException; funneling to markSessionExpired',
        error: error,
      );
      _auth.markSessionExpired();
    } on Object catch (error, stackTrace) {
      if (token.isCancelled) return;
      _loadFailed(error);
      // A SoliplexException's message names statuses, hosts, paths, keys, type
      // names and the server's written reason, none of them a credential, so
      // it is kept. Anything else may echo what users wrote in the runs, so it
      // is reduced to its shape.
      final requestFailed = error is SoliplexException;
      _logger.warning(
        'Thread history load failed',
        error: requestFailed ? error : null,
        stackTrace: stackTrace,
        attributes: {
          'threadId': threadId,
          if (!requestFailed) 'failure': describeFailure(error),
        },
      );
      if (_messages.value is! MessagesLoaded) {
        _messages.value = MessagesFailed(error);
      }
    }
  }

  /// Takes from the thread's runs whether they lack the newest one. A run going
  /// here is the newest, so while there is one this waits for its end.
  void _takeFreshness() {
    if (_activeRunId.value != null) return;
    _freshness.value = _thread.runs.lacksLatestRun
        ? const MissingLatest.connectionLost()
        : const _HoldsLatest();
  }

  /// Takes that a load failed with [error]. A view that already holds the
  /// newest run, such as one a run streamed into meanwhile, still does.
  void _loadFailed(Object error) {
    _cancelToken = null;
    if (_freshness.value is _HoldsLatest) return;
    _freshness.value = MissingLatest.loadFailed(error);
  }

  /// Loads the thread when its session ended before its run began and no load of
  /// this view has ended: attaching the session cancelled the one under way.
  void _loadUnlessLoaded() {
    if (_messages.value is! MessagesLoaded ||
        _freshness.value is _CheckingLatest) {
      unawaited(_fetch());
    }
  }

  /// Shows what [fold] comes to, with the bands it builds.
  ThreadHistory _showFolded(ThreadHistory Function(ExecutionBands) fold) {
    final bands = ExecutionBands.replayed();
    final history = fold(bands);
    // Outside the run fold guard; why that holds is on `finish`.
    _holdBands(bands.finish());
    _messages.value = _messagesLoaded(_thread.runs.conversation);
    return history;
  }

  void _holdBands(Map<String, ExecutionTracker> bands) {
    _historicalTrackers
      ..clear()
      ..addAll(bands);
  }

  /// Follows run [runId], which history reports still going on the backend, as the
  /// view's live session: it renders, blocks a send and can be stopped as a
  /// run sent from here does.
  ///
  /// Not when a session already holds the thread: a send, a run already
  /// followed, or one restored from the registry.
  Future<void> _follow(String runId) async {
    if (_sessionState.value != null) {
      _logSkippedFollow(runId, 'sessionHoldsThread');
      return;
    }
    _sessionState.value = AgentSessionState.spawning;
    _settingUpFollow = true;
    try {
      final session = await _followRun(runId);
      if (_isDisposed) {
        // Nothing shows this follow, and the next view of the thread follows
        // the run itself; registering this one too would make one of the two
        // cancel the other. Disposed rather than cancelled, so the run is left
        // to the backend.
        session.dispose();
        _logSkippedFollow(runId, 'viewClosed');
        return;
      }
      _logger.info(
        'Following a run still going on the backend',
        attributes: {'threadId': threadId, 'runId': runId},
      );
      unawaited(
          session.result.then((result) => _logFollowEnded(runId, result)));
      _registry.register(threadKey, session);
      if (_stopOnceFollowing) session.cancel();
      _attachSession(session);
    } on Object catch (error, stackTrace) {
      _logger.warning(
        'Could not follow a run still going on the backend',
        stackTrace: stackTrace,
        attributes: {
          'threadId': threadId,
          'runId': runId,
          'failure': describeFailure(error),
        },
      );
      if (!_isDisposed) _sessionState.value = null;
    } finally {
      _settingUpFollow = false;
      _stopOnceFollowing = false;
    }
  }

  void _logSkippedFollow(String runId, String reason) {
    _logger.info(
      'Not following a run still going on the backend',
      attributes: {'threadId': threadId, 'runId': runId, 'reason': reason},
    );
  }

  void _logFollowEnded(String runId, AgentResult result) {
    _logger.info(
      'Followed run ended',
      attributes: {
        'threadId': threadId,
        'runId': runId,
        ...switch (result) {
          AgentSuccess() => {'result': 'completed'},
          AgentFailure(reason: FailureReason.cancelled) => {
              'result': 'cancelled',
            },
          AgentFailure(:final reason) => {
              'result': 'failed',
              'reason': reason.name,
            },
          AgentTimedOut() => {'result': 'timedOut'},
        },
      },
    );
  }

  /// Releases what the view holds: its subscriptions, the load in flight, the
  /// context reading's timer, and its A2UI surfaces with the stream of
  /// addresses they ask to open. Its signals are left as they are: disposing
  /// one frees nothing, and would only make a read from a callback that
  /// outlived the view print a warning, and a write throw.
  void dispose() {
    _isDisposed = true;
    _authUnsub?.call();
    _authUnsub = null;
    _cancelToken?.cancel('disposed');
    _detachSession();
    contextUsage.dispose();
    a2uiSurfaces.dispose();
    unawaited(_a2uiUrlsToOpen.close());
  }

  /// Cancels the active run and pending history fetch when the auth
  /// session leaves [ActiveSession] (expired or signed out). The
  /// route guard handles navigation; this just stops in-flight work
  /// so the SSE client doesn't reconnect-loop with a dead token.
  void _onAuthChanged(SessionState state) {
    if (_isDisposed) return;
    if (state is ActiveSession) return;
    _cancelToken?.cancel('auth expired');
    _activeSession.value?.cancel();
  }

  /// The auth path is the only one where the user gets navigated
  /// away; non-auth errors leave the screen mounted and the in-memory
  /// [SendError.unsentText] + room-screen restore path handles
  /// restoration without touching storage.
  void _persistComposer(List<MessagePart> prompt) {
    if (_isDisposed) return;
    persistComposerDraft(
      serverId: _connection.serverId,
      userId: _auth.currentUserId.value,
      roomId: _roomId,
      draft: encodeComposerDraft(prompt),
    );
  }
}
