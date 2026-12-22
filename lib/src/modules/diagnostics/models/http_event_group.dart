import 'dart:convert';

import 'package:soliplex_agent/soliplex_agent.dart';

enum HttpEventStatus {
  pending,
  success,
  clientError,
  serverError,
  networkError,
  streaming,
  streamComplete,
  streamError,

  /// The client cancelled the request or stream before it finished. Not a
  /// failure, so it is neither an error nor a success. A download stopped at
  /// its deadline timed out, so it is an error instead.
  cancelled,
}

class HttpEventGroup {
  HttpEventGroup({
    required this.requestId,
    this.request,
    this.response,
    this.error,
    this.streamStart,
    this.streamEnd,
  });

  final String requestId;
  final HttpRequestEvent? request;
  final HttpResponseEvent? response;
  final HttpErrorEvent? error;
  final HttpStreamStartEvent? streamStart;
  final HttpStreamEndEvent? streamEnd;

  HttpEventGroup copyWith({
    HttpRequestEvent? request,
    HttpResponseEvent? response,
    HttpErrorEvent? error,
    HttpStreamStartEvent? streamStart,
    HttpStreamEndEvent? streamEnd,
  }) =>
      HttpEventGroup(
        requestId: requestId,
        request: request ?? this.request,
        response: response ?? this.response,
        error: error ?? this.error,
        streamStart: streamStart ?? this.streamStart,
        streamEnd: streamEnd ?? this.streamEnd,
      );

  bool get isStream => streamStart != null;

  /// Whether this is a stream whose request accepts `text/event-stream`.
  bool get isSse =>
      isStream &&
      requestHeaders.entries.any(
        (h) =>
            h.key.toLowerCase() == 'accept' &&
            h.value.toLowerCase().contains('text/event-stream'),
      );

  String get methodLabel => isSse ? 'SSE' : method;

  String get method {
    if (request case HttpRequestEvent(:final method)) return method;
    if (error case HttpErrorEvent(:final method)) return method;
    if (streamStart case HttpStreamStartEvent(:final method)) return method;
    throw StateError('HttpEventGroup $requestId has no event with method');
  }

  Uri get uri {
    if (request case HttpRequestEvent(:final uri)) return uri;
    if (error case HttpErrorEvent(:final uri)) return uri;
    if (streamStart case HttpStreamStartEvent(:final uri)) return uri;
    throw StateError('HttpEventGroup $requestId has no event with uri');
  }

  String get pathWithQuery {
    final u = uri;
    final path = u.path.isEmpty ? '/' : u.path;
    if (u.hasQuery) return '$path?${u.query}';
    return path;
  }

  Map<String, String> get requestHeaders {
    if (request case HttpRequestEvent(:final headers)) return headers;
    if (streamStart case HttpStreamStartEvent(:final headers)) return headers;
    return const {};
  }

  dynamic get requestBody {
    if (request case HttpRequestEvent(:final body)) return body;
    if (streamStart case HttpStreamStartEvent(:final body)) return body;
    return null;
  }

  /// Whether [timestamp] would return a value rather than throw.
  ///
  /// False for orphan groups whose only event is a [response] or
  /// [streamEnd]. Orphans appear when the inspector's bounded FIFO
  /// buffer evicts a [request] / [streamStart] while its later-arriving
  /// counterpart remains. Callers that need a sortable timestamp should
  /// skip these groups.
  bool get hasTimestamp =>
      request != null || streamStart != null || error != null;

  DateTime get timestamp {
    if (request case HttpRequestEvent(:final timestamp)) return timestamp;
    if (streamStart case HttpStreamStartEvent(:final timestamp)) {
      return timestamp;
    }
    if (error case HttpErrorEvent(:final timestamp)) return timestamp;
    throw StateError('HttpEventGroup $requestId has no event with timestamp');
  }

  bool get hasEvents =>
      request != null ||
      response != null ||
      error != null ||
      streamStart != null ||
      streamEnd != null;

  HttpEventStatus get status {
    if (isStream) {
      return switch (streamEnd) {
        null => HttpEventStatus.streaming,
        HttpStreamEndEvent(
          error: CancelledException(reason: downloadDeadlineReason)
        ) =>
          HttpEventStatus.streamError,
        HttpStreamEndEvent(error: CancelledException()) =>
          HttpEventStatus.cancelled,
        HttpStreamEndEvent(isSuccess: false) => HttpEventStatus.streamError,
        HttpStreamEndEvent() => HttpEventStatus.streamComplete,
      };
    }
    if (error case HttpErrorEvent(exception: CancelledException())) {
      return HttpEventStatus.cancelled;
    }
    if (error != null) return HttpEventStatus.networkError;
    return switch (response) {
      null => HttpEventStatus.pending,
      HttpResponseEvent(statusCode: final code) when code >= 500 =>
        HttpEventStatus.serverError,
      HttpResponseEvent(statusCode: final code) when code >= 400 =>
        HttpEventStatus.clientError,
      HttpResponseEvent() => HttpEventStatus.success,
    };
  }

  /// The non-2xx status the server refused a stream with. Null for a stream
  /// it accepted, one still open, and one that failed before any response.
  int? get streamRefusalStatus => switch (streamEnd) {
        final end? when end.isRefused => end.statusCode,
        _ => null,
      };

  bool get hasSpinner =>
      status == HttpEventStatus.pending || status == HttpEventStatus.streaming;

  String get statusDescription {
    return switch ((status, response, error)) {
      (HttpEventStatus.pending, _, _) => 'pending',
      (HttpEventStatus.success, HttpResponseEvent(:final statusCode), _) =>
        'success, status $statusCode',
      (HttpEventStatus.clientError, HttpResponseEvent(:final statusCode), _) =>
        'client error, status $statusCode',
      (HttpEventStatus.serverError, HttpResponseEvent(:final statusCode), _) =>
        'server error, status $statusCode',
      (HttpEventStatus.networkError, _, HttpErrorEvent(:final exception)) =>
        'network error, ${exception.runtimeType}',
      (HttpEventStatus.streaming, _, _) => 'streaming',
      (HttpEventStatus.streamComplete, _, _) => 'stream complete',
      (HttpEventStatus.cancelled, _, _) => 'cancelled',
      (HttpEventStatus.streamError, _, _) => switch (streamRefusalStatus) {
          final code? => 'stream error, status $code',
          null => 'stream error',
        },
      _ => status.name,
    };
  }

  String get semanticLabel {
    final methodText = isSse ? 'SSE stream' : '$method request';
    return '$methodText to $pathWithQuery, $statusDescription';
  }

  String? toCurl() {
    if (!hasEvents) return null;
    if (request == null && streamStart == null) return null;

    final parts = <String>['curl'];
    if (method != 'GET') parts.add('-X $method');

    for (final entry in requestHeaders.entries) {
      final escapedValue = _shellEscape(entry.value);
      parts.add("-H '${entry.key}: $escapedValue'");
    }

    final body = requestBody;
    if (body != null) {
      final bodyString = body is String ? body : jsonEncode(body);
      final escapedBody = _shellEscape(bodyString);
      parts.add("-d '$escapedBody'");
    }

    parts.add("'${_shellEscape(uri.toString())}'");
    return parts.join(' \\\n  ');
  }

  static String _shellEscape(String value) {
    return value.replaceAll("'", r"'\''");
  }
}
