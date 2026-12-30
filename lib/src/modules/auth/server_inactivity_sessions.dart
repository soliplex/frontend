import 'package:clock/clock.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../../core/inactivity/inactivity_sessions.dart';
import '../../core/inactivity/last_activity.dart';
import 'inactivity_logout_storage.dart';
import 'server_entry.dart';

final Logger _logger =
    LogManager.instance.getLogger('soliplex.inactivity_sessions');

/// [InactivitySessions] over the [ServerManager]'s servers.
class ServerInactivitySessions implements InactivitySessions {
  ServerInactivitySessions({
    required ReadonlySignal<Map<String, ServerEntry>> servers,
    InactivityLogoutFlagStorage? inactivityLogoutFlags,
  })  : _servers = servers,
        _inactivityLogoutFlags = inactivityLogoutFlags;

  final ReadonlySignal<Map<String, ServerEntry>> _servers;
  final InactivityLogoutFlagStorage? _inactivityLogoutFlags;

  @override
  late final ReadonlySignal<bool> hasSession =
      computed(() => _servers.value.values.any((e) => e.hasSession));

  @override
  Future<void> signOutForInactivity(LastActivity lastActivity) async {
    final signedIn = _servers.value.values.where((e) => e.hasSession).toList();
    if (signedIn.isEmpty) return;
    final lastActivityAt = lastActivity.at;
    _logger.warning(
      'Signing out for inactivity',
      attributes: {
        'serverIds': [for (final entry in signedIn) entry.serverId],
        'lastActivityAt':
            lastActivityAt?.toUtc().toIso8601String() ?? 'unknown',
        if (lastActivityAt != null)
          'idleSeconds': clock.now().difference(lastActivityAt).inSeconds,
      },
    );
    final marks = <Future<void>>[];
    for (final entry in signedIn) {
      // The sign-out does not wait for the flag.
      if (_inactivityLogoutFlags case final flags?) {
        marks.add(flags.mark(entry.serverId));
      }
      entry.auth.logout();
    }
    await Future.wait(marks);
  }
}
