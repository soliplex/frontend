import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:soliplex_agent/soliplex_agent.dart' hide AuthException;
import 'package:soliplex_client/soliplex_client.dart'
    show
        FileUpload,
        HttpTransport,
        Quiz,
        QuizAnswerResult,
        RagDocument,
        RunInfo,
        SoliplexApi,
        UrlBuilder,
        WorkdirFile;
import 'package:soliplex_client/src/application/run_store.dart'
    show ThreadListing;
import 'package:soliplex_logging/soliplex_logging.dart' show LoggerFactory;

import 'package:flutter/material.dart';
import 'package:soliplex_frontend/src/core/app_identity.dart';
import 'package:soliplex_frontend/src/core/stored_flag.dart';
import 'package:soliplex_frontend/src/modules/auth/inactivity_logout_storage.dart';
import 'package:soliplex_frontend/src/modules/auth/platform/auth_flow.dart';
import 'package:soliplex_frontend/src/modules/auth/pre_auth_state.dart';
import 'package:soliplex_frontend/src/modules/auth/server_entry.dart';
import 'package:soliplex_frontend/src/modules/auth/server_storage.dart';

/// A servers signal that never changes, for constructing eviction-aware
/// managers and registries in tests that don't exercise eviction.
ReadonlySignal<Map<String, ServerEntry>> emptyServers() =>
    Signal<Map<String, ServerEntry>>({});

/// `ThreadViewState.followRun` for a view whose history never reports a run
/// in progress. It throws if called, but the view catches the throw, so a test
/// that does meet a run in progress does not fail on it.
Future<AgentSession> neverFollowed(String runId) =>
    throw StateError('Unexpected run in progress: $runId');

/// Minimal app identity for widget tests: a trivial inline logo (no asset
/// loading) plus a placeholder name.
AppIdentity testIdentity() => const AppIdentity(
      appName: 'Test App',
      logoLight: Icon(Icons.bolt),
    );

/// Hands out clients that answer only `GET /user/authz`, counting the asks
/// across all of them.
///
/// One client per server, because a `ServerManager` builds one per entry and a
/// shared instance would let a second server's unrelated request reach the
/// stub. The count is shared, and is what a test asserts when it cares whether
/// an answer was reused or re-fetched — the backend writes an audit record per
/// ask, so a second ask is a server-side side effect, not a wasted round trip.
class AuthzOnlyClients {
  AuthzOnlyClients({this.isAdminUser = true});

  /// The verdict every client hands back.
  final bool isAdminUser;

  int calls = 0;

  FakeHttpClient create() => FakeHttpClient()
    ..onRequest = (method, uri) async {
      if (!uri.path.endsWith('/user/authz')) {
        throw UnimplementedError(uri.path);
      }
      calls++;
      return HttpResponse(
        statusCode: 200,
        bodyBytes:
            Uint8List.fromList(utf8.encode('{"is_admin_user": $isAdminUser}')),
        headers: const {'content-type': 'application/json'},
      );
    };
}

/// Minimal HTTP client with configurable responses.
///
/// By default, throws [UnimplementedError] on every call.
/// Set [onRequest] to return controlled responses for testing.
class FakeHttpClient extends SoliplexHttpClient {
  bool closeCalled = false;

  Future<HttpResponse> Function(String method, Uri uri)? onRequest;

  @override
  Future<HttpResponse> request(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
    Duration? timeout,
    CancelToken? cancelToken,
  }) {
    if (onRequest != null) return onRequest!(method, uri);
    throw UnimplementedError('FakeHttpClient.request');
  }

  @override
  Future<StreamedHttpResponse> requestStream(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
    CancelToken? cancelToken,
  }) {
    throw UnimplementedError('FakeHttpClient.requestStream');
  }

  @override
  void close() {
    closeCalled = true;
  }
}

/// Token refresh service backed by a FakeHttpClient.
/// Override [nextResult] to control test outcomes.
class FakeTokenRefreshService extends TokenRefreshService {
  FakeTokenRefreshService() : super(httpClient: FakeHttpClient());

  TokenRefreshResult? nextResult;

  @override
  Future<TokenRefreshResult> refresh({
    required String discoveryUrl,
    required String refreshToken,
    required String clientId,
  }) async {
    if (nextResult != null) return nextResult!;
    throw StateError('FakeTokenRefreshService: set nextResult before calling');
  }
}

/// HTTP observer that collects events for assertions.
class FakeHttpObserver implements HttpObserver {
  final List<HttpEvent> events = [];

  @override
  void onRequest(HttpRequestEvent event) => events.add(event);
  @override
  void onResponse(HttpResponseEvent event) => events.add(event);
  @override
  void onError(HttpErrorEvent event) => events.add(event);
  @override
  void onStreamStart(HttpStreamStartEvent event) => events.add(event);
  @override
  void onStreamEnd(HttpStreamEndEvent event) => events.add(event);
}

/// Fake AuthFlow for testing consumers that depend on AuthFlow.
class FakeAuthFlow implements AuthFlow {
  AuthResult? nextResult;
  AuthException? nextError;
  bool throwRedirectInitiated = false;
  bool endSessionCalled = false;
  String? lastEndSessionDiscoveryUrl;

  /// If set, [endSession] throws this exception after awaiting any
  /// pending [endSessionCompleter], instead of returning normally.
  Exception? endSessionError;

