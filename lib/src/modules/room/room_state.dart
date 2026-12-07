import 'dart:async' show unawaited;

import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../../core/util/debouncer.dart';
import '../auth/admin_status.dart';
import '../auth/auth_session.dart';
import '../auth/server_entry.dart';
import 'agent_runtime_manager.dart';
import 'composer_draft.dart';
import 'composer_persistence.dart';
import '../../stores/room_run_activity.dart';
import '../../stores/run_registry.dart';
import 'session_spawner.dart';
import 'thread_list_state.dart';
import 'thread_view_state.dart';
import 'upload_tracker.dart';
import 'upload_tracker_registry.dart';

export 'send_error.dart';

final Logger _logger = LogManager.instance.getLogger('soliplex.room_state');

sealed class RoomStatus {}

class RoomLoading extends RoomStatus {}

class RoomLoaded extends RoomStatus {
  RoomLoaded(this.room);
  final Room room;
}

class RoomFailed extends RoomStatus {
  RoomFailed(this.error);
  final Object error;
}

class RoomState {
  RoomState({
    required ServerEntry serverEntry,
    required String roomId,
    required AgentRuntimeManager runtimeManager,
    required RunRegistry registry,
    required UploadTrackerRegistry uploadRegistry,
    this.onNavigateToThread,
    this.onHistoryLoaded,
  })  : _connection = serverEntry.connection,
        _auth = serverEntry.auth,
        _adminStatus = serverEntry.adminStatus,
        _roomId = roomId,
        _runtimeManager = runtimeManager,
        _registry = registry,
        threadList = ThreadListState(
          connection: serverEntry.connection,
          roomId: roomId,
          auth: serverEntry.auth,
        ),
        uploadTracker =
            uploadRegistry.trackerFor(entry: serverEntry, roomId: roomId) {
    unawaited(_fetchRoom());
    // Every room entry forces a refresh so the list reflects server
    // state from other devices and self-heals any pending record that
    // got stuck behind a transient refresh failure.
    unawaited(uploadTracker.refreshRoom(_roomId));
    // A run that finishes for a thread in this room advances that thread's
    // server-side last_activity, but a non-selected thread's list metadata is
    // only refreshed by a full fetch. Watch the registry: when a run for this
    // room reaches a terminal state, refetch the list so a background reply
    // lights the thread's unread dot.
    _previousActiveKeys = _registry.activeKeys.value;
    _activeKeysUnsub = _registry.activeKeys.subscribe((keys) {
      final completed = completedRoomThreadKeys(
        _previousActiveKeys,
        keys,
        serverId: _connection.serverId,
        roomId: _roomId,
        excludeThreadId: _activeThreadView?.threadId,
      );
      _previousActiveKeys = keys;
      if (completed.isNotEmpty) {
        // Debounce: a burst of runs finishing close together collapses to one
        // fetch, fired after the last completion so it sees every thread's
        // final state.
        _threadRefresh.run(() => unawaited(threadList.refresh()));
      }
    });
  }

  final ServerConnection _connection;
  final AuthSession _auth;
  final AdminStatus _adminStatus;
  final String _roomId;
  final AgentRuntimeManager _runtimeManager;
  final RunRegistry _registry;
  final void Function(String? threadId)? onNavigateToThread;

  /// Invoked after a thread's history loads, so the host can react to the
  /// fetched state (e.g. hydrate the document filter). Fires in addition to
  /// the internal runtime seeding below.
  final void Function(String threadId, ThreadHistory history)? onHistoryLoaded;

  /// Snapshot of the registry's active keys, to detect active→terminal
  /// transitions. Seeded before subscribing so the immediate first emission is
  /// a no-op diff.
  Set<ThreadKey> _previousActiveKeys = const {};

  /// Disposer for the [_registry] activeKeys subscription that refreshes the
  /// thread list when a run in this room finishes. Cancelled in [dispose].
  void Function()? _activeKeysUnsub;

  /// Coalesces bursts of run completions into a single trailing thread-list
  /// refresh. Cancelled in [dispose].
  final Debouncer _threadRefresh = Debouncer(const Duration(milliseconds: 300));

  final ThreadListState threadList;

  /// Shared tracker; lifecycle owned by [UploadTrackerRegistry].
  final UploadTracker uploadTracker;
  ThreadViewState? _activeThreadView;
  CancelToken? _roomFetchToken;
  bool _isDisposed = false;

  late final SessionSpawner _spawner = SessionSpawner(auth: _auth);

