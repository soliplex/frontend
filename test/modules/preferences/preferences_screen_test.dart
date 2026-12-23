import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_design/soliplex_design.dart';
import 'package:soliplex_frontend/src/core/stored_flag.dart';
import 'package:soliplex_frontend/src/modules/auth/server_entry.dart';
import 'package:soliplex_frontend/src/modules/preferences/bandwidth_preference.dart';
import 'package:soliplex_frontend/src/modules/preferences/preferences_screen.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../../helpers/fakes.dart';
import '../../helpers/test_server_entry.dart';

Future<void> _pump(
  WidgetTester tester,
  BandwidthPreference preference, {
  StoredFlag? sendFullHistory,
  List<ServerEntry> servers = const [],
  // A check in flight spins forever, so a test watching one cannot settle.
  bool settle = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: lowerBrandTheme(const BrandTheme.soliplex(), Brightness.light),
      home: PreferencesScreen(
        appName: 'Acme',
        preference: preference,
        sendFullHistory: sendFullHistory ?? testStoredFlag(),
        servers: Signal({for (final s in servers) s.serverId: s}),
      ),
    ),
  );
  settle ? await tester.pumpAndSettle() : await tester.pump();
}

ServerEntry _server(String name, FakeSoliplexApi api) => createTestServerEntry(
      serverId: 'https://$name.example',
      name: name,
      api: api,
    );

/// A preference loaded with low bandwidth mode on.
Future<BandwidthPreference> _on(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({'soliplex_low_bandwidth_mode': true});
  final preference = BandwidthPreference();
  await tester.runAsync(preference.load);
  return preference;
}

Iterable<LogRecord> Function() _captureWarnings() {
  final sink = MemorySink();
  LogManager.instance.addSink(sink);
  addTearDown(() => LogManager.instance.removeSink(sink));
  return () => sink.records.where(
        (r) =>
            r.level == LogLevel.warning &&
            r.loggerName == 'soliplex.bandwidth_preference',
      );
}

const _messageProfile =
    SseDeliveryProfile(name: 'low_bandwidth', strategy: 'message');
const _boundedProfile =
    SseDeliveryProfile(name: 'low_latency', strategy: 'bounded');

const _lowBandwidth = 'Low bandwidth mode';
const _fullHistory = 'Send full message history';

/// The banner saying the last change to [setting] was not saved.
Finder _unsaved(String setting) => find.text(
      'Couldn\'t save "$setting". The change applies until the app restarts.',
    );

Finder _switch(String setting) => find.widgetWithText(SwitchListTile, setting);

/// A full history flag that cannot be saved.
StoredFlag _unsavableFullHistory() => StoredFlag(
      key: 'full_history',
      label: 'full history',
      logger: testLogger(),
      prefsFactory: _unavailable,
    );

/// Captures the error records of the test.
Iterable<LogRecord> Function() _captureErrors() {
  final sink = MemorySink();
  LogManager.instance.addSink(sink);
  addTearDown(() => LogManager.instance.removeSink(sink));
  return () => sink.records.where((r) => r.level == LogLevel.error);
}

Future<SharedPreferences> _unavailable() =>
    Future.error(StateError('prefs unavailable'));

