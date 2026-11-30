import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:ag_ui/ag_ui.dart' hide CancelToken;
import 'package:meta/meta.dart';
import 'package:soliplex_client/src/application/decode_outcome.dart';
import 'package:soliplex_client/src/errors/exceptions.dart';
import 'package:soliplex_client/src/http/http_response.dart';
import 'package:soliplex_client/src/http/http_transport.dart';
import 'package:soliplex_client/src/http/request_timeouts.dart';
import 'package:soliplex_client/src/http/resume_policy.dart';
import 'package:soliplex_client/src/utils/cancel_token.dart';
import 'package:soliplex_client/src/utils/url_builder.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

/// Diagnostic prefix used inside
/// [StreamResumeFailedException.message]. Kept for log/test
/// readability; consumers should match on [StreamResumeFailedException]
/// rather than this string.
const String streamResumeFailedPrefix = 'Stream resume failed:';

/// Byte-stream-to-[SseMessage] parser, reached through the public [SseClient]
/// façade because ag_ui does not export `SseParser` itself.
///
/// Shared because [SseClient.parseStream] is stateless — it builds a fresh
/// parser per call — while each `SseClient` allocates an `http.Client` that
/// parsing never uses. One instance for the process beats one per request.
///
/// `maxDataCodeUnits` is left at ag_ui's default: ~8M UTF-16 code units per
/// event, roughly 6 MB of binary after base64. It bounds inbound events that
/// echo conversation state — a `MESSAGES_SNAPSHOT` or `TOOL_CALL_RESULT`
/// carrying image data. Outbound attachments travel in the request body.
final SseClient _sseParser = SseClient();

final Logger _logger =
    LogManager.instance.getLogger('soliplex_client.agui_stream');

/// Streams AG-UI events using the Soliplex HTTP stack directly.
///
/// Routes SSE through [HttpTransport] so status code mapping, auth,
/// observability, cancel wrapping, and platform clients apply
/// automatically.
///
/// Implements transparent resume via the SSE `Last-Event-ID` header:
/// when the stream drops mid-run, the client reconnects and reports
/// progress through an optional [ReconnectStatus] callback. On
/// exhausted retries — or any retryable failure during a resume that
/// the policy can no longer cover — `runAgent` and `followRun` throw
/// [NetworkException] whose message starts with [streamResumeFailedPrefix].
class AgUiStreamClient {
  /// Creates a client that streams AG-UI events via [httpTransport].
  ///
  /// [resumePolicy] configures the SSE reconnect behavior; pass
  /// [ResumePolicy.noRetry] to opt out entirely. Per-call overrides are
  /// accepted on [runAgent].
  AgUiStreamClient({
    required HttpTransport httpTransport,
    required UrlBuilder urlBuilder,
    ResumePolicy resumePolicy = const ResumePolicy(),
  })  : _httpTransport = httpTransport,
        _urlBuilder = urlBuilder,
        _resumePolicy = resumePolicy;

  final HttpTransport _httpTransport;
  final UrlBuilder _urlBuilder;
  final ResumePolicy _resumePolicy;

  static const _logName = 'soliplex_client.agui_stream';

  /// Streams AG-UI decode outcomes for a run.
  ///
  /// Posts [input] to [endpoint], declaring the AG-UI protocol version this
  /// client speaks on it, and parses each SSE `data:` line into a
  /// sequence of [DecodeOutcome]s — [DecodedEvent] for items the decoder
  /// accepts, [RetiredEvent] for a retired `THINKING_*` type, and
  /// [DecodeFailed] for malformed JSON, unknown event types, or non-object
  /// scalars. The endpoint is relative to the base URL
  /// (e.g. `'rooms/my-room/agui/thread-1/run-1'`).
  ///
  /// Reconnect lifecycle is reported through [onReconnectStatus] (a
  /// [Reconnecting] before each retry, [Reconnected] on the first
  /// outcome of any kind after a successful retry, [ReconnectFailed]
  /// when the retry budget is exhausted). On terminal transport failure
  /// the stream throws [StreamResumeFailedException] whose message
  /// starts with [streamResumeFailedPrefix].
  Stream<DecodeOutcome> runAgent(
    String endpoint,
    SimpleRunAgentInput input, {
    CancelToken? cancelToken,
    ResumePolicy? resumePolicy,
    void Function(ReconnectStatus)? onReconnectStatus,
  }) =>
      _stream(
        _urlBuilder.build(path: endpoint),
        body: {...input.toJson(), 'protocolVersion': agUiProtocolVersion},
        policy: resumePolicy ?? _resumePolicy,
        cancelToken: cancelToken,
        onReconnectStatus: onReconnectStatus,
      );