  final Signal<RoomStatus> _room = Signal<RoomStatus>(RoomLoading());
  ReadonlySignal<RoomStatus> get room => _room;

  final Signal<bool> _mayWriteRoom = Signal<bool>(false);

  /// Whether the signed-in user holds the room's write permission, which
  /// adding and deleting room uploads need: as the server returned it or,
  /// when it returned none, as the administrator check answers, because an
  /// administrator holds it. False until known, and when the check cannot
  /// answer.
  ReadonlySignal<bool> get mayWriteRoom => _mayWriteRoom;

  /// The room's model's context window, or null until the room loads or
  /// when nothing knows it. Only a default agent has a model to have a
  /// window; a factory agent chooses one when the run starts, and
  /// reports none.
  late final ReadonlySignal<int?> _contextWindow = computed(() {
    final status = _room.value;
    if (status is! RoomLoaded) return null;
    return switch (status.room.agent) {
      DefaultRoomAgent(:final contextWindow) => contextWindow,
      _ => null,
    };
  });

  late final ReadonlySignal<Set<String>> runningThreadIds =
      computed<Set<String>>(
    () => _registry.activeKeys.value
        .where((k) => k.serverId == _connection.serverId && k.roomId == _roomId)
        .map((k) => k.threadId)
        .toSet(),
  );

  /// Tracks the spawn lifecycle: null → spawning → null.
  /// Non-null while a new-thread spawn is in progress.
  final Signal<AgentSessionState?> _sessionState =
      Signal<AgentSessionState?>(null);
  ReadonlySignal<AgentSessionState?> get sessionState => _sessionState;

  final Signal<SendError?> _lastError = Signal<SendError?>(null);
  ReadonlySignal<SendError?> get lastError => _lastError;

  void clearError() => _lastError.value = null;

  Future<void> _fetchRoom() async {
    final token = CancelToken();
    _roomFetchToken = token;
    try {
      final room = await _connection.api.getRoom(_roomId, cancelToken: token);
      if (token.isCancelled) return;
      _roomFetchToken = null;
      _room.value = RoomLoaded(room);
      unawaited(_resolveWritePermission(room));
    } on PermissionDeniedException catch (error) {
      if (token.isCancelled) return;
      _roomFetchToken = null;
      _logger.warning(
        'getRoom forbidden (403)',
        error: error,
      );
      _room.value = RoomFailed(error);
    } on AuthException catch (error) {
      if (token.isCancelled) return;
      _roomFetchToken = null;
      _logger.warning(
        'getRoom hit AuthException; funneling to markSessionExpired',
        error: error,
      );
      _auth.markSessionExpired();
    } on Object catch (error, st) {
      if (token.isCancelled) return;
      _roomFetchToken = null;
      _logger.error(
        'getRoom failed',
        error: error,
        stackTrace: st,
      );
      _room.value = RoomFailed(error);
    }
  }

  /// `AdminStatus.read` never completes with an error, so nothing here needs
  /// a guard beyond disposal; [AdminStatus] says which answers it keeps.
  ///
  /// While the check is still out, the file panel offers no delete, and says
  /// nothing: the room info screen's upload controls report a check that has
  /// not answered, and [AdminStatus] records one that failed.
  Future<void> _resolveWritePermission(Room room) async {
    final returned = room.userHasWrite;
    if (returned != null) {
      _mayWriteRoom.value = returned;
      return;
    }
    final isAdmin = await _adminStatus.read();
    if (_isDisposed) return;
    _mayWriteRoom.value = isAdmin ?? false;
  }

  ThreadViewState? get activeThreadView => _activeThreadView;

  AgentRuntime get runtime => _runtimeManager.getRuntime(_connection);

  void selectThread(String threadId) {
    if (_activeThreadView?.threadId == threadId) return;
    _activeThreadView?.dispose();
    _activeThreadView = ThreadViewState(
      connection: _connection,
      auth: _auth,
      roomId: _roomId,
      threadId: threadId,
      registry: _registry,
      followRun: (run) =>
          runtime.follow(roomId: _roomId, threadId: threadId, run: run),
      contextWindow: _contextWindow,
      onHistoryLoaded: (id, history) {
        runtime.seedThreadHistory(
          (
            serverId: _connection.serverId,
            roomId: _roomId,
            threadId: id,
          ),
          history,
        );
        onHistoryLoaded?.call(id, history);
      },
    );
    // Thread switch → force a refresh for the same reasons as room
    // entry. Reselecting the same thread is a no-op earlier in the
    // method, so this doesn't fire spuriously.
    unawaited(uploadTracker.refreshThread(_roomId, threadId));
  }

