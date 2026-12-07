import 'dart:async' show unawaited;

import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../auth/auth_session.dart';
import 'composer_draft.dart';
import 'send_error.dart';

final Logger _logger =
    LogManager.instance.getLogger('soliplex.session_spawner');

/// Owns the pending-spawn state machine shared by [ThreadViewState] and
/// [RoomState].
///
/// Encapsulates:
/// - The concurrency guard — [spawn] is a no-op while another spawn is
///   in-flight.
/// - Pending-future tracking and race detection via [cancel].
/// - Cleanup of a spawn future that was abandoned by [cancel].
///
/// The lifecycle [Signal<AgentSessionState?>] is NOT owned by the spawner;
/// callers pass an `onStateTransition` callback and own the signal they
/// update from it. This keeps the spawner scoped to spawn-phase logic and
/// leaves session-level state (running, detached, etc.) to the caller.
///
/// Callback asymmetry: [spawn] notifies `onStateTransition` with
/// `spawning` on entry, and with `null` from its `finally` block on
/// any non-success path (spawn future failed, owner disposed, or
/// `onSpawned` threw). On success the spawner does not emit again —
/// the caller's `onSpawned` is expected to drive the next transition.
/// [cancel] deliberately does NOT call back into `onStateTransition`
/// — callers are responsible for clearing their lifecycle signal when
/// they invoke [cancel]. This asymmetry is intentional: the caller
/// already knows a cancel is happening and may want to bundle other
/// side-effects with the signal clear.
class SessionSpawner {
  SessionSpawner({required AuthSession auth}) : _auth = auth;

  final AuthSession _auth;
  Future<AgentSession>? _pendingSpawn;
  bool _cancelled = false;

  bool get isSpawning => _pendingSpawn != null;