  /// Streams AG-UI decode outcomes for run [runId], already going on the
  /// backend: every event it has stored, then the rest as it sends them.
  ///
  /// Sends no input, so it starts nothing. The backend serves the run from its
  /// store until it marks the run finished, and a run it lost (to a restart,
  /// say) is never marked finished: the stream would stay open on keepalives
  /// forever. So the stream ends, without an error, once no event has arrived
  /// for [defaultHttpTimeout], the timeout the HTTP clients are given for a
  /// request; a run ended that way reads as one whose stream ended early.
  ///
  /// Otherwise as [runAgent], whose reconnect behaviour it shares.
  Stream<DecodeOutcome> followRun(
    String endpoint,
    String runId, {
    CancelToken? cancelToken,
    void Function(ReconnectStatus)? onReconnectStatus,
  }) =>
      _stream(
        _urlBuilder.build(path: endpoint),
        body: null,
        // The backend reads the cursor as "after this index"; events are
        // numbered from 0.
        from: '$runId:-1',
        idleBound: defaultHttpTimeout,
        policy: _resumePolicy,
        cancelToken: cancelToken,
        onReconnectStatus: onReconnectStatus,
      );

  /// The loop behind [runAgent] and [followRun]: posts [body] to [uri],
  /// starting after the event [from] names when it is set, and resumes after
  /// a drop as [policy] allows. With [idleBound] set, the stream ends once no
  /// event has arrived for that long.
  Stream<DecodeOutcome> _stream(
    Uri uri, {
    required Object? body,
    required ResumePolicy policy,
    required CancelToken? cancelToken,
    required void Function(ReconnectStatus)? onReconnectStatus,
    String? from,
    Duration? idleBound,
  }) async* {
    var lastEventId = from;
    var isResumeRequest = false;
    var attempt = 0;

    while (true) {
      final resumedFrom = lastEventId;
      final StreamedHttpResponse response;
      try {
        response = await _attempt(uri, body, lastEventId, cancelToken);
      } on CancelledException {
        rethrow;
      } on Object catch (e) {
        if (!isResumeRequest) rethrow;
        if (!isRetryable(e) || !_hasAttemptsLeft(policy, attempt)) {
          onReconnectStatus?.call(
            ReconnectFailed(attempt: attempt, error: e),
          );
          throw StreamResumeFailedException(
            message: '$streamResumeFailedPrefix '
                '${e is SoliplexException ? e.message : e}',
            originalError: e,
          );
        }
        attempt += 1;
        onReconnectStatus?.call(
          Reconnecting(
            attempt: attempt,
            lastEventId: lastEventId,
            error: e,
          ),
        );
        _logAttempt(attempt, lastEventId, e);
        await raceBackoff(policy.backoffFor(attempt), cancelToken);
        continue;
      }

      var sawTerminalEvent = false;
      var announcedResume = !isResumeRequest;
      Object? streamError;
      StackTrace? streamErrorStack;

      final idle =
          idleBound == null ? null : _IdleEndingBody(response.body, idleBound);
      try {
        final messages = _sseParser.parseStream(idle?.stream ?? response.body);
        await for (final message in messages) {
          // Keepalives are SSE comments, which the parser drops, so only
          // events restart the bound.
          idle?.restart();
          if (message.id != null && message.id!.isNotEmpty) {
            lastEventId = message.id;
          }
          if (message.data == null || message.data!.isEmpty) continue;

          final outcomes = _decodeOne(message.data!);
          if (outcomes.isEmpty) continue;

          if (!announcedResume) {
            _logSuccess(attempt, lastEventId);
            onReconnectStatus?.call(Reconnected(attempt: attempt));
            announcedResume = true;
          }
          for (final outcome in outcomes) {
            if (outcome is DecodedEvent) {
              final ev = outcome.event;
              if (ev is RunFinishedEvent || ev is RunErrorEvent) {
                sawTerminalEvent = true;
              }
            }
            yield outcome;
          }
          if (sawTerminalEvent) break;
        }
      } on CancelledException {
        rethrow;
      } on Object catch (e, st) {
        streamError = e;
        streamErrorStack = st;
        developer.log(
          'SSE stream dropped after id=${lastEventId ?? "<none>"}: $e',
          name: _logName,
          level: 900,
        );
      } finally {
        idle?.dispose();
      }

      if (idle != null && idle.endedIdle && !sawTerminalEvent) {
        _logger.warning(
          'Followed run sent no event for ${idle.bound.inSeconds}s; no '
          'longer following it',
          attributes: {
            'endpoint': uri.path,
            if (lastEventId != null) 'lastEventId': lastEventId,
          },
        );
        return;
      }

      if (sawTerminalEvent || streamError == null) {
        return;
      }

      if (lastEventId == null) {
        // No cursor (none given, none emitted), so no resume is possible.
        // Rethrow the underlying error directly: wrapping it with
        // `streamResumeFailedPrefix` would mislead consumers into treating
        // this as a resume failure.
        Error.throwWithStackTrace(
          streamError,
          streamErrorStack ?? StackTrace.current,
        );
      }

      // The retry budget is spent per failure point, not per run. An attempt
      // that advanced the cursor hit a fresh failure, so it earns a full
      // budget; one that ended where it began cannot be distinguished from a
      // permanent failure (an event the parser rejects outright, such as one
      // over its size cap, is re-sent verbatim on every resume) and must be
      // allowed to exhaust. The cursor is the only progress signal available
      // here, and it is imperfect: a server that emits `id:` sparsely charges
      // real progress against the budget, as does a drop that lands before the
      // first new id.
      if (lastEventId != resumedFrom) attempt = 0;

      if (!_hasAttemptsLeft(policy, attempt)) {
        onReconnectStatus?.call(
          ReconnectFailed(attempt: attempt, error: streamError),
        );
        final inner = streamError is SoliplexException
            ? streamError.message
            : streamError.toString();
        throw StreamResumeFailedException(
          message: '$streamResumeFailedPrefix $inner',
          originalError: streamError,
        );
      }

      attempt += 1;
      isResumeRequest = true;
      onReconnectStatus?.call(
        Reconnecting(
          attempt: attempt,
          lastEventId: lastEventId,
          error: streamError,
        ),
      );
      _logAttempt(attempt, lastEventId, streamError);
      await raceBackoff(policy.backoffFor(attempt), cancelToken);
    }
  }