  /// If set, [endSession] awaits this completer before returning or
  /// throwing. Lets tests pin in-flight UI state (e.g. spinner on the
  /// row while the IdP round-trip is outstanding).
  Completer<void>? endSessionCompleter;

  /// Captures the [forceLoginPrompt] value from the most recent
  /// [authenticate] call so tests can assert it was threaded through.
  bool lastForceLoginPrompt = false;

  /// The [callbackState] of the most recent [authenticate] call.
  String? lastCallbackState;

  @override
  Future<AuthResult> authenticate(
    AuthProviderConfig provider, {
    required String callbackState,
    Uri? backendUrl,
    bool forceLoginPrompt = false,
  }) async {
    lastForceLoginPrompt = forceLoginPrompt;
    lastCallbackState = callbackState;
    if (throwRedirectInitiated) throw const AuthRedirectInitiated();
    if (nextError != null) throw nextError!;
    if (nextResult != null) return nextResult!;
    throw StateError('FakeAuthFlow: set nextResult or nextError');
  }

  @override
  Future<void> endSession({
    required String discoveryUrl,
    required String? endSessionEndpoint,
    required String? idToken,
    required String clientId,
  }) async {
    endSessionCalled = true;
    lastEndSessionDiscoveryUrl = discoveryUrl;
    if (endSessionCompleter != null) await endSessionCompleter!.future;
    if (endSessionError != null) throw endSessionError!;
  }
}

/// AuthFlow that calls a callback during endSession for order verification.
class RecordingAuthFlow implements AuthFlow {
  RecordingAuthFlow({this.onEndSession, this.endSessionError});

  final void Function()? onEndSession;

  /// If set, [endSession] throws this exception instead of returning.
  final Exception? endSessionError;

  bool endSessionCalled = false;
  String? lastEndSessionEndpoint;
  String? lastIdToken;

  @override
  Future<AuthResult> authenticate(
    AuthProviderConfig provider, {
    required String callbackState,
    Uri? backendUrl,
    bool forceLoginPrompt = false,
  }) async {
    throw StateError('RecordingAuthFlow: authenticate not configured');
  }

  @override
  Future<void> endSession({
    required String discoveryUrl,
    required String? endSessionEndpoint,
    required String? idToken,
    required String clientId,
  }) async {
    endSessionCalled = true;
    lastEndSessionEndpoint = endSessionEndpoint;
    lastIdToken = idToken;
    onEndSession?.call();
    if (endSessionError != null) throw endSessionError!;
  }
}

/// One recorded [FakeSoliplexApi.getRunFeedback] call.
typedef RequestedRunFeedback = ({
  String roomId,
  String threadId,
  String runId,
});

/// One recorded [FakeSoliplexApi.submitFeedback] call.
typedef SubmittedFeedback = ({
  String roomId,
  String threadId,
  String runId,
  FeedbackType feedback,
  String? reason,
});

/// SoliplexApi with a controllable getRooms response.
///
/// All other methods throw [UnimplementedError].
class FakeSoliplexApi extends SoliplexApi {
  FakeSoliplexApi()
      : super(
          transport: HttpTransport(client: FakeHttpClient()),
          urlBuilder: UrlBuilder('https://fake.example.com/api/v1'),
        );

  List<Room>? nextRooms;
  Room? nextRoom;
  Exception? nextError;
  int getRoomsCallCount = 0;

  /// When set, [getRooms] awaits this before returning, letting a test hold a
  /// rooms fetch in flight (e.g. to exercise the rail's staleness guard).
  Completer<void>? roomsGate;

  /// The answer [getIsAdminUser] returns. Defaults to an administrator, so a
  /// test that does not set it still exercises the upload controls.
  bool nextIsAdminUser = true;

  /// Thrown by [getIsAdminUser] when set and [isAdminUserGate] is not — a
  /// gated request fails through its own completer instead. Not typed
  /// [Exception]: a closed client throws an [Error], and that path is the one
  /// worth feeding.
  Object? nextIsAdminUserThrow;

  /// When set, [getIsAdminUser] awaits this before answering, so a test can
  /// hold a request in flight.
  Completer<bool>? isAdminUserGate;

  int getIsAdminUserCallCount = 0;

  @override
  Future<bool> getIsAdminUser({CancelToken? cancelToken}) async {
    getIsAdminUserCallCount++;
    final gate = isAdminUserGate;
    if (gate != null) return gate.future;
    if (nextIsAdminUserThrow != null) throw nextIsAdminUserThrow!;
    return nextIsAdminUser;
  }

  /// The answer [reloadRoomConfigs] returns. Defaults to a reload that
  /// changed nothing.
  RoomConfigsReloaded nextRoomReload =
      const RoomConfigsReloaded(added: [], removed: [], changed: []);

  /// Thrown by [reloadRoomConfigs] when set.
  Object? nextRoomReloadThrow;

  /// When set, [reloadRoomConfigs] awaits this before answering, so a test can
  /// hold a reload in flight.
  Completer<void>? roomReloadGate;

  int reloadRoomConfigsCallCount = 0;

  @override
  Future<RoomConfigsReloaded> reloadRoomConfigs({
    CancelToken? cancelToken,
  }) async {
    reloadRoomConfigsCallCount++;
    await roomReloadGate?.future;
    if (nextRoomReloadThrow != null) throw nextRoomReloadThrow!;
    return nextRoomReload;
  }

  List<RagDocument>? nextDocuments;
  Exception? nextDocumentsError;
  String? nextMcpToken;
  Exception? nextMcpTokenError;

