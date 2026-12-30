import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soliplex_agent/soliplex_agent.dart' show Signal;
import 'package:soliplex_design/soliplex_design.dart';
import 'package:soliplex_frontend/src/core/app_module.dart';
import 'package:soliplex_frontend/src/core/inactivity/inactivity_dialog.dart';
import 'package:soliplex_frontend/src/core/inactivity/inactivity_provider.dart';
import 'package:soliplex_frontend/src/core/inactivity/last_activity.dart';
import 'package:soliplex_frontend/src/core/shell.dart';
import 'package:soliplex_frontend/src/core/shell_config.dart';
import 'package:soliplex_frontend/src/modules/auth/auth_tokens.dart';
import 'package:soliplex_frontend/src/modules/auth/server_entry.dart';
import 'package:soliplex_frontend/src/modules/auth/server_inactivity_sessions.dart';

import '../helpers/test_server_entry.dart';

// ---------------------------------------------------------------------------
// Test helpers
// ---------------------------------------------------------------------------

ThemeData _testTheme() => buildSoliplexThemeData(
      colors: lightSoliplexColors,
      brightness: Brightness.light,
    );

GoRoute _route(String path) =>
    GoRoute(path: path, builder: (_, __) => const SizedBox());

class _TestModule extends AppModule {
  _TestModule({
    this.routes = const [],
    this.overrides = const [],
    this.redirect,
    this.namespace = '',
  });

  @override
  final String namespace;
  final List<RouteBase> routes;
  final List<Override> overrides;
  final GoRouterRedirect? redirect;

