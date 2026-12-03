import 'package:soliplex_client/soliplex_client.dart'
    show
        ApiException,
        MalformedResponseException,
        NotFoundException,
        PermissionDeniedException;

/// Whether fetching a citation's passage failed in a way asking again cannot
/// mend: the server has no passage, forbids it, answered with nothing it
/// could mean or refused the request as asked, or the fetch hit a bug.
bool isPermanentPassageFailure(Object error) => switch (error) {
      NotFoundException() ||
      PermissionDeniedException() ||
      MalformedResponseException() =>
        true,
      // The server refused the request as asked (the boxes route answers 422
      // for chunk ids or context refs it rejects); asking again sends it
      // again. A timeout or a rate limit may pass. An expired session is an
      // AuthException, not an ApiException, so it is asked again.
      ApiException(:final statusCode) => statusCode >= 400 &&
          statusCode < 500 &&
          statusCode != 408 &&
          statusCode != 429,
      Exception() => false,
      // An Error is a bug here or in the client; asking again repeats it.
      _ => true,
    };