Future<void> _toggle(
  WidgetTester tester, [
  String setting = _lowBandwidth,
]) async {
  await tester.tap(_switch(setting));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('tapping the switch turns low bandwidth on', (tester) async {
    final preference = BandwidthPreference();
    await tester.runAsync(preference.load);
    await _pump(tester, preference);

    await _toggle(tester);

    expect(
      tester.widget<SwitchListTile>(_switch(_lowBandwidth)).value,
      isTrue,
    );
    expect(_unsaved(_lowBandwidth), findsNothing);
  });

  testWidgets('an unsaved change shows the banner', (tester) async {
    final errors = _captureErrors();
    await _pump(tester, BandwidthPreference(prefsFactory: _unavailable));

    await _toggle(tester);

    expect(_unsaved(_lowBandwidth), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(errors(), hasLength(1));
  });

  testWidgets('a later successful save clears the banner', (tester) async {
    final errors = _captureErrors();
    var failing = true;
    await _pump(
      tester,
      BandwidthPreference(
        prefsFactory: () =>
            failing ? _unavailable() : SharedPreferences.getInstance(),
      ),
    );
    await _toggle(tester);
    failing = false;

    await _toggle(tester);

    expect(_unsaved(_lowBandwidth), findsNothing);
    expect(errors(), hasLength(1));
  });

  testWidgets('dismissing hides the banner', (tester) async {
    final errors = _captureErrors();
    await _pump(tester, BandwidthPreference(prefsFactory: _unavailable));
    await _toggle(tester);

    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pumpAndSettle();

    expect(_unsaved(_lowBandwidth), findsNothing);
    expect(errors(), hasLength(1));
  });

  testWidgets('tapping the full history switch stores it', (tester) async {
    await _pump(tester, BandwidthPreference());

    await _toggle(tester, _fullHistory);

    expect(
      tester.widget<SwitchListTile>(_switch(_fullHistory)).value,
      isTrue,
    );
    expect(
      tester.widget<SwitchListTile>(_switch(_lowBandwidth)).value,
      isFalse,
    );
    final restarted = testStoredFlag();
    await tester.runAsync(restarted.load);
    expect(restarted.isOn.value, isTrue);
  });

  testWidgets('saving one setting leaves the other\'s banner up',
      (tester) async {
    final errors = _captureErrors();
    await _pump(
      tester,
      BandwidthPreference(),
      sendFullHistory: _unsavableFullHistory(),
    );
    await _toggle(tester, _fullHistory);

    await _toggle(tester);

    expect(_unsaved(_fullHistory), findsOneWidget);
    expect(_unsaved(_lowBandwidth), findsNothing);
    expect(errors(), hasLength(1));
  });

  testWidgets('dismissing one banner leaves the other', (tester) async {
    final errors = _captureErrors();
    await _pump(
      tester,
      BandwidthPreference(prefsFactory: _unavailable),
      sendFullHistory: _unsavableFullHistory(),
    );
    await _toggle(tester);
    await _toggle(tester, _fullHistory);

    await tester.tap(find.byTooltip('Dismiss').first);
    await tester.pumpAndSettle();

    expect(_unsaved(_lowBandwidth), findsNothing);
    expect(_unsaved(_fullHistory), findsOneWidget);
    expect(errors(), hasLength(2));
  });

  testWidgets('with the mode on, names the servers that do not offer it',
      (tester) async {
    final warnings = _captureWarnings();
    final preference = await _on(tester);

    await _pump(
      tester,
      preference,
      servers: [
        _server('Alpha',
            FakeSoliplexApi()..sseDeliveryProfiles = [_messageProfile]),
        _server(
            'Beta', FakeSoliplexApi()..sseDeliveryProfiles = [_boundedProfile]),
      ],
    );

    expect(find.text('Not available on: Beta'), findsOneWidget);
    expect(find.textContaining('Alpha'), findsNothing);
    expect(warnings(), hasLength(1));
  });

  testWidgets('a server that could not be checked is listed apart',
      (tester) async {
    final warnings = _captureWarnings();
    final preference = await _on(tester);

    await _pump(
      tester,
      preference,
      servers: [
        _server(
          'Gamma',
          FakeSoliplexApi()
            ..nextSseDeliveryProfilesError =
                const NetworkException(message: 'Connection refused'),
        ),
      ],
    );

    expect(find.text("Couldn't check: Gamma"), findsOneWidget);
    expect(find.textContaining('Not available on'), findsNothing);
    expect(warnings(), hasLength(1));
  });

  testWidgets('says so while the servers are being checked', (tester) async {
    final preference = await _on(tester);
    final held = Completer<void>();
    final api = FakeSoliplexApi()
      ..sseDeliveryProfiles = [_messageProfile]
      ..sseDeliveryProfilesGate = held;

    await _pump(
      tester,
      preference,
      servers: [_server('Alpha', api)],
      settle: false,
    );
    expect(find.text('Checking servers…'), findsOneWidget);

    held.complete();
    await tester.pumpAndSettle();
    expect(find.text('Checking servers…'), findsNothing);
  });

  testWidgets('opening the page while the mode is off checks nothing',
      (tester) async {
    final preference = BandwidthPreference();
    await tester.runAsync(preference.load);
    final api = FakeSoliplexApi()..sseDeliveryProfiles = [_boundedProfile];

    await _pump(tester, preference, servers: [_server('Beta', api)]);

    expect(api.sseDeliveryProfilesCallCount, 0);
  });

  testWidgets('turning the mode off hides the list', (tester) async {
    final warnings = _captureWarnings();
    final preference = await _on(tester);
    await _pump(
      tester,
      preference,
      servers: [
        _server(
            'Beta', FakeSoliplexApi()..sseDeliveryProfiles = [_boundedProfile]),
      ],
    );
    expect(find.text('Not available on: Beta'), findsOneWidget);

    await _toggle(tester);

    expect(find.textContaining('Not available on'), findsNothing);
    expect(warnings(), hasLength(1));
  });
}
