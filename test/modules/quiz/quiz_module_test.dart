import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:soliplex_frontend/src/modules/auth/auth_session.dart';
import 'package:soliplex_frontend/src/modules/auth/server_manager.dart';
import 'package:soliplex_frontend/src/modules/quiz/quiz_module.dart';

import '../../helpers/fakes.dart';
import '../../helpers/route_change.dart';

void main() {
  testWidgets('moving to another quiz closes a dialog over the quiz',
      (tester) async {
    final serverManager = ServerManager(
      authFactory: () => AuthSession(refreshService: FakeTokenRefreshService()),
      clientFactory: ({getToken, tokenRefresher}) => FakeHttpClient(),
      storage: InMemoryServerStorage(),
    )..addServer(
        serverId: 'srv-1',
        serverUrl: Uri.parse('https://example.test'),
        requiresAuth: false,
        alias: 'srv',
      );
    final router = GoRouter(
      initialLocation: '/room/srv/room-1/quiz/quiz-1',
      routes: [
        ...QuizAppModule(serverManager: serverManager).build().routes,
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pump();

    await expectRouteChangeClosesDialog(
      tester,
      router,
      to: '/room/srv/room-1/quiz/quiz-2',
    );
  });
}
