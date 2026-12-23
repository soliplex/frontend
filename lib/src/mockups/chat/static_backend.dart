import 'dart:async';

import 'package:soliplex_agent/soliplex_agent.dart' hide AuthException;
import 'package:soliplex_client/soliplex_client.dart';
import 'package:soliplex_logging/soliplex_logging.dart'
    show LogManager, LoggerFactory;

import '../../modules/auth/admin_status.dart';
import '../../modules/auth/auth_session.dart';
import '../../modules/auth/server_entry.dart';
import '../../modules/room/agent_runtime_manager.dart';
import '../../modules/room/execution_tracker_extension.dart';
import '../../modules/room/human_approval_extension.dart';
import '../../stores/run_registry.dart';
import '../../modules/room/upload_tracker_registry.dart';

/// Everything the chat screen talks to, answered from memory.
///
/// Mirrors the wiring in `buildStandardKit` — a [ServerEntry] whose
/// connection carries a [SoliplexApi] and an [AgUiStreamClient], the runtime
/// manager, the run and upload registries — with the network replaced by
/// [StaticSoliplexApi] and [ScriptedAgUiStreamClient]. Any request neither
/// stubs reaches [_NoNetworkClient] and throws, naming the request, so a
/// mockup that wanders off the stubbed surface fails visibly rather than
/// hanging on a socket.
class StaticBackend {
  StaticBackend({
    required this.api,
    String serverId = 'https://mock.soliplex.local',
    String alias = 'mock',
    String serverName = 'Mock server',
  }) {
    final client = _NoNetworkClient();
    entry = ServerEntry(
      serverId: serverId,
      alias: alias,
      serverUrl: Uri.parse(serverId),
      auth:
          AuthSession(refreshService: TokenRefreshService(httpClient: client)),
      httpClient: client,
      connection: ServerConnection(
        serverId: serverId,
        api: api,
        agUiStreamClient: ScriptedAgUiStreamClient(api),
      ),
      adminStatus: AdminStatus(api: api, serverId: serverId),
      requiresAuth: false,
      name: serverName,
    );
    servers = Signal<Map<String, ServerEntry>>({serverId: entry});
    runtimeManager = AgentRuntimeManager(
      platform: const NativePlatformConstraints(),
      toolRegistryResolver: (_) async => const ToolRegistry(),
      logger: LogManager.instance.getLogger('mockup.chat'),
      forwardedPropsFor: (_) => () => const {},
      sendFullHistory: () => false,
      extensionFactory: () async => [
        ExecutionTrackerExtension(
          logger: LogManager.instance.getLogger('mockup.chat.execution'),
        ),
        HumanApprovalExtension(),
      ],
      servers: servers,
    );
    registry = RunRegistry(servers: servers);
    uploadRegistry = UploadTrackerRegistry(servers: servers);
  }

  final StaticSoliplexApi api;
  late final ServerEntry entry;
  late final Signal<Map<String, ServerEntry>> servers;
  late final AgentRuntimeManager runtimeManager;
  late final RunRegistry registry;
  late final UploadTrackerRegistry uploadRegistry;

  Future<void> dispose() async {
    await runtimeManager.dispose();
    registry.dispose();
    uploadRegistry.dispose();
    servers.dispose();
  }
}

/// A [SoliplexApi] answered from the maps it is given. The maps are live:
/// creating, renaming or deleting a thread edits them, and a scripted reply
/// appends to a history, so leaving a thread and coming back shows what
/// happened there.
class StaticSoliplexApi extends SoliplexApi {
  StaticSoliplexApi({
    required this.rooms,
    required this.threads,
    required this.histories,
    this.documents = const {},
    List<ThreadLabel> labels = const [],
    this.isAdmin = true,
  })  : labels = [...labels],
        super(
          transport: HttpTransport(client: _NoNetworkClient()),
          urlBuilder: UrlBuilder('https://mock.soliplex.local/api/v1'),
        );

  final List<Room> rooms;

  /// Room id → its threads.
  final Map<String, List<ThreadInfo>> threads;

  /// Thread id → its history.
  final Map<String, ThreadHistory> histories;

  /// MOCKUP: the rooms [getAllThreads] keeps, or null for all of them. Set
  /// by the datasets mockup's threads list ahead of a fetch; it stands in
  /// for a `room_ids` query parameter the real endpoint does not have yet.
  Set<String>? roomFilter;