  @override
  ModuleRoutes build() =>
      ModuleRoutes(routes: routes, overrides: overrides, redirect: redirect);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  group('SoliplexShell', () {
    testWidgets('overrides from multiple modules compose', (tester) async {
      final greeting = Provider<String>((_) => 'default greeting');
      final farewell = Provider<String>((_) => 'default farewell');

      final config = ShellConfig.fromModules(
        appName: 'Test',
        lightTheme: _testTheme(),
        initialRoute: '/check',
        modules: [
          _TestModule(
            overrides: [greeting.overrideWithValue('hello')],
          ),
          _TestModule(
            overrides: [farewell.overrideWithValue('goodbye')],
            routes: [
              GoRoute(
                path: '/check',
                builder: (_, __) => Consumer(
                  builder: (_, ref, __) => Column(
                    children: [
                      Text(ref.watch(greeting)),
                      Text(ref.watch(farewell)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(SoliplexShell(config: config));
      await tester.pumpAndSettle();

      expect(find.text('hello'), findsOneWidget);
      expect(find.text('goodbye'), findsOneWidget);
    });
  });

  group('over a signed-in session', () {
    late ServerEntry entry;
    late LastActivity lastActivity;

    void recordActivity({required Duration ago}) => withClock(
          Clock.fixed(clock.now().subtract(ago)),
          lastActivity.record,
        );

    Future<void> pumpShell(WidgetTester tester, {required Duration idle}) {
      SharedPreferences.setMockInitialValues({});
      entry = createTestServerEntry(auth: authInActiveSession());
      lastActivity = LastActivity();
      recordActivity(ago: idle);
      return tester.pumpWidget(
        SoliplexShell(
          config: ShellConfig.fromModules(
            appName: 'Test',
            lightTheme: _testTheme(),
            initialRoute: '/a',
            modules: [
              _TestModule(
                routes: [_route('/a')],
                // With a redirect, the first route resolves asynchronously.
                redirect: (_, __) => null,
                overrides: [
                  inactivitySessionsProvider.overrideWithValue(
                    ServerInactivitySessions(
                      servers: Signal({entry.serverId: entry}),
                    ),
                  ),
                  lastActivityProvider.overrideWithValue(lastActivity),
                ],
              ),
            ],
          ),
        ),
      );
    }

    testWidgets('starting in the grace period shows the warning',
        (tester) async {
      await pumpShell(tester, idle: const Duration(minutes: 12));
      await tester.pump();
      await tester.pump();

      expect(find.byType(InactivityDialog), findsOneWidget);
    });

    // Backdating the activity stands in for a sleep: hours have gone by and
    // no timer has fired.
    const asleep = Duration(hours: 3);

    testWidgets('resuming past the limit signs out', (tester) async {
      await pumpShell(tester, idle: Duration.zero);
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      recordActivity(ago: asleep);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      expect(entry.auth.session.value, isA<NoSession>());
    });

    testWidgets('a tap past the limit signs out', (tester) async {
      await pumpShell(tester, idle: Duration.zero);
      await tester.pumpAndSettle();
      recordActivity(ago: asleep);

      await tester.tapAt(const Offset(10, 10));

      expect(entry.auth.session.value, isA<NoSession>());
    });

    testWidgets('tapping "Sign out now" works after the clock moves back',
        (tester) async {
      await pumpShell(tester, idle: const Duration(minutes: 10, seconds: 5));
      await tester.pumpAndSettle();
      recordActivity(ago: const Duration(minutes: 9, seconds: 50));

      await tester.tap(find.text('Sign out now'));
      await tester.pumpAndSettle();

      expect(entry.auth.session.value, isA<NoSession>());
    });

    testWidgets('tapping "Stay signed in" restarts the limit', (tester) async {
      await pumpShell(tester, idle: const Duration(minutes: 12));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Stay signed in'));
      await tester.pumpAndSettle();

      expect(find.byType(InactivityDialog), findsNothing);
      expect(entry.auth.session.value, isA<ActiveSession>());
      expect(lastActivity.isPast(const Duration(minutes: 1)), isFalse);
    });

    testWidgets('a key press past the limit signs out', (tester) async {
      await pumpShell(tester, idle: Duration.zero);
      await tester.pumpAndSettle();
      recordActivity(ago: asleep);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);

      expect(entry.auth.session.value, isA<NoSession>());
    });
  });

  group('redirect composition', () {
    testWidgets('first non-null redirect wins', (tester) async {
      final config = ShellConfig.fromModules(
        appName: 'Test',
        lightTheme: _testTheme(),
        initialRoute: '/a',
        modules: [
          _TestModule(
            redirect: (context, state) =>
                state.matchedLocation == '/a' ? '/b' : null,
          ),
          _TestModule(
            redirect: (context, state) =>
                state.matchedLocation == '/a' ? '/c' : null,
          ),
          _TestModule(
            routes: [
              GoRoute(
                path: '/a',
                builder: (_, __) => const Text('Page A'),
              ),
              GoRoute(
                path: '/b',
                builder: (_, __) => const Text('Page B'),
              ),
              GoRoute(
                path: '/c',
                builder: (_, __) => const Text('Page C'),
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(SoliplexShell(config: config));
      await tester.pumpAndSettle();

      expect(find.text('Page B'), findsOneWidget);
    });
  });

  group('AppModuleCoordinator', () {
    test('duplicate namespace throws ArgumentError', () async {
      // Distinct routes on purpose: with the default empty ones the config is
      // invalid anyway, so route validation throws first and this passes with
      // the namespace check deleted.
      expect(
        () => ShellConfig.fromModules(
          appName: 'Test',
          lightTheme: _testTheme(),
          initialRoute: '/a',
          modules: [
            _TestModule(namespace: 'same', routes: [_route('/a')]),
            _TestModule(namespace: 'same', routes: [_route('/b')]),
          ],
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('Duplicate AppModule namespace'),
          ),
        ),
      );
    });

    test('empty namespace skips uniqueness check', () async {
      // Should not throw even though both modules have empty namespace.
      ShellConfig.fromModules(
        appName: 'Test',
        lightTheme: _testTheme(),
        modules: [
          _TestModule(
            routes: [
              GoRoute(path: '/', builder: (_, __) => const SizedBox()),
            ],
          ),
          _TestModule(),
        ],
      );
    });

    test('onDispose is called in reverse registration order', () async {
      final log = <String>[];

      final config = ShellConfig.fromModules(
        appName: 'Test',
        lightTheme: _testTheme(),
        modules: [
          _TestModule(
            routes: [GoRoute(path: '/', builder: (_, __) => const SizedBox())],
          ),
          _LifecycleModule('a', log),
          _LifecycleModule('b', log),
        ],
      );

      await config.dispose();
      expect(log, ['dispose:b', 'dispose:a']);
    });

    testWidgets(
      'widget unmount does not trigger module onDispose',
      (tester) async {
        final log = <String>[];

        final config = ShellConfig.fromModules(
          appName: 'Test',
          lightTheme: _testTheme(),
          modules: [
            _TestModule(
              routes: [
                GoRoute(path: '/', builder: (_, __) => const SizedBox()),
              ],
            ),
            _LifecycleModule('x', log),
          ],
        );

        await tester.pumpWidget(SoliplexShell(config: config));
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();

        expect(
          log,
          isEmpty,
          reason: 'widget unmount must not dispose modules',
        );

        await config.dispose();
        expect(
          log,
          ['dispose:x'],
          reason: 'explicit caller dispose must fire onDispose',
        );
      },
    );
  });
}

class _LifecycleModule extends AppModule {
  _LifecycleModule(this._name, this._log);

  final String _name;
  final List<String> _log;

  @override
  String get namespace => _name;

  @override
  ModuleRoutes build() => const ModuleRoutes();

  @override
  Future<void> onDispose() async => _log.add('dispose:$_name');
}
