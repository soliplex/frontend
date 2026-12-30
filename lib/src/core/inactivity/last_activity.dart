import 'dart:async';

import 'package:clock/clock.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

final Logger _logger = LogManager.instance.getLogger('soliplex.last_activity');

/// The wall-clock time of the last user activity, kept across restarts.
///
/// Each browser tab holds its own time in memory. The saved time is shared,
/// and only [load] reads it.
class LastActivity {
  LastActivity({Future<SharedPreferences> Function()? prefsFactory})
      : _prefsFactory = prefsFactory ?? SharedPreferences.getInstance;

  static const String storageKey = 'soliplex_last_activity';

  /// The shortest time between two saves. The saved time can be this much
  /// older than the real one, which only shortens the limit after a restart.
  static const Duration _saveInterval = Duration(seconds: 30);

  static const String _saveFailure =
      'Failed to save the last activity time; a restart before the next save '
      'uses an older time or signs out';

  /// How far in the future a time can be and still count, so a small clock
  /// correction signs nobody out.
  static const Duration _clockTolerance = Duration(minutes: 1);

  final Future<SharedPreferences> Function() _prefsFactory;

  DateTime? _at;
  DateTime? _savedAt;

  /// Null when no activity is known.
  DateTime? get at => _at;

  /// Reads the saved time. A failed read leaves [at] null, which [isPast]
  /// treats as past any limit.
  Future<void> load() async {
    try {
      final prefs = await _prefsFactory();
      final saved = prefs.getInt(storageKey);
      if (saved == null) return;
      _at = DateTime.fromMillisecondsSinceEpoch(saved);
      _savedAt = _at;
    } catch (e, st) {
      // A corrupt store can quote other saved values in its error.
      _logger.error(
        'Failed to read the last activity time; treating the inactivity '
        'limit as passed',
        attributes: {'failure': describeFailure(e)},
        stackTrace: st,
      );
    }
  }

  /// Records activity now.
  void record() {
    final now = clock.now();
    _at = now;
    final savedAt = _savedAt;
    // A saved time ahead of the clock is replaced at once. The clock has moved
    // back since that save.
    if (savedAt != null &&
        !now.isBefore(savedAt) &&
        now.difference(savedAt) < _saveInterval) {
      return;
    }
    _savedAt = now;
    unawaited(_save());
  }

  /// Whether [limit] has gone by since the last activity. True as well when
  /// the time is missing, or too far in the future to be right.
  bool isPast(Duration limit) {
    final at = _at;
    if (at == null) return true;
    final idle = clock.now().difference(at);
    return idle >= limit || idle < -_clockTolerance;
  }

  Future<void> _save() async {
    try {
      final prefs = await _prefsFactory();
      // Read after the wait, because overlapping saves can resume out of order.
      final time = _at!;
      // Android reports a failed commit by returning false, not by throwing.
      final saved = await prefs.setInt(storageKey, time.millisecondsSinceEpoch);
      if (!saved) _logger.error(_saveFailure);
    } catch (e, st) {
      // A corrupt store can quote other saved values in its error.
      _logger.error(
        _saveFailure,
        attributes: {'failure': describeFailure(e)},
        stackTrace: st,
      );
    }
  }
}