  /// The record [getRunUsage] answers with, for the run it names only. Null,
  /// or a request for another run, means the run recorded none, which is what
  /// a run that never reached the model produces.
  RunUsage? nextRunUsage;

  /// The run ids [getRunUsage] was asked about, in order.
  final List<String> runUsageRequests = [];

  @override
  Future<RunUsage?> getRunUsage(
    String roomId,
    String threadId,
    String runId, {
    CancelToken? cancelToken,
  }) async {
    runUsageRequests.add(runId);
    final usage = nextRunUsage;
    return usage != null && usage.runId == runId ? usage : null;
  }

  List<ThreadInfo>? nextThreads;

  /// When set, [getThreads] awaits this before answering, so a test can hold
  /// a thread list fetch in flight.
  Completer<void>? threadsGate;
  Exception? nextThreadsError;

  /// How many times [getThreads] was invoked, for refresh/coalesce assertions.
  int getThreadsCallCount = 0;

  /// Every thread [getAllThreads] pages over, in backend order. The fake
  /// pages through this with a cursor (the next index, as text) so a test
  /// can exercise real paging by seeding more threads than one page holds.
  List<ThreadInfo>? allThreads;
  Exception? nextAllThreadsError;

  /// How many times [getAllThreads] was invoked, for load-more assertions.
  int getAllThreadsCallCount = 0;

  /// The (limit, cursor) of each [getAllThreads] call, in order.
  final List<
      ({
        int limit,
        String? cursor,
        List<int>? labelIds,
        bool unlabeled,
        String? query,
      })> allThreadsCalls = [];

  /// When set, [getAllThreads] awaits this before returning, letting a test
  /// hold a page in flight to prove overlapping loads are refused.
  Completer<void>? allThreadsGate;

  /// When set, [getAllThreads] returns at most this many threads per page,
  /// whatever the limit asked for, as a backend that filters after paging
  /// can.
  int? allThreadsPageCap;

  final Map<String, List<Completer<void>>> _held = {};

  /// Holds the next call to [method] in flight until the returned
  /// completer completes.
  ///
  /// Unlike [allThreadsGate], each hold belongs to one call: calls take
  /// the holds in the order they are made, and a test can release them in
  /// any order, which is what a stale response landing late looks like.
  /// Covers `getAllThreads`, `getLabels`, `createLabel`, `updateLabel`
  /// and `deleteLabel`.
  Completer<void> holdNext(String method) {
    final hold = Completer<void>();
    (_held[method] ??= []).add(hold);
    return hold;
  }

  Future<void> _awaitHold(String method) async {
    final holds = _held[method];
    if (holds == null || holds.isEmpty) return;
    await holds.removeAt(0).future;
  }

  /// The label catalogue [getLabels] returns.
  ///
  /// Defaults to empty rather than throwing, like [allThreads] and for the
  /// same reason: the lobby loads the catalogue on every render, so tests
  /// about anything else would otherwise all have to stub it.
  List<ThreadLabel> labels = [];
  Exception? nextLabelsError;

  /// Errors for the individual mutations, so a test can fail one without
  /// breaking the read that populates the list.
  Exception? nextCreateLabelError;
  Exception? nextUpdateLabelError;
  Exception? nextDeleteLabelError;
  Exception? nextSetThreadLabelsError;

  /// The arguments of each mutation, in order.
  final List<({String name, String? color})> createLabelCalls = [];
  final List<({int id, String? name, String? color})> updateLabelCalls = [];
  final List<int> deleteLabelCalls = [];
  final List<({String roomId, String threadId, List<int> labelIds})>
      setThreadLabelsCalls = [];

  /// Allocates ids for labels the fake creates.
  int _nextLabelId = 1;

  /// [getRoomsStats] result: the activity batch keyed by room id. Lets a test
  /// give rooms distinct last-activity timestamps (e.g. for activity sorting).
  Map<String, RoomStats> roomsStats = {};

  /// When set, [getRoomsStats] throws it (e.g. a 404 from a pre-stats backend).
  Exception? nextRoomsStatsError;

  /// When set, [getRoomsStats] awaits this before returning, letting a test
  /// hold the activity batch in flight (to trigger a cancellation mid-fetch,
  /// or fire repeat reconciles while one request is pending).
  Completer<void>? roomsStatsGate;

  /// How many times [getRoomsStats] was invoked, for coalesce assertions.
  int getRoomsStatsCallCount = 0;

  /// What the next loads read. Null reads [nextThreadHistory] instead.
  RunStore? nextThreadRuns;

  /// What the thread holds when it has no runs.
  ThreadHistory? nextThreadHistory;
  Exception? nextThreadHistoryError;

  /// When set, [getThreadRuns] awaits this before returning, letting a test
  /// hold a thread's load in flight.
  Completer<void>? threadRunsGate;
  (ThreadInfo, Map<String, dynamic>)? nextCreateThread;
  Exception? nextCreateThreadError;

  Exception? nextDeleteThreadError;
  int deleteThreadCallCount = 0;
  String? lastDeletedThreadId;

  Exception? nextUpdateMetadataError;
  int updateMetadataCallCount = 0;
  String? lastUpdatedThreadId;
  String? lastUpdatedName;
  String? lastUpdatedDescription;

  @override
  Future<List<Room>> getRooms({CancelToken? cancelToken}) async {
    getRoomsCallCount++;
    if (roomsGate != null) await roomsGate!.future;
    if (nextError != null) throw nextError!;
    if (nextRooms != null) return nextRooms!;
    throw StateError(
        'FakeSoliplexApi: set nextRooms or nextError before calling');
  }

