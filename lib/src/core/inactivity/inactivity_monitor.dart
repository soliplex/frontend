import 'dart:async';

import 'package:clock/clock.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import 'inactivity_config.dart';
import 'inactivity_sessions.dart';
import 'last_activity.dart';

final Logger _logger =
    LogManager.instance.getLogger('soliplex.inactivity_monitor');

/// Tracks user activity and drives the "are you still there?" prompt.
///
/// While [InactivitySessions.hasSession] is true, the monitor compares the
/// clock with [LastActivity]. After [InactivityConfig.warningDuration] it
/// shows the warning. After [InactivityConfig.limit] it signs every session
/// out locally. A timer only schedules the next comparison, so a
/// late one still counts the time a device was asleep.
///
/// UI code calls [bumpActivity] in response to pointer and keyboard events,
/// and [reevaluate] when the app resumes.
///
/// All reactive state is exposed via signals so the shell can drive the
/// dialog without rebuilding the whole tree.
class InactivityMonitor {
  InactivityMonitor({
    required InactivitySessions sessions,
    required InactivityConfig config,
    required LastActivity lastActivity,
  })  : _sessions = sessions,
        _config = config,
        _lastActivity = lastActivity {
    assert(
      config.warningDuration >= Duration.zero &&
          config.graceDuration >= Duration.zero,
      'InactivityConfig durations must be non-negative '
      '(warning=${config.warningDuration}, grace=${config.graceDuration}).',
    );
    assert(
      (config.warningDuration == Duration.zero) ==
          (config.graceDuration == Duration.zero),
      'InactivityConfig must enable both durations or neither — a single '
      'zero silently disables inactivity logout '
      '(warning=${config.warningDuration}, grace=${config.graceDuration}).',
    );
    if (!_config.isEnabled) return;
    _hadSession = _sessions.hasSession.value;
    _sessionSubscription = _sessions.hasSession.subscribe(_onHasSessionChanged);
    reevaluate();
  }

  /// The longest wait between two comparisons. Chrome pauses timers while the
  /// device sleeps and may send no resume event on the wake, so one long timer
  /// would leave the old screen up for the rest of its delay.
  static const Duration _maxCheckDelay = Duration(seconds: 10);

  final InactivitySessions _sessions;
  final InactivityConfig _config;
  final LastActivity _lastActivity;
  void Function()? _sessionSubscription;
  bool _hadSession = false;

  Timer? _nextCheck;

  /// When the warning runs out, or null while no warning is due.
  final Signal<DateTime?> _graceDeadline = Signal<DateTime?>(null);
  ReadonlySignal<DateTime?> get graceDeadline => _graceDeadline;

  late final ReadonlySignal<bool> warningVisible =
      computed(() => _graceDeadline.value != null);

  /// Records a user interaction, unless the limit has passed or the warning
  /// is due.
  ///
  /// Input never dismisses the warning. A choice, a sign-in or the end of the
  /// last session does.
  void bumpActivity() {
    reevaluate();
    if (warningVisible.value) return;
    _restartLimit();
  }

  /// "Stay signed in" — dismiss the dialog and restart the limit, unless it
  /// has passed.
  void extendSession() {
    if (!warningVisible.value) return;
    reevaluate();
    _restartLimit();
  }

  /// Counts a completed sign-in as activity. Call it before the new session is
  /// stored: sessions already past the limit are signed out first.
  void recordSignIn() {
    reevaluate();
    _restartLimit();
  }

  /// Compares the clock with the last activity. Past the limit it signs out.
  /// Otherwise it shows the warning once it is due and schedules the next
  /// comparison. It closes the warning only by signing out.
  void reevaluate() {
    if (!_config.isEnabled || !_sessions.hasSession.value) return;
    _nextCheck?.cancel();
    final lastActivityAt = _lastActivity.at;
    if (lastActivityAt == null || _lastActivity.isPast(_config.limit)) {
      _signOut();
      return;
    }
    final warningAt = lastActivityAt.add(_config.warningDuration);
    final signOutAt = lastActivityAt.add(_config.limit);
    final now = clock.now();
    final warningDue = !now.isBefore(warningAt);
    if (warningDue) _graceDeadline.value = signOutAt;
    final untilDue = (warningDue ? signOutAt : warningAt).difference(now);
    _nextCheck = Timer(
      untilDue < _maxCheckDelay ? untilDue : _maxCheckDelay,
      reevaluate,
    );
  }

  /// "Sign out now" — signs out as the limit does, and logs the choice.
  void logoutNow() {
    _logger.warning('The user chose "Sign out now" at the inactivity warning');
    _signOut();
  }

  void dispose() {
    _sessionSubscription?.call();
    _sessionSubscription = null;
    _nextCheck?.cancel();
  }

  void _onHasSessionChanged(bool hasSession) {
    // The subscription first reports the value it starts with.
    if (hasSession == _hadSession) return;
    _hadSession = hasSession;
    if (hasSession) {
      // Only a sign-in creates the first session: a refresh needs one.
      _restartLimit();
    } else {
      _nextCheck?.cancel();
      _graceDeadline.value = null;
    }
  }

  void _restartLimit() {
    if (!_config.isEnabled || !_sessions.hasSession.value) return;
    _lastActivity.record();
    _graceDeadline.value = null;
    reevaluate();
  }

  // The hasSession subscription dismisses the dialog and cancels the check
  // when the last session ends.
  void _signOut() => unawaited(_sessions.signOutForInactivity(_lastActivity));
}
