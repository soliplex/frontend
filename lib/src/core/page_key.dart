import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

/// The key for a page that shows [state]'s location.
///
/// [GoRouterState.pageKey] alone is the route's path pattern for a page
/// reached with `go`. Two quizzes would then share one page and its State. For
/// a pushed page it is unique, so the same location pushed twice is two pages.
/// [GoRouterState.matchedLocation] leaves out the query, so a query change
/// keeps the page.
LocalKey locationPageKey(GoRouterState state) =>
    ValueKey((state.pageKey, state.matchedLocation));
