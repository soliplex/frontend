import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

/// A page with no key at `/away`. A module page with no key updates in place
/// to it and keeps its dialog, so [expectRouteChangeClosesDialog] fails for it.
GoRoute awayRoute() => GoRoute(
      path: '/away',
      pageBuilder: (_, __) => const NoTransitionPage(child: SizedBox()),
    );

/// Opens a dialog over the router's current page, goes to [to], and expects
/// the dialog to have closed with the page it was opened over.
Future<void> expectRouteChangeClosesDialog(
  WidgetTester tester,
  GoRouter router, {
  required String to,
}) async {
  unawaited(
    showDialog<void>(
      context: router.routerDelegate.navigatorKey.currentContext!,
      builder: (_) => const Text('over the page'),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  expect(find.text('over the page'), findsOneWidget);

  router.go(to);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));

  expect(router.routerDelegate.currentConfiguration.uri.toString(), to);
  expect(find.text('over the page'), findsNothing);
}
