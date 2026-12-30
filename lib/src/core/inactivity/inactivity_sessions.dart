import 'package:soliplex_agent/soliplex_agent.dart' show ReadonlySignal;

import 'last_activity.dart';

/// What `InactivityMonitor` needs from whoever owns the signed-in sessions.
///
/// Defined here and implemented by the auth module, so core depends on no
/// module (ADR-005). The auth module supplies it through
/// `inactivitySessionsProvider`.
abstract interface class InactivitySessions {
  /// Whether at least one session holds tokens, an expired one included. The
  /// monitor applies the limit while this is true and stands down when it
  /// turns false.
  ReadonlySignal<bool> get hasSession;

  /// Signs every session out locally because the user went idle, and logs
  /// [lastActivity] as the reason.
  ///
  /// The sign-out is synchronous. It also starts a record per server, so the
  /// next connect forces a fresh login rather than reusing a silent IdP
  /// session. The returned future completes when those writes settle. It does
  /// not cover the removal of the stored tokens.
  Future<void> signOutForInactivity(LastActivity lastActivity);
}