  /// Room id → its RAG corpus.
  final Map<String, List<RagDocument>> documents;

  /// Room id → files uploaded to the room; thread id → files uploaded to the
  /// thread. Both feed the composer's attached-files panel.
  final Map<String, List<FileUpload>> roomUploads = {};
  final Map<String, List<FileUpload>> threadUploads = {};

  /// The server's label catalogue.
  final List<ThreadLabel> labels;

  /// Whether upload controls show; the app gates them on admin status.
  final bool isAdmin;

  var _sequence = 0;
  String nextId(String prefix) => '$prefix-${++_sequence}';

  @override
  Future<List<Room>> getRooms({CancelToken? cancelToken}) async => rooms;

  @override
  Future<Room> getRoom(String roomId, {CancelToken? cancelToken}) async =>
      rooms.firstWhere((r) => r.id == roomId);

  @override
  Future<Map<String, RoomStats>> getRoomsStats({
    CancelToken? cancelToken,
  }) async =>
      {
        for (final room in rooms)
          room.id: RoomStats(
            lastActivity: threads[room.id]
                ?.map((t) => t.lastActivity ?? t.createdAt)
                .fold<DateTime?>(
                  null,
                  (a, b) => a == null || b.isAfter(a) ? b : a,
                ),
          ),
      };

  @override
  Future<List<ThreadInfo>> getThreads(
    String roomId, {
    CancelToken? cancelToken,
  }) async =>
      List.of(threads[roomId] ?? const []);

  @override
  Future<RunStore> getThreadRuns(
    String roomId,
    String threadId, {
    CancelToken? cancelToken,
  }) async =>
      switch (histories[threadId]) {
        final history? => RunStore.holding(threadId, history),
        null => RunStore(threadId),
      };

  @override
  Future<List<RagDocument>> getDocuments(
    String roomId, {
    CancelToken? cancelToken,
  }) async =>
      documents[roomId] ?? const [];

  @override
  Future<List<FileUpload>> getRoomUploads(
    String roomId, {
    CancelToken? cancelToken,
  }) async =>
      roomUploads[roomId] ?? const [];

  @override
  Future<List<FileUpload>> getThreadUploads(
    String roomId,
    String threadId, {
    CancelToken? cancelToken,
  }) async =>
      threadUploads[threadId] ?? const [];