  @override
  Future<Room> getRoom(String roomId, {CancelToken? cancelToken}) async {
    if (nextError != null) throw nextError!;
    if (nextRoom != null) return nextRoom!;
    throw StateError(
        'FakeSoliplexApi: set nextRoom or nextError before calling');
  }

  @override
  Future<List<ThreadInfo>> getThreads(
    String roomId, {
    CancelToken? cancelToken,
  }) async {
    getThreadsCallCount++;
    await threadsGate?.future;
    if (nextThreadsError != null) throw nextThreadsError!;
    if (nextThreads != null) return nextThreads!;
    throw StateError('FakeSoliplexApi: set nextThreads or nextThreadsError');
  }

  @override
  Future<ThreadPage> getAllThreads({
    required int limit,
    String? cursor,
    List<int>? labelIds,
    bool unlabeled = false,
    String? query,
    CancelToken? cancelToken,
  }) async {
    getAllThreadsCallCount++;
    allThreadsCalls.add((
      limit: limit,
      cursor: cursor,
      labelIds: labelIds,
      unlabeled: unlabeled,
      query: query,
    ));
    if (allThreadsGate != null) await allThreadsGate!.future;
    await _awaitHold('getAllThreads');
    if (nextAllThreadsError != null) throw nextAllThreadsError!;

    // Unlike the other fakes, an unset listing yields an empty page rather
    // than throwing: the lobby builds its threads tab on every render, so
    // the many tests that only care about rooms would otherwise all have
    // to stub a listing they never look at.
    //
    // Filtering is applied here rather than only recorded, so a test can
    // assert on what a filtered listing actually renders. 'labelIds' is
    // an "any of" match, 'unlabeled' one more alternative beside it, and
    // neither given means unfiltered, mirroring the backend.
    var all = allThreads ?? const <ThreadInfo>[];
    final wanted = (labelIds ?? const <int>[]).toSet();
    if (wanted.isNotEmpty || unlabeled) {
      all = all
          .where(
            (t) =>
                (unlabeled && t.labels.isEmpty) ||
                t.labels.any((l) => wanted.contains(l.id)),
          )
          .toList(growable: false);
    }
    final trimmed = query?.trim() ?? '';
    if (trimmed.isNotEmpty) {
      final needle = trimmed.toLowerCase();
      all = all
          .where((t) => t.name.toLowerCase().contains(needle))
          .toList(growable: false);
    }

    final start = cursor == null ? 0 : int.parse(cursor);
    final end = (start + (allThreadsPageCap ?? limit)).clamp(0, all.length);
    return ThreadPage(
      threads: all.sublist(start, end),
      nextCursor: end < all.length ? '$end' : null,
    );
  }

  @override
  Future<List<ThreadLabel>> getLabels({CancelToken? cancelToken}) async {
    await _awaitHold('getLabels');
    if (nextLabelsError != null) throw nextLabelsError!;
    return List.unmodifiable(labels);
  }

  @override
  Future<ThreadLabel> createLabel({
    required String name,
    String? color,
    CancelToken? cancelToken,
  }) async {
    createLabelCalls.add((name: name, color: color));
    await _awaitHold('createLabel');
    if (nextCreateLabelError != null) throw nextCreateLabelError!;
    final created = ThreadLabel(
      id: _nextLabelId++,
      name: name,
      // Mirrors the server: an unnamed colour is derived, never blank.
      color: color ?? '#42D76D',
      usageCount: 0,
    );
    labels = [...labels, created];
    return created;
  }

  @override
  Future<ThreadLabel> updateLabel(
    int labelId, {
    String? name,
    String? color,
    CancelToken? cancelToken,
  }) async {
    updateLabelCalls.add((id: labelId, name: name, color: color));
    await _awaitHold('updateLabel');
    if (nextUpdateLabelError != null) throw nextUpdateLabelError!;
    final existing = labels.firstWhere((label) => label.id == labelId);
    final updated = existing.copyWith(name: name, color: color);
    labels = [
      for (final label in labels)
        if (label.id == labelId) updated else label,
    ];
    return updated;
  }

  @override
  Future<void> deleteLabel(int labelId, {CancelToken? cancelToken}) async {
    deleteLabelCalls.add(labelId);
    await _awaitHold('deleteLabel');
    if (nextDeleteLabelError != null) throw nextDeleteLabelError!;
    labels = [
      for (final label in labels)
        if (label.id != labelId) label,
    ];
  }

  @override
  Future<ThreadInfo> setThreadLabels(
    String roomId,
    String threadId, {
    required List<int> labelIds,
    CancelToken? cancelToken,
  }) async {
    setThreadLabelsCalls
        .add((roomId: roomId, threadId: threadId, labelIds: labelIds));
    if (nextSetThreadLabelsError != null) throw nextSetThreadLabelsError!;

    final wanted = labelIds.toSet();
    final attached = [
      for (final label in labels)
        if (wanted.contains(label.id)) label,
    ];

    final existing = (allThreads ?? const <ThreadInfo>[])
        .where((thread) => thread.id == threadId)
        .firstOrNull;
    final updated = (existing ??
            ThreadInfo(
              id: threadId,
              roomId: roomId,
              createdAt: DateTime.utc(2026),
            ))
        .copyWith(labels: attached);

    // Reflected back into the listing, so a test can assert that the tab
    // repaints from the write rather than needing a refetch.
    if (allThreads != null) {
      allThreads = [
        for (final thread in allThreads!)
          if (thread.id == threadId) updated else thread,
      ];
    }
    return updated;
  }

