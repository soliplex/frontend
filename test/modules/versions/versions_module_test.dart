import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:soliplex_client/soliplex_client.dart';
import 'package:soliplex_frontend/src/modules/auth/auth_session.dart';
import 'package:soliplex_frontend/src/modules/auth/server_manager.dart';
import 'package:soliplex_frontend/src/modules/versions/versions_module.dart';

import '../../helpers/fakes.dart';
import '../../helpers/route_change.dart';

void main() {
  for (final (from, to) in const [
    ('/versions', '/away'),
    ('/versions/server/srv', '/versions/server/srv2'),
  ]) {
    testWidgets('a route change from $from to $to closes a dialog',
        (tester) async {
      final serverManager = ServerManager(
        authFactory: () =>
            AuthSession(refreshService: FakeTokenRefreshService()),
        clientFactory: ({getToken, tokenRefresher}) => FakeHttpClient(),
        storage: InMemoryServerStorage(),
      )
        ..addServer(
          serverId: 'srv-1',
          serverUrl: Uri.parse('https://example.test'),
          requiresAuth: false,
          alias: 'srv',
        )
        ..addServer(
          serverId: 'srv-2',
          serverUrl: Uri.parse('https://two.example.test'),
          requiresAuth: false,
          alias: 'srv2',
        );
      final module = VersionsAppModule(
        appName: 'Acme',
        serverManager: serverManager,
        versionLoader: () => Completer<String>().future,
        versionFetcher: (_) => Completer<BackendVersionInfo>().future,
      );
      final router = GoRouter(
        initialLocation: from,
        routes: [...module.build().routes, awayRoute()],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pump();

      await expectRouteChangeClosesDialog(tester, router, to: to);
    });
  }
}
