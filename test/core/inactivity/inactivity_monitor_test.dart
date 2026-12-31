import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_frontend/src/core/inactivity/inactivity_config.dart';
import 'package:soliplex_frontend/src/core/inactivity/inactivity_monitor.dart';
import 'package:soliplex_frontend/src/core/inactivity/last_activity.dart';
import 'package:soliplex_frontend/src/modules/auth/server_inactivity_sessions.dart';
import 'package:soliplex_frontend/src/modules/auth/auth_tokens.dart';
import 'package:soliplex_frontend/src/modules/auth/server_entry.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../../helpers/fakes.dart';
import '../../helpers/test_server_entry.dart';

const _provider = OidcProvider(
  discoveryUrl: 'https://idp.example.com/.well-known/openid-configuration',
  clientId: 'test-client',
);

AuthTokens _tokens() => AuthTokens(
      accessToken: 'a',
      refreshToken: 'r',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
    );

ServerEntry _activeEntry({String id = 'server-1'}) {
  final entry = createTestServerEntry(serverId: id);
  entry.auth.login(provider: _provider, tokens: _tokens());
  return entry;
}

const _config = InactivityConfig(
  warningDuration: Duration(minutes: 10),
  graceDuration: Duration(minutes: 5),
);

/// A monitor over one signed-in server, on a clock that [sleep] moves without
/// running timers, as a suspended device does.
class _Harness {
  _Harness(this._async) {
    monitor = run(
      () => InactivityMonitor(
        sessions: ServerInactivitySessions(
          servers: servers,
          inactivityLogoutFlags: flags,
        ),
        config: _config,
        lastActivity: lastActivity,
      ),
    );
    run(() => servers.value = {entry.serverId: entry});
  }

  static final _epoch = DateTime.utc(2026);

  final FakeAsync _async;
  final entry = _activeEntry();
  final servers = Signal<Map<String, ServerEntry>>({});
  final flags = InMemoryInactivityLogoutFlagStorage();
  final lastActivity = LastActivity();
  late final InactivityMonitor monitor;
  Duration _slept = Duration.zero;

  DateTime get now => _async.getClock(_epoch).now().add(_slept);

  SessionState get session => entry.auth.session.value;

  T run<T>(T Function() body) => withClock(Clock(() => now), body);

  void sleep(Duration duration) => _slept += duration;

  void elapse(Duration duration) => _async.elapse(duration);
}

