import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_frontend/src/modules/auth/auth_session.dart';
import 'package:soliplex_frontend/src/modules/auth/server_manager.dart';
import 'package:soliplex_frontend/src/stores/lobby_read_markers.dart';
import 'package:soliplex_frontend/src/modules/room/agent_runtime_manager.dart';
import 'package:soliplex_frontend/src/modules/room/file_sort_preference.dart';
import 'package:soliplex_frontend/src/modules/room/file_source.dart';
import 'package:soliplex_frontend/src/modules/room/message_expansions.dart';
import 'package:soliplex_frontend/src/modules/room/room_module.dart';
import 'package:soliplex_frontend/src/modules/room/room_providers.dart';
import 'package:soliplex_frontend/src/modules/room/ui/room_info_screen.dart';
import 'package:soliplex_frontend/src/modules/room/ui/room_screen.dart';
import 'package:soliplex_frontend/src/stores/database_selections.dart';
import 'package:soliplex_frontend/src/stores/document_selections.dart';
import 'package:soliplex_frontend/src/stores/run_registry.dart';

import '../../helpers/fakes.dart';
import '../../helpers/route_change.dart';

ServerManager _createManager() => ServerManager(
      authFactory: () => AuthSession(refreshService: FakeTokenRefreshService()),
      clientFactory: ({getToken, tokenRefresher}) => FakeHttpClient(),
      storage: InMemoryServerStorage(),
    );

