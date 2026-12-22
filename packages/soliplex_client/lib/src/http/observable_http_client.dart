import 'dart:async';
import 'dart:convert';

import 'package:soliplex_client/src/errors/exceptions.dart';
import 'package:soliplex_client/src/http/http_diagnostic.dart';
import 'package:soliplex_client/src/http/http_observer.dart';
import 'package:soliplex_client/src/http/http_redactor.dart';
import 'package:soliplex_client/src/http/http_response.dart';
import 'package:soliplex_client/src/http/soliplex_http_client.dart';
import 'package:soliplex_client/src/http/web_multipart_file_body.dart';
import 'package:soliplex_client/src/utils/cancel_token.dart';

/// HTTP client decorator that notifies observers of all HTTP activity.
///
/// Wraps any [SoliplexHttpClient] implementation and notifies registered
/// [HttpObserver]s on requests, responses, errors, and streaming events.
///
/// All sensitive data (headers, URIs, bodies) is redacted via [HttpRedactor]
/// before being emitted to observers. Sensitive data never crosses the
/// observer boundary.
///
/// Observer exceptions are routed to the [HttpDiagnosticHandler] and
/// do not disrupt the request flow.
///
/// Example:
/// ```dart
/// final baseClient = DartHttpClient();
/// final observable = ObservableHttpClient(
///   client: baseClient,
///   observers: [LoggingObserver(), MetricsObserver()],
/// );
///
/// final response = await observable.request('GET', uri);
/// // Observers notified at each step
///
/// observable.close();
/// ```
class ObservableHttpClient implements SoliplexHttpClient {
  /// Creates an observable client wrapping [client].
  ///
  /// Parameters:
  /// - [client]: The underlying client to wrap
  /// - [observers]: List of observers to notify (defaults to empty)
  /// - [generateRequestId]: Optional ID generator for correlation
  ///   (defaults to timestamp-based IDs)
  ObservableHttpClient({
    required SoliplexHttpClient client,
    List<HttpObserver> observers = const [],
    String Function()? generateRequestId,
    HttpDiagnosticHandler? onDiagnostic,
  })  : _client = client,
        _observers = List.unmodifiable(observers),
        _generateRequestId = generateRequestId ?? _defaultRequestIdGenerator,
        _onDiagnostic = safeDiagnosticHandler(
          onDiagnostic ?? defaultHttpDiagnosticHandler,
        );

  final SoliplexHttpClient _client;
  final List<HttpObserver> _observers;
  final String Function() _generateRequestId;
  final HttpDiagnosticHandler _onDiagnostic;

  static int _requestCounter = 0;

  static const _maxStreamBufferSize = 500 * 1024;

  static String _defaultRequestIdGenerator() {
    return '${DateTime.now().millisecondsSinceEpoch}-${_requestCounter++}';
  }

