import 'dart:async';

import 'package:soliplex_logging/soliplex_logging.dart';

/// Cancels a response body's [subscription], which releases the socket.
///
/// A failed cancel is logged to [logger] rather than left to surface as an
/// uncaught async error.
void cancelResponseBody(
  StreamSubscription<List<int>> subscription,
  Logger logger,
) {
  unawaited(
    subscription.cancel().catchError((Object error, StackTrace stackTrace) {
      logger.warning(
        'Could not cancel a response body',
        attributes: {'failure': describeFailure(error)},
        stackTrace: stackTrace,
      );
    }),
  );
}