void _withHarness(void Function(_Harness harness) body) => fakeAsync((async) {
      final harness = _Harness(async);
      body(harness);
      harness.monitor.dispose();
    });

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('InactivityMonitor', () {
    test('does not show the warning when no servers are active', () {
      fakeAsync((async) {
        final servers = Signal<Map<String, ServerEntry>>({});
        final monitor = InactivityMonitor(
          sessions: ServerInactivitySessions(servers: servers),
          config: _config,
          lastActivity: LastActivity(),
        );

        async.elapse(const Duration(hours: 1));

        expect(monitor.warningVisible.value, isFalse);
        monitor.dispose();
      });
    });

    test('warns 10 minutes after the first active session appears', () {
      fakeAsync((async) {
        final servers = Signal<Map<String, ServerEntry>>({});
        final monitor = InactivityMonitor(
          sessions: ServerInactivitySessions(servers: servers),
          config: _config,
          lastActivity: LastActivity(),
        );

        final entry = _activeEntry();
        servers.value = {entry.serverId: entry};

        async.elapse(const Duration(minutes: 10) - const Duration(seconds: 1));
        expect(monitor.warningVisible.value, isFalse);

        async.elapse(const Duration(seconds: 1));
        expect(monitor.warningVisible.value, isTrue);

        monitor.dispose();
      });
    });

    test('bumpActivity restarts the limit', () {
      fakeAsync((async) {
        final servers = Signal<Map<String, ServerEntry>>({});
        final monitor = InactivityMonitor(
          sessions: ServerInactivitySessions(servers: servers),
          config: _config,
          lastActivity: LastActivity(),
        );
        final entry = _activeEntry();
        servers.value = {entry.serverId: entry};

        async.elapse(const Duration(minutes: 9));
        monitor.bumpActivity();

        async.elapse(const Duration(minutes: 9));
        expect(monitor.warningVisible.value, isFalse);

        async.elapse(const Duration(minutes: 1));
        expect(monitor.warningVisible.value, isTrue);

        monitor.dispose();
      });
    });

    test('a second active session does not restart the limit', () {
      fakeAsync((async) {
        final servers = Signal<Map<String, ServerEntry>>({});
        final monitor = InactivityMonitor(
          sessions: ServerInactivitySessions(servers: servers),
          config: _config,
          lastActivity: LastActivity(),
        );
        final entry1 = _activeEntry(id: 's1');
        servers.value = {entry1.serverId: entry1};

        async.elapse(const Duration(minutes: 9));
        final entry2 = _activeEntry(id: 's2');
        servers.value = {entry1.serverId: entry1, entry2.serverId: entry2};

        async.elapse(const Duration(minutes: 1));
        expect(monitor.warningVisible.value, isTrue);

        monitor.dispose();
      });
    });

    test('bumpActivity is a no-op while the warning dialog is open', () {
      fakeAsync((async) {
        final servers = Signal<Map<String, ServerEntry>>({});
        final monitor = InactivityMonitor(
          sessions: ServerInactivitySessions(servers: servers),
          config: _config,
          lastActivity: LastActivity(),
        );
        final entry = _activeEntry();
        servers.value = {entry.serverId: entry};

        async.elapse(const Duration(minutes: 10));
        expect(monitor.warningVisible.value, isTrue);

        monitor.bumpActivity();
        async.elapse(const Duration(minutes: 1));
        monitor.bumpActivity();
        async.elapse(const Duration(minutes: 4));

        expect(entry.auth.session.value, isA<NoSession>());

        monitor.dispose();
      });
    });

    test('extendSession dismisses the dialog and restarts the limit', () {
      fakeAsync((async) {
        final servers = Signal<Map<String, ServerEntry>>({});
        final monitor = InactivityMonitor(
          sessions: ServerInactivitySessions(servers: servers),
          config: _config,
          lastActivity: LastActivity(),
        );
        final entry = _activeEntry();
        servers.value = {entry.serverId: entry};

        async.elapse(const Duration(minutes: 10));
        expect(monitor.warningVisible.value, isTrue);

        monitor.extendSession();
        expect(monitor.warningVisible.value, isFalse);
        expect(entry.auth.session.value, isA<ActiveSession>());

        async.elapse(const Duration(minutes: 10));
        expect(monitor.warningVisible.value, isTrue);

        monitor.dispose();
      });
    });

    test('the limit signs every session out locally', () {
      fakeAsync((async) {
        final servers = Signal<Map<String, ServerEntry>>({});
        final monitor = InactivityMonitor(
          sessions: ServerInactivitySessions(servers: servers),
          config: _config,
          lastActivity: LastActivity(),
        );
        final entry1 = _activeEntry(id: 's1');
        final entry2 = _activeEntry(id: 's2');
        servers.value = {entry1.serverId: entry1, entry2.serverId: entry2};

        async.elapse(const Duration(minutes: 15));

        expect(entry1.auth.session.value, isA<NoSession>());
        expect(entry2.auth.session.value, isA<NoSession>());
        expect(monitor.warningVisible.value, isFalse);

        monitor.dispose();
      });
    });

    test('logoutNow signs out immediately and dismisses the dialog', () {
      fakeAsync((async) {
        final servers = Signal<Map<String, ServerEntry>>({});
        final monitor = InactivityMonitor(
          sessions: ServerInactivitySessions(servers: servers),
          config: _config,
          lastActivity: LastActivity(),
        );
        final entry = _activeEntry();
        servers.value = {entry.serverId: entry};

        async.elapse(const Duration(minutes: 10));
        expect(monitor.warningVisible.value, isTrue);

        monitor.logoutNow();

        expect(entry.auth.session.value, isA<NoSession>());
        expect(monitor.warningVisible.value, isFalse);

        monitor.dispose();
      });
    });

    test('the log tells "Sign out now" from the limit', () {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      Iterable<LogRecord> choices() =>
          sink.records.where((r) => r.message.contains('"Sign out now"'));

      _withHarness((h) {
        h.elapse(const Duration(minutes: 15));
        expect(h.session, isA<NoSession>());
      });
      expect(choices(), isEmpty);

      _withHarness((h) {
        h.elapse(const Duration(minutes: 12));
        h.run(h.monitor.logoutNow);
        expect(h.session, isA<NoSession>());
      });
      expect(choices(), hasLength(1));
    });

    test(
        'losing the last active session cancels the timer and hides '
        'the dialog', () {
      fakeAsync((async) {
        final servers = Signal<Map<String, ServerEntry>>({});
        final monitor = InactivityMonitor(
          sessions: ServerInactivitySessions(servers: servers),
          config: _config,
          lastActivity: LastActivity(),
        );
        final entry = _activeEntry();
        servers.value = {entry.serverId: entry};

        async.elapse(const Duration(minutes: 10));
        expect(monitor.warningVisible.value, isTrue);

        entry.auth.logout();

        expect(monitor.warningVisible.value, isFalse);

        async.elapse(const Duration(hours: 1));
        expect(monitor.warningVisible.value, isFalse);

        monitor.dispose();
      });
    });

    test('disabled config signs nobody out', () {
      fakeAsync((async) {
        final servers = Signal<Map<String, ServerEntry>>({});
        final monitor = InactivityMonitor(
          sessions: ServerInactivitySessions(servers: servers),
          config: InactivityConfig.disabled,
          lastActivity: LastActivity(),
        );
        final entry = _activeEntry();
        servers.value = {entry.serverId: entry};

        async.elapse(const Duration(hours: 1));
        monitor.reevaluate();
        monitor.bumpActivity();

        expect(monitor.warningVisible.value, isFalse);
        expect(entry.auth.session.value, isA<ActiveSession>());

        monitor.dispose();
      });
    });

    test('dispose cancels pending timers', () {
      fakeAsync((async) {
        final servers = Signal<Map<String, ServerEntry>>({});
        final monitor = InactivityMonitor(
          sessions: ServerInactivitySessions(servers: servers),
          config: _config,
          lastActivity: LastActivity(),
        );
        final entry = _activeEntry();
        servers.value = {entry.serverId: entry};

        async.elapse(const Duration(minutes: 5));
        monitor.dispose();
        async.elapse(const Duration(minutes: 30));

        expect(entry.auth.session.value, isA<ActiveSession>());
      });
    });

    test('grace logout marks the inactivity flag for each session only', () {
      fakeAsync((async) {
        final servers = Signal<Map<String, ServerEntry>>({});
        final flags = InMemoryInactivityLogoutFlagStorage();
        final monitor = InactivityMonitor(
          sessions: ServerInactivitySessions(
            servers: servers,
            inactivityLogoutFlags: flags,
          ),
          config: _config,
          lastActivity: LastActivity(),
        );
        final entry1 = _activeEntry(id: 's1');
        final entry2 = _activeEntry(id: 's2');
        final signedOut = createTestServerEntry(serverId: 's3');
        servers.value = {
          entry1.serverId: entry1,
          entry2.serverId: entry2,
          signedOut.serverId: signedOut,
        };

        async.elapse(const Duration(minutes: 15));
        async.flushMicrotasks();

        expect(flags.marked, {entry1.serverId, entry2.serverId});

        monitor.dispose();
      });
    });

    test('graceDeadline is set when the warning shows, cleared on extend', () {
      fakeAsync((async) {
        final servers = Signal<Map<String, ServerEntry>>({});
        final monitor = InactivityMonitor(
          sessions: ServerInactivitySessions(servers: servers),
          config: _config,
          lastActivity: LastActivity(),
        );
        final entry = _activeEntry();
        servers.value = {entry.serverId: entry};

        expect(monitor.graceDeadline.value, isNull);

        async.elapse(const Duration(minutes: 10));
        expect(monitor.graceDeadline.value, isNotNull);

        monitor.extendSession();
        expect(monitor.graceDeadline.value, isNull);

        monitor.dispose();
      });
    });

    test('rejects a half-configured config where one duration is zero', () {
      final servers = Signal<Map<String, ServerEntry>>({});

      expect(
        () => InactivityMonitor(
          sessions: ServerInactivitySessions(servers: servers),
          config: const InactivityConfig(
            warningDuration: Duration(minutes: 10),
            graceDuration: Duration.zero,
          ),
          lastActivity: LastActivity(),
        ),
        throwsA(isA<AssertionError>()),
      );
    });

    test('rejects a negative duration', () {
      final servers = Signal<Map<String, ServerEntry>>({});

      expect(
        () => InactivityMonitor(
          sessions: ServerInactivitySessions(servers: servers),
          config: const InactivityConfig(
            warningDuration: Duration(minutes: -1),
            graceDuration: Duration(minutes: 5),
          ),
          lastActivity: LastActivity(),
        ),
        throwsA(isA<AssertionError>()),
      );
    });
  });

  group('after a sleep', () {
    test('resuming in the grace period warns for the time that is left', () {
      _withHarness((h) {
        final signedInAt = h.now;
        h.sleep(const Duration(minutes: 12));
        h.run(h.monitor.reevaluate);

        expect(h.monitor.warningVisible.value, isTrue);
        expect(
          h.monitor.graceDeadline.value,
          signedInAt.add(const Duration(minutes: 15)),
        );

        h.elapse(const Duration(minutes: 3) - const Duration(seconds: 1));
        expect(h.session, isA<ActiveSession>());
        h.elapse(const Duration(seconds: 1));
        expect(h.session, isA<NoSession>());
      });
    });

    test('resuming before the warning keeps the original deadline', () {
      _withHarness((h) {
        h.sleep(const Duration(minutes: 6));
        h.run(h.monitor.reevaluate);

        h.elapse(const Duration(minutes: 4) - const Duration(seconds: 1));
        expect(h.monitor.warningVisible.value, isFalse);
        h.elapse(const Duration(seconds: 1));
        expect(h.monitor.warningVisible.value, isTrue);
      });
    });

    test('resuming past the grace deadline signs out', () {
      _withHarness((h) {
        h.elapse(const Duration(minutes: 10));
        expect(h.monitor.warningVisible.value, isTrue);

        h.sleep(const Duration(minutes: 5));
        h.run(h.monitor.reevaluate);

        expect(h.session, isA<NoSession>());
        expect(h.monitor.warningVisible.value, isFalse);
      });
    });

    test('resuming within the grace period keeps the warning and deadline', () {
      _withHarness((h) {
        h.elapse(const Duration(minutes: 10));
        final deadline = h.monitor.graceDeadline.value;

        h.sleep(const Duration(minutes: 2));
        h.run(h.monitor.reevaluate);

        expect(h.monitor.warningVisible.value, isTrue);
        expect(h.monitor.graceDeadline.value, deadline);

        h.elapse(const Duration(minutes: 3));
        expect(h.session, isA<NoSession>());
      });
    });

    test('waking past the limit signs out without input or a resume', () {
      _withHarness((h) {
        h.sleep(const Duration(hours: 3));
        h.elapse(const Duration(seconds: 10));

        expect(h.session, isA<NoSession>());
      });
    });

    test('waking in the grace period warns without input or a resume', () {
      _withHarness((h) {
        h.sleep(const Duration(minutes: 12));
        h.elapse(const Duration(seconds: 10));

        expect(h.monitor.warningVisible.value, isTrue);
        expect(h.session, isA<ActiveSession>());
      });
    });

    test('waking past the grace deadline signs out behind the warning', () {
      _withHarness((h) {
        h.elapse(const Duration(minutes: 10));
        expect(h.monitor.warningVisible.value, isTrue);

        h.sleep(const Duration(hours: 3));
        h.elapse(const Duration(seconds: 10));

        expect(h.session, isA<NoSession>());
        expect(h.monitor.warningVisible.value, isFalse);
      });
    });

    test('input past the grace deadline signs out', () {
      _withHarness((h) {
        h.elapse(const Duration(minutes: 10));
        h.sleep(const Duration(hours: 3));
        h.run(h.monitor.bumpActivity);

        expect(h.session, isA<NoSession>());
      });
    });

    test('input in the grace period warns before it counts as activity', () {
      _withHarness((h) {
        h.sleep(const Duration(minutes: 12));
        h.run(h.monitor.bumpActivity);

        expect(h.monitor.warningVisible.value, isTrue);
      });
    });

    test('a clock that moves back does not dismiss the warning', () {
      _withHarness((h) {
        h.elapse(const Duration(minutes: 10));
        h.sleep(const Duration(seconds: -10));
        h.run(h.monitor.bumpActivity);

        expect(h.monitor.warningVisible.value, isTrue);
        h.elapse(const Duration(minutes: 5, seconds: 10));
        expect(h.session, isA<NoSession>());
      });
    });

    test('staying signed in past the grace deadline signs out', () {
      _withHarness((h) {
        h.elapse(const Duration(minutes: 10));
        h.sleep(const Duration(hours: 3));
        h.run(h.monitor.extendSession);

        expect(h.session, isA<NoSession>());
        expect(h.monitor.warningVisible.value, isFalse);
      });
    });
  });

  group('an expired session', () {
    test('is signed out at the limit', () {
      _withHarness((h) {
        h.entry.auth.markSessionExpired();
        h.elapse(const Duration(minutes: 15));

        expect(h.session, isA<NoSession>());
        expect(h.flags.marked, {h.entry.serverId});
      });
    });
  });

  group('recordSignIn', () {
    test('signs out the sessions that are past the limit', () {
      _withHarness((h) {
        h.sleep(const Duration(hours: 3));
        h.run(h.monitor.recordSignIn);

        expect(h.session, isA<NoSession>());
      });
    });
  });
}