  @override
  Future<HttpResponse> request(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
    Duration? timeout,
    CancelToken? cancelToken,
  }) async {
    final requestId = _generateRequestId();
    final startTime = DateTime.now();

    final redactedUri = HttpRedactor.redactUri(uri);
    final redactedHeaders = HttpRedactor.redactHeaders(headers ?? const {});
    final redactedBody = _redactRequestBody(body, headers, uri);

    _notifyObservers((observer) {
      observer.onRequest(
        HttpRequestEvent(
          requestId: requestId,
          timestamp: startTime,
          method: method,
          uri: redactedUri,
          headers: redactedHeaders,
          body: redactedBody,
        ),
      );
    });

    try {
      final response = await _client.request(
        method,
        uri,
        headers: headers,
        body: body,
        timeout: timeout,
        cancelToken: cancelToken,
      );

      final endTime = DateTime.now();
      final duration = endTime.difference(startTime);

      final redactedResponseBody = _redactResponseBody(response, uri);
      final redactedResponseHeaders = HttpRedactor.redactHeaders(
        response.headers,
      );

      _notifyObservers((observer) {
        observer.onResponse(
          HttpResponseEvent(
            requestId: requestId,
            timestamp: endTime,
            statusCode: response.statusCode,
            duration: duration,
            bodySize: response.bodyBytes.length,
            reasonPhrase: response.reasonPhrase,
            body: redactedResponseBody,
            headers: redactedResponseHeaders,
          ),
        );
      });

      return response;
    } on Object catch (error, stackTrace) {
      final endTime = DateTime.now();
      final duration = endTime.difference(startTime);

      final exception = error is SoliplexException
          ? error
          : NetworkException(
              message: 'Unexpected error: $error',
              originalError: error,
              stackTrace: stackTrace,
            );

      _notifyObservers((observer) {
        observer.onError(
          HttpErrorEvent(
            requestId: requestId,
            timestamp: endTime,
            method: method,
            uri: redactedUri,
            exception: exception,
            duration: duration,
          ),
        );
      });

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
    final requestId = _generateRequestId();
    final startTime = DateTime.now();
    var bytesReceived = 0;

    final streamBuffer = _StreamBuffer(_maxStreamBufferSize);

    final redactedUri = HttpRedactor.redactUri(uri);
    final redactedHeaders = HttpRedactor.redactHeaders(headers ?? const {});
    final redactedBody = _redactRequestBody(body, headers, uri);

    _notifyObservers((observer) {
      observer.onStreamStart(
        HttpStreamStartEvent(
          requestId: requestId,
          timestamp: startTime,
          method: method,
          uri: redactedUri,
          headers: redactedHeaders,
          body: redactedBody,
        ),
      );
    });

    var emittedEnd = false;
    StreamedHttpResponse? streamResponse;

    void emitEnd({Object? error, StackTrace? stackTrace}) {
      if (emittedEnd) return;
      emittedEnd = true;
      final endTime = DateTime.now();
      final duration = endTime.difference(startTime);
      final soliplexError = error == null
          ? null
          : (error is SoliplexException
              ? error
              : NetworkException(
                  message: HttpRedactor.redactString(error.toString(), uri),
                  originalError: error,
                  stackTrace: stackTrace,
                ));
      final received = streamResponse;
      final redactedBody = received != null && _isBinaryStream(received)
          ? '<binary body: $bytesReceived bytes>'
          : _redactStreamBody(streamBuffer.content, received, uri);
      final redactedHeaders = received == null
          ? null
          : HttpRedactor.redactHeaders(received.headers);
      _notifyObservers((observer) {
        observer.onStreamEnd(
          HttpStreamEndEvent(
            requestId: requestId,
            timestamp: endTime,
            bytesReceived: bytesReceived,
            duration: duration,
            error: soliplexError,
            body: redactedBody,
            statusCode: received?.statusCode,
            reasonPhrase: received?.reasonPhrase,
            headers: redactedHeaders,
          ),
        );
      });
    }

    final StreamedHttpResponse response;
    try {
      response = await _client.requestStream(
        method,
        uri,
        headers: headers,
        body: body,
        cancelToken: cancelToken,
      );
    } on Object catch (error, stackTrace) {
      // Inner call failed after onStreamStart. Emit onStreamEnd so
      // observers don't see a dangling "stream open" forever.
      emitEnd(error: error, stackTrace: stackTrace);
      rethrow;
    }
    streamResponse = response;
    final isBinary = _isBinaryStream(response);

    late StreamController<List<int>> controller;
    StreamSubscription<List<int>>? subscription;

    // `sync: true` avoids a per-chunk microtask hop on high-rate byte
    // streams (e.g. SSE). Backpressure is propagated by the explicit
    // `onPause`/`onResume` forwarding below, not by the sync mode.
    controller = StreamController<List<int>>(
      sync: true,
      onListen: () {
        try {
          subscription = response.body.listen(
            (data) {
              bytesReceived += data.length;
              if (!isBinary) streamBuffer.add(data);
              controller.add(data);
            },
            onError: (Object error, StackTrace stackTrace) {
              emitEnd(error: error, stackTrace: stackTrace);
              controller.addError(error, stackTrace);
            },
            onDone: () {
              emitEnd();
              controller.close();
            },
          );
        } on Object catch (error, stackTrace) {
          // response.body.listen can throw synchronously (e.g.
          // StateError when the inner stream was already listened to).
          // Without this catch, emitEnd never fires and observers see a
          // dangling onStreamStart. The error is forwarded to the
          // caller via controller.addError so the bug is not masked.
          emitEnd(error: error, stackTrace: stackTrace);
          controller
            ..addError(error, stackTrace)
            ..close();
        }
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () {
        // A listener that stops early ends the stream cleanly unless the
        // request's token was cancelled.
        emitEnd(
          error: cancelToken != null && cancelToken.isCancelled
              ? CancelledException(reason: cancelToken.reason)
              : null,
        );
        return subscription?.cancel();
      },
    );

    return StreamedHttpResponse(
      statusCode: response.statusCode,
      headers: response.headers,
      reasonPhrase: response.reasonPhrase,
      body: controller.stream,
    );
  }

  @override
  void close() {
    _client.close();
  }

  /// Redacts the request body based on content type and URI. Never
  /// throws; redaction failures are logged and yield
  /// `'<redaction failed>'` so observer dispatch and the request itself
  /// both proceed.
  dynamic _redactRequestBody(
    Object? body,
    Map<String, String>? headers,
    Uri uri,
  ) {
    try {
      return _redactRequestBodyInner(body, headers, uri);
    } on Object catch (error, stackTrace) {
      _onDiagnostic(
        error,
        stackTrace,
        message: 'Request body redaction failed unexpectedly',
      );
      return '<redaction failed>';
    }
  }

  dynamic _redactRequestBodyInner(
    Object? body,
    Map<String, String>? headers,
    Uri uri,
  ) {
    if (body == null) return null;

    // File-upload marker: the platform client will hand the blob to
    // the browser's native multipart encoder. The blob itself must
    // never be read here.
    if (body is WebMultipartFileBody) {
      return '<file upload: ${body.filename}, ${body.contentLength} bytes>';
    }

    // Streamed bodies must never be consumed here — listening to the
    // stream would steal events from the platform client. Return a
    // placeholder derived from the Content-Length header.
    if (body is Stream<List<int>>) {
      final contentLength =
          headers?['content-length'] ?? headers?['Content-Length'] ?? 'unknown';
      return '<stream upload: $contentLength bytes>';
    }

    if (body is List<int>) {
      final contentType = headers?['content-type']?.toLowerCase() ?? '';
      if (contentType.contains('multipart/form-data') ||
          contentType.contains('application/octet-stream')) {
        return '<binary upload: ${body.length} bytes>';
      }
      final decoded = utf8.decode(body, allowMalformed: true);
      return _redactRequestBodyInner(decoded, headers, uri);
    }

    // List<int> is handled above, so this branch is only for decoded
    // JSON lists (not raw bytes).
    if (body is Map || (body is List && body is! List<int>)) {
      return HttpRedactor.redactJsonBody(body, uri);
    }

    if (body is String) {
      try {
        final parsed = jsonDecode(body);
        return HttpRedactor.redactJsonBody(parsed, uri);
      } on FormatException {
        return HttpRedactor.redactString(body, uri);
      }
    }

    return body.toString();
  }

  /// Redacts the response body based on content type and URI. See
  /// [_redactRequestBody]: same contract (never throws; failures
  /// become `'<redaction failed>'`).
  dynamic _redactResponseBody(HttpResponse response, Uri uri) {
    try {
      return _redactResponseBodyInner(response, uri);
    } on Object catch (error, stackTrace) {
      _onDiagnostic(
        error,
        stackTrace,
        message: 'Response body redaction failed unexpectedly',
      );
      return '<redaction failed>';
    }
  }

  dynamic _redactResponseBodyInner(HttpResponse response, Uri uri) {
    final contentType = response.headers['content-type'] ?? '';

    // Binary payloads (media, PDFs, downloads) are not text: emit a size
    // marker instead, which also keeps binary content out of logs.
    if (_isBinaryContentType(contentType)) {
      return '<binary body: ${response.bodyBytes.length} bytes>';
    }

    // A text body in another charset (an ISO-8859-1 error page) decodes
    // with replacement characters, as on the request and stream sides.
    return _redactTextBody(response.bodyLenient, contentType, uri);
  }

  dynamic _redactTextBody(String text, String contentType, Uri uri) {
    if (contentType.toLowerCase().contains('application/json')) {
      try {
        final parsed = jsonDecode(text);
        return HttpRedactor.redactJsonBody(parsed, uri);
      } on FormatException {
        return HttpRedactor.redactString(text, uri);
      }
    }

    return HttpRedactor.redactString(text, uri);
  }

  /// Redacts the buffered body of a stream. A refusal is redacted the way a
  /// text response body is. A successful JSON body is shown only when it
  /// parses, because the buffer keeps only the last [_maxStreamBufferSize]
  /// bytes and a cut body hides which fields are credentials. Any other
  /// successful body is put through both the SSE and the form redactors, so
  /// a missing or unexpected content type cannot pick a weaker redactor.
  /// Same contract as [_redactRequestBody]: never throws.
  String _redactStreamBody(
    String content,
    StreamedHttpResponse? response,
    Uri uri,
  ) {
    try {
      final contentType =
          (response?.headers['content-type'] ?? '').toLowerCase();
      if (response == null || response.isSuccess) {
        if (!contentType.contains('application/json')) {
          return HttpRedactor.redactString(
            HttpRedactor.redactSseContent(content, uri),
            uri,
          );
        }
        try {
          final redacted =
              HttpRedactor.redactJsonBody(jsonDecode(content), uri);
          return redacted is String ? redacted : jsonEncode(redacted);
        } on FormatException {
          return '<JSON body not shown: cut short by the buffer, '
              'or not valid JSON>';
        }
      }
      final redacted = _redactTextBody(content, contentType, uri);
      return redacted is String ? redacted : jsonEncode(redacted);
    } on Object catch (error, stackTrace) {
      _onDiagnostic(
        error,
        stackTrace,
        message: 'Stream body redaction failed unexpectedly',
      );
      return '<redaction failed>';
    }
  }

  static bool _isBinaryStream(StreamedHttpResponse response) =>
      _isBinaryContentType(response.headers['content-type'] ?? '');

  /// Whether [contentType] denotes a binary payload whose body should
  /// not be decoded as text for observation/redaction.
  ///
  /// `image`/`audio`/`video`, `application/pdf` and
  /// `application/octet-stream`; the request side marks an octet-stream
  /// upload the same way. `image/svg+xml` is excluded — SVG is XML text that
  /// can carry sensitive data, so it must go through the text redactor
  /// rather than a size marker.
  static bool _isBinaryContentType(String contentType) {
    final ct = contentType.toLowerCase();
    if (ct.startsWith('image/svg')) return false;
    return ct.startsWith('image/') ||
        ct.startsWith('audio/') ||
        ct.startsWith('video/') ||
        ct.startsWith('application/pdf') ||
        ct.startsWith('application/octet-stream');
  }

  /// Safely notifies all observers. Observer exceptions are caught and
  /// routed to [_onDiagnostic] so they never break the request flow but
  /// remain visible in production logs.
  void _notifyObservers(void Function(HttpObserver observer) notify) {
    for (final observer in _observers) {
      try {
        notify(observer);
      } on Object catch (error, stackTrace) {
        _onDiagnostic(
          error,
          stackTrace,
          message: 'HttpObserver ${observer.runtimeType} threw',
        );
      }
    }
  }
}

/// Rolling buffer for SSE stream content with size limit.
///
/// When content exceeds [maxSize], oldest content is dropped and a
/// truncation indicator is prepended.
class _StreamBuffer {
  _StreamBuffer(this.maxSize);

  final int maxSize;
  final _chunks = <List<int>>[];
  int _totalSize = 0;

  /// Adds data to the buffer, truncating if necessary.
  void add(List<int> data) {
    _chunks.add(data);
    _totalSize += data.length;

    // Truncate oldest chunks if over limit
    while (_totalSize > maxSize && _chunks.length > 1) {
      final removed = _chunks.removeAt(0);
      _totalSize -= removed.length;
    }
  }

  /// Returns the buffered content as a string.
  ///
  /// If truncation occurred, prepends "[EARLIER CONTENT DROPPED]".
  String get content {
    if (_chunks.isEmpty) return '';

    final bytes = _chunks.expand((c) => c).toList();
    final text = utf8.decode(bytes, allowMalformed: true);

    // Check if we've been truncating (total received was more than current)
    if (_totalSize < maxSize) {
      return text;
    }

    // If we're at or near the max, content was likely truncated
    return '[EARLIER CONTENT DROPPED]\n$text';
  }
}
