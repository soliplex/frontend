import 'package:soliplex_logging/soliplex_logging.dart';
import 'package:url_launcher/url_launcher.dart';

final _logger =
    LogManager.instance.getLogger('soliplex_frontend.markdown_link');

/// Opens a link the user chose in the platform's default handler — a browser
/// for `http(s):`, the mail client for `mailto:`, and so on — and resolves to
/// whether the platform reports it opened. A browser reports every address
/// it may try as opened, whether or not a window or app took it.
///
/// Failures are logged rather than thrown. A missing handler for a
/// non-web scheme (e.g. no mail client for `mailto:`) is a normal, expected
/// failure logged at warning level; a failure on an `http(s)` link is a dead
/// link — every target platform has a browser — so it is logged as an error.
/// Only the scheme is logged; the full href can carry an email address.
Future<bool> launchMarkdownLink(String href) async {
  final uri = Uri.tryParse(href);
  if (uri == null) {
    _logger.warning('Ignoring unparseable markdown link');
    return false;
  }
  try {
    final launched = await launchUrl(uri);
    if (!launched) {
      _logLaunchFailure(uri, 'No handler available for link');
    }
    return launched;
  } on Exception catch (error, stackTrace) {
    _logLaunchFailure(uri, 'Failed to launch link', error, stackTrace);
    return false;
  }
}

void _logLaunchFailure(
  Uri uri,
  String message, [
  Object? error,
  StackTrace? stackTrace,
]) {
  final detail = '$message (scheme: ${uri.scheme})';
  // The launchers' exceptions quote the link (url_launcher_android: "No
  // Activity found to handle intent { <url> }").
  final attributes = {if (error != null) 'failure': describeFailure(error)};
  final isWeb = uri.scheme == 'http' || uri.scheme == 'https';
  if (isWeb) {
    _logger.error(detail, stackTrace: stackTrace, attributes: attributes);
  } else {
    _logger.warning(detail, stackTrace: stackTrace, attributes: attributes);
  }
}