  /// Closes the underlying transport. Subsequent [runAgent] calls fail.
  void close() => _httpTransport.close();

  bool _hasAttemptsLeft(ResumePolicy policy, int attemptsSoFar) =>
      policy.enabled && attemptsSoFar < policy.maxAttempts;

  Future<StreamedHttpResponse> _attempt(
    Uri uri,
    Object? body,
    String? lastEventId,
    CancelToken? cancelToken,
  ) {
    return _httpTransport.requestStream(
      'POST',
      uri,
      headers: {
        if (body != null) 'Content-Type': 'application/json',
        'Accept': 'text/event-stream',
        if (lastEventId != null) 'Last-Event-ID': lastEventId,
      },
      body: body,
      cancelToken: cancelToken,
    );
  }

  /// Decodes one SSE `data:` line into 0..N [DecodeOutcome]s.
  ///
  ///   - Single-event JSON object → one outcome via [decodeMapSafely].
  ///   - JSON array batch → one outcome per item; non-Map items become
  ///     [DecodeFailed] with the raw value (or `null`) as `rawData`.
  ///   - Top-level JSON parse failure → single [DecodeFailed] carrying
  ///     the raw `String`.
  ///   - Top-level scalar (string/number/bool) or JSON `null` → single
  ///     [DecodeFailed] carrying the raw value.
  List<DecodeOutcome> _decodeOne(String data) {
    final outcomes = <DecodeOutcome>[];
    final dynamic jsonData;
    try {
      jsonData = json.decode(data);
    } on FormatException catch (e, st) {
      return [DecodeFailed(e, data, st)];
    }
    if (jsonData is Map<String, dynamic>) {
      outcomes.add(decodeMapSafely(jsonData));
    } else if (jsonData is List) {
      for (final item in jsonData) {
        if (item is Map<String, dynamic>) {
          outcomes.add(decodeMapSafely(item));
        } else {
          outcomes.add(
            DecodeFailed(
              FormatException(
                'Non-object item in AG-UI batch: ${item.runtimeType}',
              ),
              item,
              StackTrace.current,
            ),
          );
        }
      }
    } else {
      outcomes.add(
        DecodeFailed(
          FormatException(
            'Non-object JSON scalar in SSE event: ${jsonData.runtimeType}',
          ),
          jsonData,
          StackTrace.current,
        ),
      );
    }
    return outcomes;
  }