  /// Runs the spawn state machine.
  ///
  /// - Guards against concurrent spawns (no-op if already spawning).
  /// - Clears [errorSignal] and emits
  ///   [AgentSessionState.spawning] via [onStateTransition].
  /// - Awaits the future returned by [spawnFn] with race detection.
  /// - On success, calls [onSpawned]; the callback is responsible for
  ///   checking whether the owner is disposed before attaching.
  /// - On error, surfaces via [errorSignal] unless cancelled or the owner
  ///   is disposed.
  /// - Emits `null` via [onStateTransition] when the spawn completes
  ///   without success (e.g. error path), so callers can clear their
  ///   lifecycle signal without duplicating bookkeeping.
  ///
  /// [onAuthExpired] fires on the AuthException branch with the original
  /// [prompt] just before [markSessionExpired] flips the session. Callers
  /// use it to persist state that won't survive the route guard's
  /// redirect. The spawner stays generic — what to persist is the
  /// caller's call.
  ///
  /// [a2uiUserAction] is the A2UI action the spawn answers, when it answers
  /// one rather than [prompt]. A refused or failed spawn then says the form
  /// was not sent; an expired sign-in at spawn only redirects. Every record
  /// [spawn] logs names the action; those of [cancel]'s cleanup cannot.
  ///
  /// When [onSpawned] throws, the session it was handed is stopped, and the
  /// failure is reported as for a spawn that failed.
  Future<void> spawn({
    required Future<AgentSession> Function() spawnFn,
    required Signal<SendError?> errorSignal,
    required List<MessagePart> prompt,
    required Map<String, dynamic>? a2uiUserAction,
    required bool Function() isDisposed,
    required void Function(AgentSession) onSpawned,
    required void Function(AgentSessionState?) onStateTransition,
    void Function(List<MessagePart> prompt)? onAuthExpired,
  }) async {
    if (_pendingSpawn != null) return;
    final actionAttributes = a2uiUserAction == null
        ? const <String, Object?>{}
        : a2uiActionLogAttributes(a2uiUserAction);
    // A form's failure says the form was not sent; [prompt] is offered back
    // as for any message, and is empty for a form.
    SendError unsent(Object error, {required bool canRetry}) => SendError(
          a2uiUserAction == null
              ? error
              : unsentFormMessage(error, canRetry: canRetry),
          unsentText: encodeComposerDraft(prompt),
        );
    _cancelled = false;
    errorSignal.value = null;
    onStateTransition(AgentSessionState.spawning);
    var succeeded = false;
    try {
      final future = spawnFn();
      _pendingSpawn = future;
      final session = await future;
      if (_cancelled) return;
      try {
        onSpawned(session); // Callback owns the dispose/attach decision.
        succeeded = true;
      } on Object catch (error, st) {
        // Nothing would show the run, and the caller takes input again, so
        // a second send would cancel it mid-run: it is stopped, and the
        // message or form was not sent.
        session
          ..cancel()
          ..dispose();
        // `error:` is kept: what throws here is the caller's registry and
        // view bookkeeping, which parses no input, so its text is a fault's
        // own description and carries no credential.
        _logger.error(
          'Attaching the spawned session failed; stopped it',
          error: error,
          stackTrace: st,
          attributes: actionAttributes,
        );
        errorSignal.value = unsent(error, canRetry: true);
      }
    } on PermissionDeniedException catch (error) {
      if (_cancelled || isDisposed()) return;
      _logger.warning(
        'Spawn forbidden (403)',
        error: error,
        attributes: actionAttributes,
      );
      // The backend refuses this user, so the same send would be refused.
      errorSignal.value = unsent(error, canRetry: false);
    } on AuthException catch (error) {
      if (_cancelled || isDisposed()) return;
      _logger.warning(
        'Spawn hit AuthException; funneling to markSessionExpired',
        error: error,
        attributes: actionAttributes,
      );
      // The persistence callback runs first so the caller can save
      // state the redirect would otherwise drop, but a throw here must
      // not skip `markSessionExpired` — that funnel is load-bearing.
      try {
        onAuthExpired?.call(prompt);
      } catch (callbackError, st) {
        _logger.error(
          'onAuthExpired callback threw; continuing to markSessionExpired',
          error: callbackError,
          stackTrace: st,
          attributes: actionAttributes,
        );
      }
      _auth.markSessionExpired();
    } on Object catch (error, st) {
      if (_cancelled || isDisposed()) return;
      // The banner shows only `error.toString()`, so an unanticipated failure
      // leaves no other trace of where it came from.
      _logger.error(
        'Spawn failed',
        error: error,
        stackTrace: st,
        attributes: actionAttributes,
      );
      errorSignal.value = unsent(error, canRetry: true);
    } finally {
      _pendingSpawn = null;
      if (!_cancelled && !succeeded) {
        onStateTransition(null);
      }
    }
  }

  /// Cancels the pending spawn, if any. Returns `true` if a spawn was
  /// cancelled, `false` if there was nothing pending. Callers are
  /// responsible for clearing their lifecycle signal — the spawner does
  /// not call back into `onStateTransition` from here.
  bool cancel() {
    final pending = _pendingSpawn;
    if (pending == null) return false;
    _pendingSpawn = null;
    _cancelled = true;
    unawaited(
      pending.then((s) {
        s.cancel();
        s.dispose();
      }).then((_) {}, onError: (Object e, StackTrace st) {
        if (e is AuthException) {
          // A 401 arrived after the user cancelled the spawn. The
          // caller is gone, but the auth state machine is the
          // singleton funnel and still needs the signal — otherwise
          // the next interaction continues with a dead session.
          _logger.warning(
            'Cancelled spawn cleanup hit AuthException; '
            'funneling to markSessionExpired',
            error: e,
            stackTrace: st,
          );
          _auth.markSessionExpired();
          return;
        }
        _logger.warning(
          'Cancelled spawn cleanup failed',
          error: e,
          stackTrace: st,
        );
      }),
    );
    return true;
  }
}