  /// Thrown by [getThread] when set.
  Exception? nextGetThreadError;

  /// The thread ids [getThread] was asked for, in order.
  final List<String> getThreadCalls = [];

  /// Answers from [allThreads], then [nextThreads], so a thread a test
  /// relabels behind the client's back (as the assistant would) reads back
  /// with its new labels.
  @override
  Future<ThreadInfo> getThread(
    String roomId,
    String threadId, {
    CancelToken? cancelToken,
  }) async {
    getThreadCalls.add(threadId);
    if (nextGetThreadError != null) throw nextGetThreadError!;
    final found = [...?allThreads, ...?nextThreads]
        .where((thread) => thread.id == threadId)
        .firstOrNull;
    if (found == null) {
      throw NotFoundException(message: 'No thread $threadId');
    }
    return found;
  }

  @override
  Future<Map<String, RoomStats>> getRoomsStats({
    CancelToken? cancelToken,
  }) async {
    getRoomsStatsCallCount++;
    if (roomsStatsGate != null) {
      await roomsStatsGate!.future;
    }
    if (nextRoomsStatsError != null) throw nextRoomsStatsError!;
    return roomsStats;
  }

  @override
  Future<RunStore> getThreadRuns(
    String roomId,
    String threadId, {
    CancelToken? cancelToken,
  }) async {
    if (threadRunsGate case final gate?) await gate.future;
    if (nextThreadHistoryError != null) throw nextThreadHistoryError!;
    if (nextThreadRuns case final runs?) return runs;
    if (nextThreadHistory case final history?) {
      return RunStore.holding(threadId, history);
    }
    throw StateError('FakeSoliplexApi: set nextThreadRuns, nextThreadHistory '
        'or nextThreadHistoryError');
  }

  /// The profiles [getSseDeliveryProfiles] answers with.
  List<SseDeliveryProfile> sseDeliveryProfiles = const [];

  /// Thrown by [getSseDeliveryProfiles] when set; cleared by the throw, so
  /// the next lookup answers with [sseDeliveryProfiles].
  Object? nextSseDeliveryProfilesError;

  int sseDeliveryProfilesCallCount = 0;

  /// When set, [getSseDeliveryProfiles] awaits this before answering with the
  /// profiles set when it was called, so a test can hold a lookup in flight;
  /// an error set while it is held is thrown when it opens.
  Completer<void>? sseDeliveryProfilesGate;

  @override
  Future<List<SseDeliveryProfile>> getSseDeliveryProfiles({
    CancelToken? cancelToken,
  }) async {
    sseDeliveryProfilesCallCount++;
    final answer = sseDeliveryProfiles;
    final gate = sseDeliveryProfilesGate;
    if (gate != null) await gate.future;
    final error = nextSseDeliveryProfilesError;
    if (error != null) {
      nextSseDeliveryProfilesError = null;
      throw error;
    }
    return answer;
  }

  RunInfo? nextCreateRun;

  /// When set, [createRun] waits for it, holding a send before its run starts.
  Completer<void>? createRunGate;

  /// The parent the last [createRun] named.
  String? lastParentRunId;

  @override
  Future<RunInfo> createRun(
    String roomId,
    String threadId, {
    String? parentRunId,
    CancelToken? cancelToken,
  }) async {
    lastParentRunId = parentRunId;
    if (createRunGate != null) await createRunGate!.future;
    if (nextCreateRun != null) return nextCreateRun!;
    throw StateError('FakeSoliplexApi: set nextCreateRun');
  }

  @override
  Future<(ThreadInfo, Map<String, dynamic>)> createThread(
    String roomId, {
    String? name,
    CancelToken? cancelToken,
  }) async {
    if (nextCreateThreadError != null) throw nextCreateThreadError!;
    if (nextCreateThread != null) return nextCreateThread!;
    throw StateError(
      'FakeSoliplexApi: set nextCreateThread or nextCreateThreadError',
    );
  }

  @override
  Future<void> deleteThread(
    String roomId,
    String threadId, {
    CancelToken? cancelToken,
  }) async {
    deleteThreadCallCount++;
    lastDeletedThreadId = threadId;
    if (nextDeleteThreadError != null) throw nextDeleteThreadError!;
  }

  @override
  Future<void> updateThreadMetadata(
    String roomId,
    String threadId, {
    String? name,
    String? description,
    CancelToken? cancelToken,
  }) async {
    updateMetadataCallCount++;
    lastUpdatedThreadId = threadId;
    lastUpdatedName = name;
    lastUpdatedDescription = description;
    if (nextUpdateMetadataError != null) throw nextUpdateMetadataError!;
  }

  @override
  Future<List<RagDocument>> getDocuments(
    String roomId, {
    CancelToken? cancelToken,
  }) async {
    if (nextDocumentsError != null) throw nextDocumentsError!;
    return nextDocuments ?? const [];
  }

  List<FileUpload>? nextRoomUploads;
  Exception? nextRoomUploadsError;
  List<FileUpload>? nextThreadUploads;
  Exception? nextThreadUploadsError;
  int getRoomUploadsCount = 0;
  int getThreadUploadsCount = 0;

