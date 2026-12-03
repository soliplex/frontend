import 'package:soliplex_logging/soliplex_logging.dart';

final _logger = LogManager.instance.getLogger('soliplex_frontend.pdf_viewer');

/// Logs a failed fetch for the PDF viewer — a document's file, its indexed
/// text, or a citation's passage — with [attributes] naming what was asked.
void logPdfFetchFailure(
  String message,
  Object error,
  StackTrace stackTrace, {
  required Map<String, Object> attributes,
}) {
  if (error is Exception || error is ArgumentError) {
    // The fetches call the API client, directly or through the fetch a
    // source was built with: its exceptions carry status codes, hosts,
    // paths and the server's own reason — the token travels in a header the
    // transport does not quote — and a malformed response names fields,
    // runtime types, the content type and size, and at most a coord_origin
    // value the server sent; its ArgumentError holds the id, name or path it
    // refused, an identifier; a RangeError, also an ArgumentError, holds
    // only a number. None is a credential.
    _logger.warning(
      message,
      error: error,
      stackTrace: stackTrace,
      attributes: attributes,
    );
  } else {
    // Anything else, an Error above all, may hold text written by whoever
    // threw it, which nothing here can vouch for: describeFailure keeps
    // only its type — a TypeError whole, since the runtime builds it from
    // type names.
    _logger.warning(
      message,
      stackTrace: stackTrace,
      attributes: {...attributes, 'failure': describeFailure(error)},
    );
  }
}