  /// Cancel-aware backoff: races a delay against the cancel token so a
  /// cancel during a long backoff resolves in microseconds rather than
  /// after the full delay. Throws [CancelledException] when the token
  /// fires before the delay elapses.
  ///
  /// Owns its underlying [Timer] so cancel can stop it directly,
  /// avoiding stranded timers that would otherwise expire on their own.
  @visibleForTesting
  static Future<void> raceBackoff(Duration d, CancelToken? token) async {
    if (token == null) {
      await Future<void>.delayed(d);
      return;
    }
    final completer = Completer<void>();
    final timer = Timer(d, () {
      if (!completer.isCompleted) completer.complete();
    });
    unawaited(
      token.whenCancelled.then((_) {
        timer.cancel();
        if (!completer.isCompleted) completer.complete();
      }),
    );
    await completer.future;
    timer.cancel();
    token.throwIfCancelled();
  }

  void _logAttempt(int attempt, String? lastId, Object? err) {
    developer.log(
      'Resuming SSE with Last-Event-ID=$lastId (attempt $attempt)'
      '${err != null ? ': $err' : ''}',
      name: _logName,
      level: 800,
    );
  }

  void _logSuccess(int attempt, String? lastId) {
    developer.log(
      'Resume succeeded after $attempt attempt(s), last id=$lastId',
      name: _logName,
      level: 800,
    );
  }
}

/// A response body that ends itself once [bound] passes without a [restart],
/// releasing the connection. The clock starts when it is created.
///
/// Ending the body, rather than cancelling the parser reading it, is what lets
/// the parser finish: a parser cancelled mid-read stays suspended until another
/// line arrives, which from a silent stream never happens.
final class _IdleEndingBody {
  _IdleEndingBody(Stream<List<int>> source, this.bound) {
    _controller = StreamController<List<int>>(
      onListen: () => _subscription = source.listen(
        _controller.add,
        onError: _controller.addError,
        onDone: _controller.close,
      ),
      onPause: () => _subscription?.pause(),
      onResume: () => _subscription?.resume(),
      onCancel: () => _subscription?.cancel(),
    );
    restart();
  }

  /// How long the body may go without a [restart].
  final Duration bound;

  late final StreamController<List<int>> _controller;
  StreamSubscription<List<int>>? _subscription;
  Timer? _timer;

  /// Whether the body ended because [bound] passed.
  bool get endedIdle => _endedIdle;
  bool _endedIdle = false;

  /// The body, as the parser reads it.
  Stream<List<int>> get stream => _controller.stream;

  /// Starts [bound] over.
  void restart() {
    _timer?.cancel();
    _timer = Timer(bound, _end);
  }

  /// Stops the clock, once the body is no longer read.
  void dispose() => _timer?.cancel();

  void _end() {
    _endedIdle = true;
    // The connection is dropped on purpose, so a failure to tear it down
    // changes nothing for the run; it is logged rather than left to reach the
    // zone unhandled.
    unawaited(
      _subscription?.cancel().catchError((Object error, StackTrace stackTrace) {
        _logger.warning(
          'Releasing an idle followed stream failed',
          stackTrace: stackTrace,
          attributes: {'failure': describeFailure(error)},
        );
      }),
    );
    unawaited(_controller.close());
  }
}