void main() {
  late AgentRuntimeManager runtimeManager;
  late RunRegistry registry;
  late RoomAppModule module;

  setUp(() {
    runtimeManager = AgentRuntimeManager(
      platform: TestPlatformConstraints(),
      toolRegistryResolver: (_) async => const ToolRegistry(),
      logger: testLogger(),
      forwardedPropsFor: (_) => () => const {},
      sendFullHistory: () => false,
      servers: emptyServers(),
    );
    registry = RunRegistry(servers: emptyServers());
    module = RoomAppModule(
      serverManager: _createManager(),
      runtimeManager: runtimeManager,
      registry: registry,
      roomReadMarkers: RoomReadMarkers(),
      serverReadMarkers: ServerReadMarkers(),
      documentSelections: DocumentSelections(),
      databaseSelections: DatabaseSelections(),
      appName: 'Soliplex',
      fileSort: FileSortPreference(),
      threadSidebarHidden: testStoredFlag(),
    );
  });

  tearDown(() async {
    await module.onDispose();
    // The registry is owned by StoresAppModule, not the room module.
    registry.dispose();
  });

  test('contributes room routes', () {
    final contribution = module.build();
    final paths =
        contribution.routes.whereType<GoRoute>().map((r) => r.path).toList();
    expect(paths, contains('/room/:serverAlias/:roomId'));
    expect(paths, contains('/room/:serverAlias/:roomId/thread/:threadId'));
  });

  test('contributes room info route before thread route', () {
    final contribution = module.build();
    final paths =
        contribution.routes.whereType<GoRoute>().map((r) => r.path).toList();
    expect(paths, contains('/room/:serverAlias/:roomId/info'));

    final infoIndex = paths.indexOf('/room/:serverAlias/:roomId/info');
    final threadIndex =
        paths.indexOf('/room/:serverAlias/:roomId/thread/:threadId');
    expect(infoIndex, lessThan(threadIndex),
        reason:
            '/info must precede /:threadId to avoid eager parameter matching');
  });

  test('overrides messageExpansionsProvider so reads succeed', () {
    final contribution = module.build();

    // Resolving the provider through the module's overrides must not
    // throw — the default provider throws StateError.
    final container = ProviderContainer(overrides: contribution.overrides);
    addTearDown(container.dispose);
    expect(
      container.read(messageExpansionsProvider),
      isA<MessageExpansions>(),
    );
  });

  // The compiler checks only that each screen gets a preference, not that
  // both get the module's: a second one would split the choice in two.
  testWidgets('the room and room info screens share its file sort',
      (tester) async {
    final serverManager = _createManager();
    final shared = RoomAppModule(
      serverManager: serverManager,
      runtimeManager: runtimeManager,
      registry: registry,
      roomReadMarkers: RoomReadMarkers(),
      serverReadMarkers: ServerReadMarkers(),
      documentSelections: DocumentSelections(),
      databaseSelections: DatabaseSelections(),
      appName: 'Soliplex',
      fileSort: FileSortPreference(),
      threadSidebarHidden: testStoredFlag(),
    );
    addTearDown(shared.onDispose);
    serverManager.addServer(
      serverId: 'srv-1',
      serverUrl: Uri.parse('https://example.test'),
      requiresAuth: false,
      alias: 'srv',
    );
    final router = GoRouter(
      initialLocation: '/room/srv/room-1',
      routes: shared.build().routes,
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pump();

    expect(
      tester.widget<RoomScreen>(find.byType(RoomScreen)).fileSort,
      same(shared.fileSort),
    );

    router.go('/room/srv/room-1/info');
    await tester.pump();

    expect(
      tester.widget<RoomInfoScreen>(find.byType(RoomInfoScreen)).fileSort,
      same(shared.fileSort),
    );
  });

  testWidgets('disposing it disposes its upload and download registries',
      (tester) async {
    final serverManager = _createManager();
    final disposing = RoomAppModule(
      serverManager: serverManager,
      runtimeManager: AgentRuntimeManager(
        platform: TestPlatformConstraints(),
        toolRegistryResolver: (_) async => const ToolRegistry(),
        logger: testLogger(),
        forwardedPropsFor: (_) => () => const {},
        sendFullHistory: () => false,
        servers: emptyServers(),
      ),
      registry: registry,
      roomReadMarkers: RoomReadMarkers(),
      serverReadMarkers: ServerReadMarkers(),
      documentSelections: DocumentSelections(),
      databaseSelections: DatabaseSelections(),
      appName: 'Soliplex',
      fileSort: FileSortPreference(),
      threadSidebarHidden: testStoredFlag(),
    );
    serverManager.addServer(
      serverId: 'srv-1',
      serverUrl: Uri.parse('https://example.test'),
      requiresAuth: false,
      alias: 'srv',
    );
    final router = GoRouter(
      initialLocation: '/room/srv/room-1',
      routes: disposing.build().routes,
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pump();
    final screen = tester.widget<RoomScreen>(find.byType(RoomScreen));
    await tester.pumpWidget(const SizedBox());

    await disposing.onDispose();

    final entry = serverManager.servers.value['srv-1']!;
    expect(
      () => screen.uploadRegistry.trackerFor(entry: entry, roomId: 'room-1'),
      throwsStateError,
    );
    expect(
      () => screen.downloadRegistry.downloadsFor(
        entry: entry,
        source: const WorkspaceFileSource(roomId: 'room-1', threadId: 't'),
      ),
      throwsStateError,
    );
  });

  // The module is the only production site that supplies `appName` to the room
  // screen, and the compiler enforces only that it is supplied, not that the
  // module's own name is what reaches it. Every fixture in this repo is named
  // "Soliplex", so a hardcoded literal here is indistinguishable from a
  // correct forward in any build this repo can run — it surfaces only in a
  // fork, which is the audience the name exists for. Hence a distinctive name.
  testWidgets('forwards its app name to the disclaimer under the composer',
      (tester) async {
    final serverManager = _createManager();
    final forkModule = RoomAppModule(
      serverManager: serverManager,
      runtimeManager: runtimeManager,
      registry: registry,
      roomReadMarkers: RoomReadMarkers(),
      serverReadMarkers: ServerReadMarkers(),
      documentSelections: DocumentSelections(),
      databaseSelections: DatabaseSelections(),
      appName: 'Acme',
      fileSort: FileSortPreference(),
      threadSidebarHidden: testStoredFlag(),
    );
    addTearDown(forkModule.onDispose);
    // requiresAuth: false makes the entry connected on arrival, which is what
    // the routes' requireConnectedServer redirect demands.
    serverManager.addServer(
      serverId: 'srv-1',
      serverUrl: Uri.parse('https://example.test'),
      requiresAuth: false,
      alias: 'srv',
    );

    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: GoRouter(
          initialLocation: '/room/srv/room-1',
          routes: forkModule.build().routes,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Acme is AI and can make mistakes.'), findsOneWidget);
  });

  group('a route change', () {
    late ServerManager serverManager;
    late RoomAppModule routed;

    setUp(() {
      serverManager = _createManager()
        ..addServer(
          serverId: 'srv-1',
          serverUrl: Uri.parse('https://example.test'),
          requiresAuth: false,
          alias: 'srv',
        );
      routed = RoomAppModule(
        serverManager: serverManager,
        runtimeManager: runtimeManager,
        registry: registry,
        roomReadMarkers: RoomReadMarkers(),
        serverReadMarkers: ServerReadMarkers(),
        documentSelections: DocumentSelections(),
        databaseSelections: DatabaseSelections(),
        appName: 'Soliplex',
        fileSort: FileSortPreference(),
        threadSidebarHidden: testStoredFlag(),
      );
    });

    tearDown(() => routed.onDispose());

    Future<GoRouter> pumpAt(WidgetTester tester, String location) async {
      final router = GoRouter(
        initialLocation: location,
        routes: [...routed.build().routes, awayRoute()],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pump();
      return router;
    }

    for (final (from, to) in const [
      ('/room/srv/room-1', '/away'),
      ('/room/srv/room-1/info', '/room/srv/room-2/info'),
    ]) {
      testWidgets('from $from to $to closes a dialog', (tester) async {
        final router = await pumpAt(tester, from);

        await expectRouteChangeClosesDialog(tester, router, to: to);
      });
    }

    // The room and thread routes share one page key, so the room screen keeps
    // its State across them.
    testWidgets('between the room and its threads keeps the room screen',
        (tester) async {
      final router = await pumpAt(tester, '/room/srv/room-1');
      final state = tester.state(find.byType(RoomScreen));

      router.go('/room/srv/room-1/thread/thread-1');
      await tester.pump();
      expect(tester.state(find.byType(RoomScreen)), same(state));

      router.go('/room/srv/room-1/thread/thread-2');
      await tester.pump();
      expect(tester.state(find.byType(RoomScreen)), same(state));
    });
  });
}
