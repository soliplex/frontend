import 'dart:async';

import 'package:soliplex_client/src/http/http_response.dart';
import 'package:soliplex_client/src/http/response_body.dart';
import 'package:soliplex_client/src/http/soliplex_http_client.dart';
import 'package:soliplex_client/src/http/token_refresher.dart';
import 'package:soliplex_client/src/utils/cancel_token.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

final Logger _logger =
    LogManager.instance.getLogger('soliplex_client.refreshing_http_client');

/// HTTP client decorator that handles token refresh.
///
/// Wraps an inner client to provide:
/// - Proactive refresh before requests when token is expiring soon
/// - Reactive refresh and retry on 401 responses (once only per request),
///   for [request] and [requestStream] alike, unless the request body is a
///   `Stream<List<int>>`
/// - Concurrent refresh deduplication via Completer
///
/// ## Concurrent Refresh Handling
///
/// When multiple requests receive 401 simultaneously, only one refresh
/// call is made. Other requests wait on the same Completer. The Completer
/// is cleared in the same synchronous step that completes it, so a later
/// 401 starts a fresh refresh.
///
/// Decorator order:
/// `Concurrency -> Refreshing -> Authenticated -> Observable -> Platform`
class RefreshingHttpClient implements SoliplexHttpClient {
  /// Creates a refreshing HTTP client.
  ///
  /// [inner] is the wrapped HTTP client (typically AuthenticatedHttpClient).
  /// [refresher] provides token refresh capabilities.
  RefreshingHttpClient({
    required SoliplexHttpClient inner,
    required TokenRefresher refresher,
  })  : _inner = inner,
        _refresher = refresher;

  final SoliplexHttpClient _inner;
  final TokenRefresher _refresher;

  /// Guards concurrent refresh attempts.
  Completer<bool>? _refreshInProgress;

  @override
  Future<HttpResponse> request(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
    Duration? timeout,
    CancelToken? cancelToken,
  }) async {
    // Proactive refresh if token is expiring soon
    await _refresher.refreshIfExpiringSoon();

    return _executeWithRetry(
      method,
      uri,
      headers: headers,
      body: body,
      timeout: timeout,
      cancelToken: cancelToken,
      retried: false,
    );
  }

  Future<HttpResponse> _executeWithRetry(
    String method,
    Uri uri, {
    required bool retried,
    Map<String, String>? headers,
    Object? body,
    Duration? timeout,
    CancelToken? cancelToken,
  }) async {
    final response = await _inner.request(
      method,
      uri,
      headers: headers,
      body: body,
      timeout: timeout,
      cancelToken: cancelToken,
    );

    // A streamed request body cannot be resent: the first attempt consumed
    // it. Bubble the 401 up so the caller (typically UploadTracker) can
    // request a fresh stream factory and retry at its layer.
    if (body is Stream<List<int>>) {
      return response;
    }

    // On 401, attempt refresh and retry ONCE (CWE-834 prevention)
    if (response.statusCode == 401 && !retried) {
      final refreshed = await _tryRefreshOnce();
      if (refreshed) {
        return _executeWithRetry(
          method,
          uri,
          headers: headers,
          body: body,
          timeout: timeout,
          cancelToken: cancelToken,
          retried: true,
        );
      }
    }

    return response;
  }

  /// Attempt refresh with concurrent call deduplication.
  ///
  /// Uses a [Completer] as a semaphore: multiple concurrent 401s share a
  /// single refresh attempt by awaiting the same Completer. After refresh
  /// completes (success or failure), the Completer reference is cleared so
  /// subsequent requests trigger fresh refresh attempts.
  ///
  /// The null-clearing is critical: a [Completer] can only complete once, and
  /// afterward `.future` returns the cached result forever. Without clearing,
  /// new 401s would receive stale results instead of refreshing.
  Future<bool> _tryRefreshOnce() async {
    // Dart's single-threaded event loop guarantees no interleaving
    // between the null check and assignment below — code only yields
    // at `await` points, so this check-then-assign is atomic.
    if (_refreshInProgress != null) {
      return _refreshInProgress!.future;
    }

    final completer = Completer<bool>();
    // The first caller gets the error through rethrow. Without a listener
    // here, an error nobody else awaits is also reported as uncaught.
    completer.future.ignore();
    _refreshInProgress = completer;
    try {
      final result = await _refresher.tryRefresh();
      completer.complete(result);
      _refreshInProgress = null;
      return result;
    } on Object catch (e, stackTrace) {
      completer.completeError(e, stackTrace);
      _refreshInProgress = null;
      rethrow;
    }
  }

  @override
  Future<StreamedHttpResponse> requestStream(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
    CancelToken? cancelToken,
  }) async {
    await _refresher.refreshIfExpiringSoon();

    Future<StreamedHttpResponse> send() => _inner.requestStream(
          method,
          uri,
          headers: headers,
          body: body,
          cancelToken: cancelToken,
        );

    final response = await send();

    // The status arrives before any body byte, so a refused stream can be
    // retried like a buffered request. A streamed request body cannot: the
    // first attempt consumed it.
    if (response.statusCode != 401 || body is Stream<List<int>>) {
      return response;
    }

    final bool refreshed;
    try {
      refreshed = await _tryRefreshOnce();
    } on Object {
      cancelResponseBody(response.body.listen(null), _logger);
      rethrow;
    }
    // The caller reads the refused body for the server's reason.
    if (!refreshed) return response;

    cancelResponseBody(response.body.listen(null), _logger);
    return send();
  }

  @override
  void close() => _inner.close();
}