  @override
  Future<List<FileUpload>> getRoomUploads(
    String roomId, {
    CancelToken? cancelToken,
  }) async {
    getRoomUploadsCount++;
    if (nextRoomUploadsError != null) throw nextRoomUploadsError!;
    return nextRoomUploads ?? const [];
  }

  /// What [getRoomUploadFile] answers, by filename; a name not here is a 404.
  final Map<String, Uint8List> roomUploadBytes = {};

  @override
  Future<Uint8List> getRoomUploadFile(
    String roomId,
    String filename, {
    Duration? timeout,
    CancelToken? cancelToken,
    DownloadProgress? onProgress,
  }) async =>
      roomUploadBytes[filename] ??
      (throw NotFoundException(message: 'No room upload: $filename'));

  /// What [getThreadUploadFile] answers, by thread and filename; a pair not here
  /// is a 404.
  final Map<(String, String), Uint8List> threadUploadBytes = {};

  @override
  Future<Uint8List> getThreadUploadFile(
    String roomId,
    String threadId,
    String filename, {
    Duration? timeout,
    CancelToken? cancelToken,
    DownloadProgress? onProgress,
  }) async =>
      threadUploadBytes[(threadId, filename)] ??
      (throw NotFoundException(message: 'No thread upload: $filename'));

  /// The room each delete was sent to, in order.
  final List<String> deletedRoomUploadRoomIds = [];

  /// Drops the file from [nextRoomUploads], as the server would.
  @override
  Future<void> deleteRoomUpload(
    String roomId,
    String filename, {
    CancelToken? cancelToken,
  }) async {
    deletedRoomUploadRoomIds.add(roomId);
    nextRoomUploads = [
      for (final upload in nextRoomUploads ?? const <FileUpload>[])
        if (upload.filename != filename) upload,
    ];
  }

  @override
  Future<List<FileUpload>> getThreadUploads(
    String roomId,
    String threadId, {
    CancelToken? cancelToken,
  }) async {
    getThreadUploadsCount++;
    if (nextThreadUploadsError != null) throw nextThreadUploadsError!;
    return nextThreadUploads ?? const [];
  }

  List<WorkdirFile>? nextWorkdirFiles;
  Exception? nextWorkdirFilesError;

  /// When set, the next listing waits on it, then is answered as usual.
  Completer<void>? workdirFilesGate;

  /// The thread id of every listing request, in order.
  final workdirListRequests = <String>[];

  @override
  Future<List<WorkdirFile>> getThreadWorkdirFiles(
    String roomId,
    String threadId, {
    CancelToken? cancelToken,
  }) async {
    workdirListRequests.add(threadId);
    final gate = workdirFilesGate;
    if (gate != null) {
      workdirFilesGate = null;
      await gate.future;
    }
    final error = nextWorkdirFilesError;
    if (error != null) throw error;
    return nextWorkdirFiles ?? const [];
  }

  /// When set, a file's bytes wait on it; otherwise a file is empty.
  Completer<Uint8List>? workdirFileBytes;

  @override
  Future<Uint8List> getThreadWorkdirFile(
    String roomId,
    String threadId,
    String filename, {
    CancelToken? cancelToken,
    DownloadProgress? onProgress,
  }) =>
      workdirFileBytes?.future ?? Future.value(Uint8List(0));

  @override
  Future<String> getMcpToken(String roomId, {CancelToken? cancelToken}) async {
    if (nextMcpTokenError != null) throw nextMcpTokenError!;
    return nextMcpToken ?? 'fake-token';
  }

  Quiz? nextQuiz;
  Exception? nextQuizError;
  QuizAnswerResult? nextQuizAnswerResult;
  Exception? nextQuizAnswerError;
  Object? nextQuizAnswerThrowable;

  @override
  Future<Quiz> getQuiz(
    String roomId,
    String quizId, {
    CancelToken? cancelToken,
  }) async {
    if (nextQuizError != null) throw nextQuizError!;
    if (nextQuiz != null) return nextQuiz!;
    throw StateError('FakeSoliplexApi: set nextQuiz or nextQuizError');
  }

  Completer<QuizAnswerResult>? submitQuizAnswerCompleter;
  int submitQuizAnswerCallCount = 0;

  @override
  Future<QuizAnswerResult> submitQuizAnswer(
    String roomId,
    String quizId,
    String questionId,
    String answer, {
    CancelToken? cancelToken,
  }) async {
    submitQuizAnswerCallCount++;
    if (submitQuizAnswerCompleter != null) {
      return submitQuizAnswerCompleter!.future;
    }
    if (nextQuizAnswerThrowable != null) throw nextQuizAnswerThrowable!;
    if (nextQuizAnswerError != null) throw nextQuizAnswerError!;
    if (nextQuizAnswerResult != null) return nextQuizAnswerResult!;
    throw StateError(
      'FakeSoliplexApi: set nextQuizAnswerResult or nextQuizAnswerError',
    );
  }

  /// The record [getRunFeedback] answers with. Null means no record on file.
  RunFeedback? nextRunFeedback;

  /// Thrown by [getRunFeedback] when set.
  Object? nextRunFeedbackError;

  /// Every [getRunFeedback] call, in order.
  final List<RequestedRunFeedback> requestedRunFeedback = [];

  @override
  Future<RunFeedback?> getRunFeedback(
    String roomId,
    String threadId,
    String runId, {
    CancelToken? cancelToken,
  }) async {
    requestedRunFeedback
        .add((roomId: roomId, threadId: threadId, runId: runId));
    if (nextRunFeedbackError != null) throw nextRunFeedbackError!;
    return nextRunFeedback;
  }

