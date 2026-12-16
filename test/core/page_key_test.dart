import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:soliplex_frontend/src/core/page_key.dart';

void main() {
  GoRouter router() => GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, __) => const Text('home')),
          GoRoute(
            path: '/item/:id',
            pageBuilder: (_, state) => NoTransitionPage(
              key: locationPageKey(state),
              child: Text('item ${state.pathParameters['id']}'),
            ),
          ),
        ],
      );

  testWidgets('a location pushed twice is two pages', (tester) async {
    final r = router();
    addTearDown(r.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: r));

    r.push('/item/1');
    await tester.pumpAndSettle();
    r.push('/item/1');
    await tester.pumpAndSettle();

    expect(find.text('item 1', skipOffstage: false), findsNWidgets(2));
  });
}
