import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_frontend/src/core/inactivity/inactivity_config.dart';
import 'package:soliplex_frontend/src/core/inactivity/inactivity_monitor.dart';
import 'package:soliplex_frontend/src/core/inactivity/last_activity.dart';
import 'package:soliplex_frontend/src/modules/auth/server_inactivity_sessions.dart';
import 'package:soliplex_frontend/src/modules/auth/server_manager.dart';

/// A monitor over [serverManager]'s sessions, 12 minutes after the last
/// activity, so its warning shows. [serverManager] must hold a session.
InactivityMonitor createWarnedMonitor(ServerManager serverManager) {
  final lastActivity = LastActivity();
  withClock(
    Clock.fixed(clock.now().subtract(const Duration(minutes: 12))),
    lastActivity.record,
  );
  final monitor = InactivityMonitor(
    sessions: ServerInactivitySessions(servers: serverManager.servers),
    config: const InactivityConfig(),
    lastActivity: lastActivity,
  );
  addTearDown(monitor.dispose);
  expect(monitor.warningVisible.value, isTrue);
  return monitor;
}