  Object? nextSubmitFeedbackError;

  /// Every [submitFeedback] call, in order.
  final List<SubmittedFeedback> submittedFeedback = [];

  @override
  Future<void> submitFeedback(
    String roomId,
    String threadId,
    String runId,
    FeedbackType feedback, {
    String? reason,
    CancelToken? cancelToken,
  }) async {
    submittedFeedback.add((
      roomId: roomId,
      threadId: threadId,
      runId: runId,
      feedback: feedback,
      reason: reason,
    ));
    if (nextSubmitFeedbackError != null) throw nextSubmitFeedbackError!;
  }
}

/// AgUiStreamClient that throws [UnimplementedError] for all calls.
///
/// Sufficient for constructing a [ServerConnection] in tests that don't
/// exercise streaming.
class FakeAgUiStreamClient extends AgUiStreamClient {
  FakeAgUiStreamClient()
      : super(
          httpTransport: HttpTransport(client: FakeHttpClient()),
          urlBuilder: UrlBuilder('https://fake.example.com/api/v1'),
        );
}

/// AgUiStreamClient that keeps every run's input and answers with a stream
/// that ends at once, so a test can read what a send put on the wire.
class RecordingAgUiStreamClient extends FakeAgUiStreamClient {
  final inputs = <SimpleRunAgentInput>[];

  @override
  Stream<DecodeOutcome> runAgent(
    String endpoint,
    SimpleRunAgentInput input, {
    CancelToken? cancelToken,
    ResumePolicy? resumePolicy,
    void Function(ReconnectStatus)? onReconnectStatus,
  }) {
    inputs.add(input);
    return const Stream.empty();
  }
}

/// A thread whose only run is [runId], asked [question] and still going on the
/// backend, as the API reads it.
RunStore threadWithRunInProgress({
  required String runId,
  required UserMessage question,
}) =>
    RunStore(
      'thread-1',
      records: [
        RunRecord(
          runId: runId,
          parentRunId: null,
          input: [
            question.toJson(),
          ],
          state: const {},
          events: const [],
          created: DateTime.utc(2026),
          finished: false,
        ),
      ],
    );

/// Thread [threadId] as the backend lists it before anything is sent on its
/// initial run, [runId].
RunStore threadWithUnusedRun(String threadId, String runId) => RunStore(
      threadId,
      listing: ThreadListing(
        documentFilter: null,
        databaseSources: null,
        scopeWarnings: const {},
        latestUsage: null,
        unusedInitialRunId: runId,
      ),
      records: [
        RunRecord(
          runId: runId,
          parentRunId: null,
          input: const [],
          state: const {},
          events: const [],
          created: DateTime.utc(2026),
          finished: false,
        ),
      ],
    );

/// A thread whose only run, [runId], is finished and was asked `Hello`, as the
/// API reads it: whole, or [lacking] its events to a lost connection.
RunStore threadWithFinishedRun({
  required bool lacking,
  String runId = 'run-1',
}) =>
    RunStore(
      'thread-1',
      records: [
        RunRecord(
          runId: runId,
          parentRunId: null,
          input: [UserMessage(id: 'u-1', content: 'Hello').toJson()],
          state: const {},
          events: [
            if (!lacking)
              for (final event in [
                RunStartedEvent(threadId: 'thread-1', runId: runId),
                TextMessageStartEvent(messageId: 'a-1'),
                TextMessageContentEvent(messageId: 'a-1', delta: 'Hi there'),
                TextMessageEndEvent(messageId: 'a-1'),
                RunFinishedEvent(threadId: 'thread-1', runId: runId),
              ])
                DecodedEvent(event, const {}),
          ],
          created: DateTime.utc(2026),
          finished: true,
          fetchError: lacking
              ? const NetworkException(message: 'Connection failed')
              : null,
        ),
      ],
    );

/// Stream client for a thread with a run still going on the backend: the
/// test feeds that run's events through [followed], and every send's input
/// is kept, as [RecordingAgUiStreamClient] keeps it.
class FollowableAgUiStreamClient extends RecordingAgUiStreamClient {
  StreamController<DecodeOutcome> followed = StreamController<DecodeOutcome>();

  @override
  Stream<DecodeOutcome> followRun(
    String endpoint,
    String runId, {
    CancelToken? cancelToken,
    void Function(ReconnectStatus)? onReconnectStatus,
  }) =>
      followed.stream;
}

/// AgentSession fake whose terminal state and result future are
/// controlled by the test. Without [completeAsCancelled] /
/// [completeWithoutTransition], the session never terminates — handy
/// for asserting widget state while a session is "in flight".
class ManualAgentSession implements AgentSession {
  ManualAgentSession(this.threadKey);

  @override
  final ThreadKey threadKey;
  final Completer<AgentResult> _resultCompleter = Completer<AgentResult>();
  final Signal<RunState> _runState = Signal<RunState>(const IdleState());
  final Signal<ReconnectStatus?> _reconnectStatus =
      Signal<ReconnectStatus?>(null);
  bool cancelCalled = false;

  @override
  AgentSessionState get state => AgentSessionState.spawning;

  @override
  Future<AgentResult> get result => _resultCompleter.future;

  @override
  ReadonlySignal<RunState> get runState => _runState;

  @override
  ReadonlySignal<ReconnectStatus?> get reconnectStatus => _reconnectStatus;

