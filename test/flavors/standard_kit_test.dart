import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_frontend/soliplex_frontend.dart';
import 'package:soliplex_frontend/src/core/inactivity/inactivity_provider.dart';
import 'package:soliplex_frontend/src/core/inactivity/last_activity.dart';
import 'package:soliplex_frontend/src/core/routes.dart';
import 'package:soliplex_frontend/src/modules/auth/auth_module.dart';
import 'package:soliplex_frontend/src/modules/auth/auth_tokens.dart';
import 'package:soliplex_frontend/src/modules/auth/platform/callback_params.dart';
import 'package:soliplex_frontend/src/modules/auth/server_storage.dart';
import 'package:soliplex_frontend/src/modules/lobby/lobby_module.dart';
import 'package:soliplex_frontend/src/modules/preferences/preferences_module.dart';
import 'package:soliplex_frontend/src/modules/room/file_sort.dart';
import 'package:soliplex_frontend/src/modules/room/room_module.dart';
import 'package:soliplex_frontend/src/stores/stores_module.dart';

import '../helpers/fakes.dart';
import 'platform_mocks.dart';

/// Answers every run with a reply that finishes, so the next turn has a parent.
class _ReplyingAgUiStreamClient extends RecordingAgUiStreamClient {
  @override
  Stream<DecodeOutcome> runAgent(
    String endpoint,
    SimpleRunAgentInput input, {
    CancelToken? cancelToken,
    ResumePolicy? resumePolicy,
    void Function(ReconnectStatus)? onReconnectStatus,
  }) {
    inputs.add(input);
    final messageId = 'reply-${inputs.length}';
    return Stream.fromIterable([
      for (final event in <BaseEvent>[
        TextMessageStartEvent(messageId: messageId),
        TextMessageContentEvent(messageId: messageId, delta: 'Hello'),
        TextMessageEndEvent(messageId: messageId),
        const RunFinishedEvent(threadId: 'thread-1', runId: 'run-1'),
      ])
        DecodedEvent(event, const {}),
    ]);
  }
}