  /// Explicit thread creation (the "+" button path).
  Future<String?> createThread() async {
    _lastError.value = null;
    try {
      final result = await threadList.createThread();
      if (result == null) return null;
      final (threadInfo, aguiState) = result;
      if (_isDisposed) return threadInfo.id;
      runtime.seedThreadState(
        (
          serverId: _connection.serverId,
          roomId: _roomId,
          threadId: threadInfo.id,
        ),
        aguiState,
      );
      selectThread(threadInfo.id);
      onNavigateToThread?.call(threadInfo.id);
      return threadInfo.id;
    } on PermissionDeniedException catch (error) {
      if (_isDisposed) return null;
      _logger.warning(
        'createThread forbidden (403)',
        error: error,
      );
      _lastError.value = SendError(error);
      return null;
    } on Object catch (error, st) {
      if (_isDisposed) return null;
      _logger.error(
        'createThread failed',
        error: error,
        stackTrace: st,
      );
      _lastError.value = SendError(error);
      return null;
    }
  }

  /// Deletes a thread. Disposes the active view if it belongs to this
  /// thread. Navigates to the next available thread, or null if none.
  Future<void> deleteThread(String threadId) async {
    // Pick the next thread from the list we can *see now*. Reading after
    // the await risks seeing a list that a concurrent fetch has replaced
    // (e.g., with ThreadsLoading). If we can't see a Loaded list now,
    // there's no successor to pick and we'll navigate to null.
    final nextThreadId = _pickNextThreadId(excluding: threadId);

    await threadList.deleteThread(threadId);

    if (_activeThreadView?.threadId == threadId) {
      _activeThreadView?.cancelRun();
      _activeThreadView?.dispose();
      _activeThreadView = null;

      if (nextThreadId != null) selectThread(nextThreadId);
      onNavigateToThread?.call(nextThreadId);
    }
  }

  String? _pickNextThreadId({required String excluding}) {
    final current = threadList.threads.value;
    if (current is! ThreadsLoaded) return null;
    for (final t in current.threads) {
      if (t.id != excluding) return t.id;
    }
    return null;
  }

  /// Cancels a pending new-thread spawn. No-op if nothing is in progress.
  void cancelSpawn() {
    if (_isDisposed) return;
    if (_spawner.cancel()) _sessionState.value = null;
  }

  /// Implicit thread creation (send message with no thread selected).
  ///
  /// Spawns a session which creates the thread server-side, then creates a
  /// [ThreadViewState] and attaches the session to it.
  Future<void> sendToNewThread(
    List<MessagePart> prompt, {
    Map<String, dynamic>? stateOverlay,
  }) =>
      _spawner.spawn(
        spawnFn: () => runtime.spawn(
          roomId: _roomId,
          prompt: prompt,
          stateOverlay: stateOverlay,
        ),
        errorSignal: _lastError,
        prompt: prompt,
        a2uiUserAction: null,
        isDisposed: () => _isDisposed,
        onAuthExpired: (parts) => persistComposerDraft(
          serverId: _connection.serverId,
          userId: _auth.currentUserId.value,
          roomId: _roomId,
          draft: encodeComposerDraft(parts),
        ),
        onSpawned: (session) {
          // Clear room-level spawn state — the thread view takes over.
          _sessionState.value = null;
          final key = session.threadKey;
          _registry.register(key, session);
          if (_isDisposed) return;
          // Spawn only exposes a threadKey — no ThreadInfo. Insert a stub so
          // the sidebar reflects the new thread immediately. The backend
          // generates the thread's name lazily after the run finishes; the
          // sidebar picks that up on the next natural refresh (room change,
          // pull-to-refresh, re-entry).
          threadList.noteSpawnedThread(ThreadInfo(
            id: key.threadId,
            roomId: _roomId,
            createdAt: DateTime.timestamp(),
          ));
          selectThread(key.threadId);
          _activeThreadView!.attachSession(session, prompt: prompt);
          onNavigateToThread?.call(key.threadId);
        },
        onStateTransition: (state) {
          if (_isDisposed) return;
          _sessionState.value = state;
        },
      );

  /// Releases what the room holds. Its signals are left as they are, as
  /// [ThreadViewState.dispose] leaves its own: disposing one frees nothing, and
  /// a spawn that returns after the room is left still writes one.
  void dispose() {
    _isDisposed = true;
    _roomFetchToken?.cancel('disposed');
    _activeKeysUnsub?.call();
    _threadRefresh.cancel();
    threadList.dispose();
    _activeThreadView?.dispose();
  }
}