  @override
  T? getExtension<T extends SessionExtension>() => null;

  @override
  void cancel() {
    cancelCalled = true;
  }

  void emit(RunState state) => _runState.value = state;

  void completeAsCancelled() {
    _runState.value = CancelledState.preRun(threadKey: threadKey);
    _resultCompleter.complete(AgentFailure(
      threadKey: threadKey,
      reason: FailureReason.cancelled,
      error: 'cancelled',
    ));
  }

  /// Drives [runState] to a failure and resolves [result] to match, the way
  /// `AgentSession` does: the terminal state is published first, then the
  /// result completes in the same synchronous turn.
  void completeAsFailed({
    required FailureReason reason,
    String? runId,
    String error = 'boom',
  }) {
    _runState.value = runId == null
        ? FailedState.preRun(
            threadKey: threadKey,
            reason: reason,
            error: error,
          )
        : FailedState.duringRun(
            threadKey: threadKey,
            runId: runId,
            reason: reason,
            error: error,
          );
    _resultCompleter.complete(AgentFailure(
      threadKey: threadKey,
      reason: reason,
      error: error,
    ));
  }

  /// Drives [runState] to completion and resolves [result] to match, in the
  /// same order `AgentSession` does.
  void completeAsCompleted({
    required String runId,
    Conversation? conversation,
    String output = 'done',
  }) {
    _runState.value = CompletedState(
      threadKey: threadKey,
      runId: runId,
      conversation:
          conversation ?? Conversation.empty(threadId: threadKey.threadId),
    );
    _resultCompleter.complete(AgentSuccess(
      threadKey: threadKey,
      output: output,
      runId: runId,
    ));
  }

  /// Resolves [result] without driving [runState] into a terminal
  /// subtype. Used to exercise the contract-violation branch of
  /// `RunRegistry._outcomeFrom`.
  void completeWithoutTransition() {
    _resultCompleter.complete(AgentFailure(
      threadKey: threadKey,
      reason: FailureReason.cancelled,
      error: 'no transition',
    ));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Logger for tests. Uses soliplex_logging's LogManager.
Logger testLogger() {
  return LogManager.instance.getLogger('test');
}

/// A [StoredFlag] for a test, starting off. Every instance shares one key, so
/// a fresh one that loads reads what another stored.
StoredFlag testStoredFlag() =>
    StoredFlag(key: 'test_flag', label: 'the test flag', logger: testLogger());

/// PlatformConstraints for tests (native-like behavior).
class TestPlatformConstraints implements PlatformConstraints {
  @override
  bool get supportsParallelExecution => true;
  @override
  bool get supportsAsyncMode => false;
  @override
  int get maxConcurrentBridges => 10;
  @override
  bool get supportsReentrantInterpreter => true;
  @override
  int get maxConcurrentSessions => maxConcurrentBridges;
}

/// In-memory server storage for tests.
class InMemoryInactivityLogoutFlagStorage
    implements InactivityLogoutFlagStorage {
  final Set<String> marked = {};
  final List<String> isMarkedLog = [];
  final List<String> clearLog = [];

  @override
  Future<void> mark(String serverId) async {
    marked.add(serverId);
  }

  @override
  Future<bool> isMarked(String serverId) async {
    isMarkedLog.add(serverId);
    return marked.contains(serverId);
  }

  @override
  Future<void> clear(String serverId) async {
    clearLog.add(serverId);
    marked.remove(serverId);
  }
}

/// In-memory [PreAuthStateStorage]. [failSave] and [failClear] make those
/// calls throw, the way a full or unavailable platform store does.
class InMemoryPreAuthStateStorage implements PreAuthStateStorage {
  InMemoryPreAuthStateStorage({this.failSave = false, this.failClear = false});

  final bool failSave;
  final bool failClear;
  PreAuthState? saved;

  @override
  Future<void> save(PreAuthState state) async {
    if (failSave) throw Exception('store unavailable');
    saved = state;
  }

  @override
  Future<PreAuthState?> load() async => saved;

  @override
  Future<void> clear() async {
    if (failClear) throw Exception('store unavailable');
    saved = null;
  }
}

/// Fails every operation with [error], as unreadable or unwritable storage
/// would.
class FailingServerStorage implements ServerStorage {
  FailingServerStorage(this.error);

  final Object error;

  @override
  Future<Map<String, PersistedServer>> loadAll() => Future.error(error);

  @override
  Future<void> save(String serverId, PersistedServer data) =>
      Future.error(error);

  @override
  Future<void> delete(String serverId) => Future.error(error);
}

class InMemoryServerStorage implements ServerStorage {
  final Map<String, PersistedServer> _store = {};
  int saveCount = 0;

  /// When set, [save] and [delete] write only once it completes, so a test
  /// can hold a write pending.
  Future<void>? writesHeldUntil;

  /// When set, [delete] also waits for it, so a test can release saves while
  /// a delete stays pending.
  Future<void>? deletesHeldUntil;

  @override
  Future<void> save(String serverId, PersistedServer data) async {
    if (writesHeldUntil case final held?) await held;
    saveCount++;
    _store[serverId] = data;
  }

  @override
  Future<void> delete(String serverId) async {
    if (writesHeldUntil case final held?) await held;
    if (deletesHeldUntil case final held?) await held;
    _store.remove(serverId);
  }

  @override
  Future<Map<String, PersistedServer>> loadAll() async {
    return Map.unmodifiable(_store);
  }
}