/// How many messages [kit] sends with each of two turns in one thread.
Future<List<int>> _messagesPerTurn(StandardKit kit) async {
  final api = FakeSoliplexApi()
    ..nextCreateThread = (
      ThreadInfo(id: 'thread-1', roomId: 'room-1', createdAt: DateTime(2026)),
      <String, dynamic>{},
    )
    ..nextCreateRun =
        RunInfo(id: 'run-1', threadId: 'thread-1', createdAt: DateTime(2026));
  final stream = _ReplyingAgUiStreamClient();
  final runtime =
      kit.modules.whereType<RoomAppModule>().single.runtimeManager.getRuntime(
            ServerConnection(
              serverId: 'server-1',
              api: api,
              agUiStreamClient: stream,
            ),
          );
  final first =
      await runtime.spawn(roomId: 'room-1', prompt: [const TextPart('One')]);
  await first.result;
  final second = await runtime.spawn(
    roomId: 'room-1',
    threadId: 'thread-1',
    prompt: [const TextPart('Two')],
  );
  await second.result;
  return [for (final input in stream.inputs) input.messages!.length];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  installPlatformMocks();

  test('buildStandardKit returns the coherent standard set', () async {
    final kit = await buildStandardKit(identity: AppIdentity.soliplex);

    final namespaces = kit.modules.map((m) => m.namespace).toList();
    expect(
      namespaces,
      [
        'diagnostics',
        'auth',
        'stores',
        'lobby',
        'room',
        'quiz',
        'versions',
        'preferences',
      ],
      reason: 'the standard composition, in registration order',
    );
    expect(kit.initialRoute, AppRoutes.home);
  });

  test('lobby and room share the stores module\'s instances', () async {
    final kit = await buildStandardKit(identity: AppIdentity.soliplex);
    final stores = kit.modules.whereType<StoresAppModule>().single;
    final lobby = kit.modules.whereType<LobbyAppModule>().single;
    final room = kit.modules.whereType<RoomAppModule>().single;

    expect(lobby.registry, same(stores.registry));
    expect(room.registry, same(stores.registry));
    expect(lobby.roomReadMarkers, same(stores.roomReadMarkers));
    expect(room.roomReadMarkers, same(stores.roomReadMarkers));
    expect(lobby.serverReadMarkers, same(stores.serverReadMarkers));
    expect(room.serverReadMarkers, same(stores.serverReadMarkers));
    expect(room.documentSelections, same(stores.documentSelections));
    expect(room.databaseSelections, same(stores.databaseSelections));
  });

  test('initialRoute is the auth callback when callback params are present',
      () async {
    final kit = await buildStandardKit(
      identity: AppIdentity.soliplex,
      callbackParams: WebCallbackSuccess(accessToken: 'x'),
    );

    expect(kit.initialRoute, AppRoutes.authCallback);
  });

  test('initialRoute is the lobby when a restored server authenticates',
      () async {
    // A returning user with a stored no-auth server floors the session to
    // Authenticated, so boot lands on the lobby, not the home/login screen.
    // The has-launched flag keeps the fresh-install sweep from clearing it.
    SharedPreferences.setMockInitialValues({'soliplex_has_launched': true});
    seedSecureStorage({
      'soliplex_server_local': jsonEncode(
        KnownServer(
          serverUrl: Uri.parse('http://localhost:8000'),
          requiresAuth: false,
        ).toJson(),
      ),
    });

    final kit = await buildStandardKit(identity: AppIdentity.soliplex);

    expect(kit.initialRoute, AppRoutes.lobby);
  });

  group('a stored session', () {
    const serverId = 'https://api.example.com';
    late Map<String, String> stored;

    Future<StandardKit> start({
      Duration? idle,
      bool limitEnabled = true,
      Future<void>? writesHeldUntil,
    }) async {
      SharedPreferences.setMockInitialValues({
        'soliplex_has_launched': true,
        if (idle != null)
          LastActivity.storageKey:
              DateTime.now().subtract(idle).millisecondsSinceEpoch,
      });
      stored = {
        'soliplex_server_$serverId': jsonEncode(
          AuthenticatedServer(
            serverUrl: Uri.parse(serverId),
            provider: const OidcProvider(
              discoveryUrl:
                  'https://sso.example.com/.well-known/openid-configuration',
              clientId: 'soliplex',
            ),
            tokens: AuthTokens(
              accessToken: 'stored-access',
              refreshToken: 'stored-refresh',
              // An expired access token is stored like any other.
              expiresAt: DateTime.now().subtract(const Duration(hours: 1)),
            ),
          ).toJson(),
        ),
      };
      seedSecureStorage(stored, writesHeldUntil: writesHeldUntil);
      return limitEnabled
          ? buildStandardKit(identity: AppIdentity.soliplex)
          : buildStandardKit(
              identity: AppIdentity.soliplex,
              inactivityWarningDuration: Duration.zero,
              inactivityGraceDuration: Duration.zero,
            );
    }

    Future<void> expectSignedOut(StandardKit kit) async {
      expect(
        kit.serverManager.servers.value[serverId]!.auth.session.value,
        isA<NoSession>(),
      );
      expect(kit.initialRoute, AppRoutes.home);
      expect(stored.keys, ['soliplex_server_$serverId']);
      expect(stored.values.single, isNot(contains('stored-')));
      expect(
        await LocalInactivityLogoutFlagStorage().isMarked(serverId),
        isTrue,
      );
    }

    test('is signed out at startup past the inactivity limit', () async {
      await expectSignedOut(await start(idle: const Duration(minutes: 15)));
    });

    test('is signed out at startup with no known activity time', () async {
      await expectSignedOut(await start());
    });

    test('holds the start until its tokens are removed', () async {
      final writes = Completer<void>();
      var started = false;
      final starting = start(writesHeldUntil: writes.future)
          .whenComplete(() => started = true);
      await pumpEventQueue();
      expect(started, isFalse);

      writes.complete();
      await starting;
      expect(stored.values.single, isNot(contains('stored-')));
    });

    test('keeps the time that is left after a restart', () async {
      final kit = await start(idle: const Duration(minutes: 12));
      final container = ProviderContainer(
        overrides: [
          ...kit.modules.whereType<AuthAppModule>().single.build().overrides,
          inactivityConfigProvider.overrideWithValue(kit.inactivity),
        ],
      );
      addTearDown(container.dispose);

      final monitor = container.read(inactivityMonitorProvider)!;

      expect(monitor.warningVisible.value, isTrue);
    });

    test('is restored at startup when the inactivity limit is off', () async {
      final kit = await start(limitEnabled: false);

      expect(kit.serverManager.servers.value[serverId]!.isConnected, isTrue);
      expect(stored.values.single, contains('stored-refresh'));
    });
  });

  test('with the mode stored on, restored servers are looked up at startup',
      () async {
    // Before any room opens, so a first message seldom goes out before its
    // server's profile is known.
    SharedPreferences.setMockInitialValues({
      'soliplex_has_launched': true,
      'soliplex_low_bandwidth_mode': true,
    });
    seedSecureStorage({
      'soliplex_server_local': jsonEncode(
        KnownServer(
          serverUrl: Uri.parse('http://localhost:8000'),
          requiresAuth: false,
        ).toJson(),
      ),
    });

    final kit = await buildStandardKit(identity: AppIdentity.soliplex);

    final preference =
        kit.modules.whereType<PreferencesAppModule>().single.preference;
    expect(kit.serverManager.servers.value, isNotEmpty);
    expect(
      preference.checkingServers.value,
      kit.serverManager.servers.value.keys.toSet(),
    );
  });

  test('the room module starts with the stored file sort', () async {
    SharedPreferences.setMockInitialValues({
      'soliplex_has_launched': true,
      'soliplex_file_sort': 'smallestFirst',
    });

    final kit = await buildStandardKit(identity: AppIdentity.soliplex);

    final room = kit.modules.whereType<RoomAppModule>().single;
    expect(room.fileSort.sort.value, FileSort.smallestFirst);
  });

  test('the room module starts with the stored thread sidebar choice',
      () async {
    SharedPreferences.setMockInitialValues({
      'soliplex_has_launched': true,
      'soliplex_thread_sidebar_hidden': true,
    });

    final kit = await buildStandardKit(identity: AppIdentity.soliplex);

    final room = kit.modules.whereType<RoomAppModule>().single;
    expect(room.threadSidebarHidden.isOn.value, isTrue);
  });

  test('signedOutLandingPath never displaces the auth callback', () async {
    // Winning here would boot past a captured OIDC callback and break sign-in.
    final kit = await buildStandardKit(
      identity: AppIdentity.soliplex,
      callbackParams: WebCallbackSuccess(accessToken: 'x'),
      signedOutLandingPath: '/welcome',
    );

    expect(kit.initialRoute, AppRoutes.authCallback);
  });

  test('signedOutLandingPath never displaces the lobby', () async {
    SharedPreferences.setMockInitialValues({'soliplex_has_launched': true});
    seedSecureStorage({
      'soliplex_server_local': jsonEncode(
        KnownServer(
          serverUrl: Uri.parse('http://localhost:8000'),
          requiresAuth: false,
        ).toJson(),
      ),
    });

    final kit = await buildStandardKit(
      identity: AppIdentity.soliplex,
      signedOutLandingPath: '/welcome',
    );

    expect(kit.initialRoute, AppRoutes.lobby);
  });

  test('enableDocumentFilter is forwarded to the room module', () async {
    final off = await buildStandardKit(
      identity: AppIdentity.soliplex,
      enableDocumentFilter: false,
    );
    final on = await buildStandardKit(identity: AppIdentity.soliplex);

    expect(
      off.modules.whereType<RoomAppModule>().single.enableDocumentFilter,
      isFalse,
    );
    expect(
      on.modules.whereType<RoomAppModule>().single.enableDocumentFilter,
      isTrue,
    );
  });

  test("runs ask for the server's message profile when the stored mode is on",
      () async {
    SharedPreferences.setMockInitialValues({
      'soliplex_low_bandwidth_mode': true,
    });
    final kit = await buildStandardKit(identity: AppIdentity.soliplex);
    final api = FakeSoliplexApi()
      ..nextCreateThread = (
        ThreadInfo(id: 'thread-1', roomId: 'room-1', createdAt: DateTime(2026)),
        <String, dynamic>{},
      )
      ..nextCreateRun =
          RunInfo(id: 'run-1', threadId: 'thread-1', createdAt: DateTime(2026))
      ..sseDeliveryProfiles = const [
        SseDeliveryProfile(name: 'low_latency', strategy: 'bounded'),
        SseDeliveryProfile(name: 'low_bandwidth', strategy: 'message'),
      ];
    final stream = RecordingAgUiStreamClient();
    final connection = ServerConnection(
      serverId: 'server-1',
      api: api,
      agUiStreamClient: stream,
    );
    await kit.modules
        .whereType<PreferencesAppModule>()
        .single
        .preference
        .checkServers([connection]);
    final runtime = kit.modules
        .whereType<RoomAppModule>()
        .single
        .runtimeManager
        .getRuntime(connection);

    final session =
        await runtime.spawn(roomId: 'room-1', prompt: [const TextPart('Hi')]);
    await session.result;

    expect(stream.inputs.single.toJson()['forwardedProps'], {
      'agui_sse_delivery': 'low_bandwidth',
    });
  });

  test('a send carries only the new messages by default', () async {
    SharedPreferences.setMockInitialValues({});
    final kit = await buildStandardKit(identity: AppIdentity.soliplex);

    expect(await _messagesPerTurn(kit), [1, 1]);
  });

  test('full history turned on in the preferences is sent after a restart',
      () async {
    SharedPreferences.setMockInitialValues({});
    final kit = await buildStandardKit(identity: AppIdentity.soliplex);
    await kit.modules
        .whereType<PreferencesAppModule>()
        .single
        .sendFullHistory
        .set(true);

    final restarted = await buildStandardKit(identity: AppIdentity.soliplex);

    // The first question, its reply and the second question.
    expect(await _messagesPerTurn(kit), [1, 3]);
    expect(await _messagesPerTurn(restarted), [1, 3]);
  });
}
