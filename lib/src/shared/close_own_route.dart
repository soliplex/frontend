import 'package:flutter/widgets.dart';

/// Closes [context]'s route if it is still open, whether or not it is on top.
///
/// A dialog that closes itself after an await cannot use `Navigator.pop`.
/// Something may have closed it already. Its State stays mounted for the
/// whole closing transition. A screen may also have opened over it. In each
/// case `pop` would close a screen that the dialog does not own.
void closeOwnRoute(BuildContext context) {
  final route = ModalRoute.of(context)!;
  if (route.isCurrent) {
    route.navigator!.pop();
  } else if (route.isActive) {
    route.navigator!.removeRoute(route);
  }
}
