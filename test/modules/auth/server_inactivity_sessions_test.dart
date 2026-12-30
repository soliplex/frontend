import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soliplex_agent/soliplex_agent.dart' show Signal;
import 'package:soliplex_frontend/src/core/inactivity/last_activity.dart';
import 'package:soliplex_frontend/src/modules/auth/server_inactivity_sessions.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../../helpers/test_server_entry.dart';

void main() {
  test('the sign-out record tells an idle user from a missing time', () async {
    SharedPreferences.setMockInitialValues({});
    final sink = MemorySink();
    LogManager.instance.addSink(sink);
    addTearDown(() => LogManager.instance.removeSink(sink));
    final start = DateTime.utc(2026);
    final idle = LastActivity();
    withClock(Clock.fixed(start), idle.record);

    Future<Map<String, Object?>> signOut(LastActivity lastActivity) async {
      final entry = createTestServerEntry(auth: authInActiveSession());
      final sessions = ServerInactivitySessions(
        servers: Signal({entry.serverId: entry}),
      );
      await withClock(
        Clock.fixed(start.add(const Duration(minutes: 20))),
        () => sessions.signOutForInactivity(lastActivity),
      );
      return sink.records.last.attributes;
    }

    expect(
      await signOut(idle),
      allOf(
        containsPair('lastActivityAt', '2026-01-01T00:00:00.000Z'),
        containsPair('idleSeconds', 1200),
      ),
    );
    expect(
      await signOut(LastActivity()),
      containsPair('lastActivityAt', 'unknown'),
    );
  });
}
