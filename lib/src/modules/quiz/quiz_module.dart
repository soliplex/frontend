import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_module.dart';
import '../../core/page_key.dart';
import '../auth/require_connected_server.dart';
import '../auth/server_manager.dart';
import 'ui/quiz_screen.dart';

class QuizAppModule extends AppModule {
  QuizAppModule({required this.serverManager});

  final ServerManager serverManager;

  @override
  String get namespace => 'quiz';

  @override
  ModuleRoutes build() => ModuleRoutes(
        routes: [
          GoRoute(
            path: '/room/:serverAlias/:roomId/quiz/:quizId',
            redirect: (context, state) => requireConnectedServer(
              serverManager,
              state.pathParameters['serverAlias'],
            ),
            pageBuilder: (context, state) {
              final alias = state.pathParameters['serverAlias']!;
              final entry = serverManager.entryByAlias(alias);
              if (entry == null || !entry.isConnected) {
                return NoTransitionPage(
                  key: locationPageKey(state),
                  child: const SizedBox.shrink(),
                );
              }
              return NoTransitionPage(
                key: locationPageKey(state),
                child: QuizScreen(
                  serverEntry: entry,
                  roomId: state.pathParameters['roomId']!,
                  quizId: state.pathParameters['quizId']!,
                  returnRoute: state.uri.queryParameters['from'],
                ),
              );
            },
          ),
        ],
      );
}