  @override
  Future<void> uploadFileToRoom(
    String roomId, {
    required String filename,
    required Stream<List<int>> Function() openStream,
    required int contentLength,
    String mimeType = 'application/octet-stream',
    Object? webFileBlob,
    void Function(int sent, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    await _accept(openStream, contentLength, onProgress);
    (roomUploads[roomId] ??= []).add(_uploaded(filename));
  }

  @override
  Future<void> uploadFileToThread(
    String roomId,
    String threadId, {
    required String filename,
    required Stream<List<int>> Function() openStream,
    required int contentLength,
    String mimeType = 'application/octet-stream',
    Object? webFileBlob,
    void Function(int sent, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    await _accept(openStream, contentLength, onProgress);
    (threadUploads[threadId] ??= []).add(_uploaded(filename));
  }

  /// Drains the file with a little progress so the composer's upload row
  /// gets to show its pending state.
  Future<void> _accept(
    Stream<List<int>> Function() openStream,
    int contentLength,
    void Function(int sent, int total)? onProgress,
  ) async {
    var sent = 0;
    await for (final chunk in openStream()) {
      sent += chunk.length;
      onProgress?.call(sent, contentLength);
    }
    await Future<void>.delayed(const Duration(milliseconds: 400));
  }

  FileUpload _uploaded(String filename) => FileUpload(
        filename: filename,
        url: Uri.parse('https://mock.soliplex.local/uploads/$filename'),
      );

  @override
  Future<(ThreadInfo, Map<String, dynamic>)> createThread(
    String roomId, {
    String? name,
    CancelToken? cancelToken,
  }) async {
    final thread = ThreadInfo(
      id: nextId('thread'),
      roomId: roomId,
      name: name ?? '',
      createdAt: DateTime.now().toUtc(),
    );
    (threads[roomId] ??= []).insert(0, thread);
    histories[thread.id] = ThreadHistory(messages: const []);
    return (thread, const <String, dynamic>{});
  }

  @override
  Future<void> deleteThread(
    String roomId,
    String threadId, {
    CancelToken? cancelToken,
  }) async {
    threads[roomId]?.removeWhere((t) => t.id == threadId);
    histories.remove(threadId);
  }

  @override
  Future<void> updateThreadMetadata(
    String roomId,
    String threadId, {
    String? name,
    String? description,
    CancelToken? cancelToken,
  }) async {
    final list = threads[roomId];
    if (list == null) return;
    final i = list.indexWhere((t) => t.id == threadId);
    if (i < 0) return;
    list[i] = list[i].copyWith(name: name, description: description);
  }

  @override
  Future<RunInfo> createRun(
    String roomId,
    String threadId, {
    String? parentRunId,
    CancelToken? cancelToken,
  }) async =>
      RunInfo(
        id: nextId('run'),
        threadId: threadId,
        createdAt: DateTime.now().toUtc(),
      );

  @override
  Future<RunFeedback?> getRunFeedback(
    String roomId,
    String threadId,
    String runId, {
    CancelToken? cancelToken,
  }) async =>
      null;

  @override
  Future<RunUsage?> getRunUsage(
    String roomId,
    String threadId,
    String runId, {
    CancelToken? cancelToken,
  }) async =>
      null;

  @override
  Future<void> submitFeedback(
    String roomId,
    String threadId,
    String runId,
    FeedbackType feedback, {
    String? reason,
    CancelToken? cancelToken,
  }) async {}

  @override
  Future<String> getMcpToken(String roomId, {CancelToken? cancelToken}) async =>
      'mock-mcp-token';

  // ---- Threads across rooms, and labels ----------------------------------

  /// Every room's threads, most recent activity first, filtered the way the
  /// backend filters: every label in [labelIds], and [query] in the name.
  /// The cursor is an offset in disguise; nothing here reorders mid-listing.
  @override
  Future<ThreadPage> getAllThreads({
    int limit = 50,
    String? cursor,
    List<int>? labelIds,
    bool unlabeled = false,
    String? query,
    CancelToken? cancelToken,
  }) async {
    final needle = query?.trim().toLowerCase() ?? '';
    final all = [
      for (final MapEntry(key: roomId, value: list) in threads.entries)
        for (final t in list)
          if ((roomFilter?.contains(roomId) ?? true) &&
              _labelsMatch(t, labelIds ?? const [], unlabeled: unlabeled) &&
              t.name.toLowerCase().contains(needle))
            t,
    ]..sort((a, b) => (b.lastActivity ?? b.createdAt)
        .compareTo(a.lastActivity ?? a.createdAt));
    final start = int.tryParse(cursor ?? '') ?? 0;
    final end = (start + limit).clamp(0, all.length);
    return ThreadPage(
      threads: all.sublist(start, end),
      nextCursor: end < all.length ? '$end' : null,
    );
  }

  /// Any-of, like the real endpoint, with [unlabeled] one more
  /// alternative: no filter passes everything.
  bool _labelsMatch(
    ThreadInfo thread,
    List<int> labelIds, {
    required bool unlabeled,
  }) {
    if (labelIds.isEmpty && !unlabeled) return true;
    if (unlabeled && thread.labels.isEmpty) return true;
    return thread.labels.any((l) => labelIds.contains(l.id));
  }

  @override
  Future<ThreadInfo> setThreadLabels(
    String roomId,
    String threadId, {
    required List<int> labelIds,
    CancelToken? cancelToken,
  }) async {
    final list = threads[roomId]!;
    final i = list.indexWhere((t) => t.id == threadId);
    list[i] = list[i].copyWith(
      labels: [
        for (final l in labels)
          if (labelIds.contains(l.id)) l,
      ],
    );
    return list[i];
  }

  @override
  Future<List<ThreadLabel>> getLabels({CancelToken? cancelToken}) async => [
        for (final l in labels)
          ThreadLabel(
            id: l.id,
            name: l.name,
            color: l.color,
            usageCount: threads.values
                .expand((list) => list)
                .where((t) => t.labels.any((x) => x.id == l.id))
                .length,
          ),
      ];

  @override
  Future<ThreadLabel> createLabel({
    required String name,
    String? color,
    CancelToken? cancelToken,
  }) async {
    final next = labels.fold(0, (max, l) => l.id > max ? l.id : max) + 1;
    final label = ThreadLabel(id: next, name: name, color: color ?? '#808080');
    labels.add(label);
    return label;
  }

  @override
  Future<ThreadLabel> updateLabel(
    int labelId, {
    String? name,
    String? color,
    CancelToken? cancelToken,
  }) async {
    final i = labels.indexWhere((l) => l.id == labelId);
    final old = labels[i];
    return labels[i] = ThreadLabel(
      id: old.id,
      name: name ?? old.name,
      color: color ?? old.color,
    );
  }

  @override
  Future<void> deleteLabel(int labelId, {CancelToken? cancelToken}) async {
    labels.removeWhere((l) => l.id == labelId);
    for (final list in threads.values) {
      for (var i = 0; i < list.length; i++) {
        list[i] = list[i].copyWith(
          labels: [...list[i].labels.where((l) => l.id != labelId)],
        );
      }
    }
  }

  @override
  Future<bool> getIsAdminUser({CancelToken? cancelToken}) async => isAdmin;
}

/// Streams a canned reply to whatever was sent, word by word, then records
/// the exchange in the [StaticSoliplexApi]'s history so it survives leaving
/// the thread.
///
/// Override [replyTo] to script something specific.
class ScriptedAgUiStreamClient extends AgUiStreamClient {
  ScriptedAgUiStreamClient(
    this.api, {
    this.replyTo = defaultReply,
    this.wordDelay = const Duration(milliseconds: 40),
  }) : super(
          httpTransport: HttpTransport(client: _NoNetworkClient()),
          urlBuilder: UrlBuilder('https://mock.soliplex.local/api/v1'),
        );

  final StaticSoliplexApi api;
  final String Function(String prompt) replyTo;
  final Duration wordDelay;

  static String defaultReply(String prompt) => '''
You said: *${prompt.trim()}*

This reply is scripted by `ScriptedAgUiStreamClient` — nothing left the
device. A few things it can render:

- **Bold**, *italics*, `inline code`
- A list, like this one

```dart
final answer = 42;
```
''';

  @override
  Stream<DecodeOutcome> runAgent(
    String endpoint,
    SimpleRunAgentInput input, {
    CancelToken? cancelToken,
    ResumePolicy? resumePolicy,
    void Function(ReconnectStatus)? onReconnectStatus,
  }) async* {
    final threadId = input.threadId ?? '';
    final runId = input.runId ?? api.nextId('run');
    final last = input.messages?.lastOrNull;
    final prompt = switch (last) {
      UserMessage(messageContent: TextContent(:final text)) => text,
      _ => '',
    };
    final reply = replyTo(prompt);
    final messageId = api.nextId('assistant');

    DecodedEvent wrap(BaseEvent e) => DecodedEvent(e, e.toJson());

    yield wrap(RunStartedEvent(threadId: threadId, runId: runId));
    yield wrap(TextMessageStartEvent(messageId: messageId));
    for (final word in reply.split(RegExp(r'(?<= )'))) {
      if (cancelToken?.isCancelled ?? false) return;
      await Future<void>.delayed(wordDelay);
      yield wrap(TextMessageContentEvent(messageId: messageId, delta: word));
    }
    yield wrap(TextMessageEndEvent(messageId: messageId));
    yield wrap(RunFinishedEvent(threadId: threadId, runId: runId));

    final now = DateTime.now().toUtc();
    final history =
        api.histories[threadId] ?? ThreadHistory(messages: const []);
    api.histories[threadId] = ThreadHistory(
      messages: [
        ...history.messages,
        TextMessage(
          id: last?.id ?? api.nextId('user'),
          user: ChatUser.user,
          createdAt: now,
          text: prompt,
        ),
        TextMessage(
          id: messageId,
          user: ChatUser.assistant,
          createdAt: now,
          text: reply,
        ),
      ],
      messageStates: history.messageStates,
    );
  }
}

/// Fails every request by name. The stubs above never reach it; a code path
/// that does is one the mockup has not stubbed yet.
class _NoNetworkClient extends SoliplexHttpClient {
  @override
  Future<HttpResponse> request(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
    Duration? timeout,
    CancelToken? cancelToken,
  }) =>
      throw StateError('Mockup backend: unstubbed $method ${uri.path}');

  @override
  Future<StreamedHttpResponse> requestStream(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
    CancelToken? cancelToken,
  }) =>
      throw StateError('Mockup backend: unstubbed stream $method ${uri.path}');

  @override
  void close() {}
}
