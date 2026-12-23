import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_agent/soliplex_agent.dart';

import 'package:soliplex_frontend/src/modules/auth/auth_session.dart';
import 'package:soliplex_frontend/src/modules/auth/auth_tokens.dart';
import 'package:soliplex_frontend/src/modules/auth/server_entry.dart';
import 'package:soliplex_frontend/src/modules/auth/server_manager.dart';
import 'package:soliplex_frontend/src/modules/room/agent_runtime_manager.dart';
import 'package:soliplex_frontend/src/stores/database_selections.dart';
import 'package:soliplex_frontend/src/stores/document_selections.dart';
import 'package:soliplex_frontend/src/stores/run_registry.dart';
import 'package:soliplex_frontend/src/modules/room/upload_tracker.dart';
import 'package:soliplex_frontend/src/modules/room/file_downloads.dart';
import 'package:soliplex_frontend/src/modules/room/file_downloads_registry.dart';
import 'package:soliplex_frontend/src/modules/room/file_source.dart';
import 'package:soliplex_frontend/src/modules/room/upload_tracker_registry.dart';
import 'package:soliplex_frontend/src/modules/room/pdf/pdf_quote.dart';
import 'package:soliplex_frontend/src/modules/room/pdf/pending_quotes.dart';
import 'package:soliplex_frontend/src/modules/room/user_switch_teardown.dart';

import '../../helpers/fakes.dart';
import '../../helpers/test_server_entry.dart';

const _key = (serverId: 's1', roomId: 'room', threadId: 'thread');
const _doc = RagDocument(id: 'd1', title: 'Doc');
const _source = WorkspaceFileSource(roomId: 'room', threadId: 'thread');
const _quote =
    PdfQuote(text: 'a passage', documentTitle: 'a.pdf', pageNumber: 1);

void _login(ServerEntry entry, String sub) {
  entry.auth.login(
    provider: const OidcProvider(
      discoveryUrl: 'https://auth.example.com/.well-known/openid-configuration',
      clientId: 'test-client',
    ),
    tokens: AuthTokens(
      accessToken: testAccessToken(sub: sub),
      refreshToken: 'refresh',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
    ),
  );
}

typedef _Wired = ({
  ServerManager manager,
  ServerEntry entry,
  AuthzOnlyClients authz,
  AgentRuntimeManager runtimeManager,
  RunRegistry registry,
  UploadTrackerRegistry uploadRegistry,
  FileDownloadsRegistry downloadRegistry,
  DocumentSelections docs,
  DatabaseSelections databases,
  PendingQuotesRegistry quotes,
});

void main() {
  // Builds a server signed in as [initialSub], with the six managers wired to
  // the server signal but NOT yet populated, and NO coordinator yet — so a test
  // controls exactly when the coordinator first sees the identity.
  _Wired wire({String initialSub = 'alice'}) {
    final authz = AuthzOnlyClients();
    final manager = ServerManager(
      authFactory: () => AuthSession(refreshService: FakeTokenRefreshService()),
      clientFactory: ({getToken, tokenRefresher}) => authz.create(),
      storage: InMemoryServerStorage(),
    );
    manager.addServer(
      serverId: 's1',
      serverUrl: Uri.parse('http://s1.test'),
    );
    final entry = manager.servers.value['s1']!;
    _login(entry, initialSub);

    final runtimeManager = AgentRuntimeManager(
      platform: TestPlatformConstraints(),
      toolRegistryResolver: (_) async => const ToolRegistry(),
      logger: testLogger(),
      forwardedPropsFor: (_) => () => const {},
      sendFullHistory: () => false,
      servers: manager.servers,
    );
    final registry = RunRegistry(servers: manager.servers);
    final uploadRegistry = UploadTrackerRegistry(servers: manager.servers);
    final downloadRegistry = FileDownloadsRegistry(servers: manager.servers);
    final docs = DocumentSelections();
    final databases = DatabaseSelections();
    final quotes = PendingQuotesRegistry(servers: manager.servers);

    addTearDown(() async {
      quotes.dispose();
      registry.dispose();
      uploadRegistry.dispose();
      downloadRegistry.dispose();
      await runtimeManager.dispose();
      manager.dispose();
    });

    return (
      manager: manager,
      entry: entry,
      authz: authz,
      runtimeManager: runtimeManager,
      registry: registry,
      uploadRegistry: uploadRegistry,
      downloadRegistry: downloadRegistry,
      docs: docs,
      databases: databases,
      quotes: quotes,
    );
  }

  UserSwitchTeardown coordinator(_Wired w) {
    final teardown = UserSwitchTeardown(
      servers: w.manager.servers,
      runtimeManager: w.runtimeManager,
      registry: w.registry,
      uploadRegistry: w.uploadRegistry,
      downloadRegistry: w.downloadRegistry,
      documentSelections: w.docs,
      databaseSelections: w.databases,
      pendingQuotes: w.quotes,
    );
    addTearDown(teardown.dispose);
    return teardown;
  }

  FileDownloads downloadsOf(_Wired w) =>
      w.downloadRegistry.downloadsFor(entry: w.entry, source: _source);

  // Fills all six managers with state attributable to the current user.
  ({AgentRuntime runtime, UploadTracker tracker, FileDownloads downloads})
      populate(_Wired w) {
    final runtime = w.runtimeManager.getRuntime(w.entry.connection);
    w.registry.register(_key, ManualAgentSession(_key));
    final tracker = w.uploadRegistry.trackerFor(entry: w.entry, roomId: 'room');
    final downloads = downloadsOf(w);
    w.docs
        .set(serverId: 's1', roomId: 'room', threadId: 'thread', docs: {_doc});
    w.databases.set(
        serverId: 's1', roomId: 'room', threadId: 'thread', names: {'wiki'});
    w.quotes.quotesFor(entry: w.entry, roomId: 'room').add('thread', _quote);
    return (runtime: runtime, tracker: tracker, downloads: downloads);
  }

  void expectEvicted(
    _Wired w,
    AgentRuntime runtime,
    UploadTracker tracker,
    FileDownloads downloads,
  ) {
    expect(identical(w.runtimeManager.getRuntime(w.entry.connection), runtime),
        isFalse,
        reason: 'runtime should be evicted and rebuilt');
    expect(w.registry.activeSession(_key), isNull,
        reason: 'run should be evicted');
    expect(
      identical(
          w.uploadRegistry.trackerFor(entry: w.entry, roomId: 'room'), tracker),
      isFalse,
      reason: 'upload tracker should be evicted and rebuilt',
    );
    expect(identical(downloadsOf(w), downloads), isFalse,
        reason: 'file downloads should be evicted and rebuilt');
    expect(
        w.docs.get(serverId: 's1', roomId: 'room', threadId: 'thread'), isEmpty,
        reason: 'document selections should be cleared');
    expect(w.databases.get(serverId: 's1', roomId: 'room', threadId: 'thread'),
        isEmpty,
        reason: 'database selections should be cleared');
    expect(
      w.quotes.quotesFor(entry: w.entry, roomId: 'room').peek('thread'),
      isEmpty,
      reason: 'pending quotes should be cleared',
    );
  }

  void expectRetained(
    _Wired w,
    AgentRuntime runtime,
    UploadTracker tracker,
    FileDownloads downloads,
  ) {
    expect(identical(w.runtimeManager.getRuntime(w.entry.connection), runtime),
        isTrue,
        reason: 'runtime should be retained');
    expect(w.registry.activeSession(_key), isNotNull,
        reason: 'run should be retained');
    expect(
      identical(
          w.uploadRegistry.trackerFor(entry: w.entry, roomId: 'room'), tracker),
      isTrue,
      reason: 'upload tracker should be retained',
    );
    expect(identical(downloadsOf(w), downloads), isTrue,
        reason: 'file downloads should be retained');
    expect(w.docs.get(serverId: 's1', roomId: 'room', threadId: 'thread'),
        isNotEmpty,
        reason: 'document selections should be retained');
    expect(w.databases.get(serverId: 's1', roomId: 'room', threadId: 'thread'),
        isNotEmpty,
        reason: 'database selections should be retained');
    expect(
      w.quotes.quotesFor(entry: w.entry, roomId: 'room').peek('thread'),
      isNotEmpty,
      reason: 'pending quotes should be retained',
    );
  }

  group('UserSwitchTeardown', () {
    test('a different user signing in evicts the prior user\'s state', () {
      final w = wire(initialSub: 'alice');
      coordinator(w);
      final captured = populate(w);

      w.entry.auth.logout();
      _login(w.entry, 'bob');

      expectEvicted(w, captured.runtime, captured.tracker, captured.downloads);
    });

    test(
        'a different user signing in from an expired session clears the '
        'admin answer', () async {
      // The path with no sign-out in it: a token expires, someone else uses
      // the "sign in again" affordance, and the entry — with its cached
      // authorization answer — survives. Reading the prior user's verdict here
      // would offer them room uploads they cannot perform.
      final w = wire(initialSub: 'alice');
      coordinator(w);
      expect(await w.entry.adminStatus.read(), isTrue);
      expect(w.authz.calls, 1);

      w.entry.auth.markSessionExpired();
      _login(w.entry, 'bob');

      await w.entry.adminStatus.read();
      expect(w.authz.calls, 2);
    });

    test('a same-user token refresh evicts nothing', () {
      final w = wire(initialSub: 'alice');
      coordinator(w);
      final captured = populate(w);

      // A refresh swaps the session for the same identity.
      _login(w.entry, 'alice');

      expectRetained(w, captured.runtime, captured.tracker, captured.downloads);
    });

    test('first sight of an already-signed-in user does not evict', () {
      final w = wire(initialSub: 'alice');
      final captured = populate(w);

      // Coordinator constructed AFTER the user already has live state, as on a
      // cold boot where restoreServers signed the user in before wiring.
      coordinator(w);

      expectRetained(w, captured.runtime, captured.tracker, captured.downloads);
    });

    test('a logout alone evicts nothing', () {
      final w = wire(initialSub: 'alice');
      coordinator(w);
      final captured = populate(w);

      w.entry.auth.logout();

      expectRetained(w, captured.runtime, captured.tracker, captured.downloads);
    });

    test('a disposed coordinator ignores later user switches', () {
      final w = wire(initialSub: 'alice');
      final teardown = coordinator(w);
      final captured = populate(w);

      teardown.dispose();
      w.entry.auth.logout();
      _login(w.entry, 'bob');

      expectRetained(w, captured.runtime, captured.tracker, captured.downloads);
    });

    test('a switch on one server leaves another server\'s state intact', () {
      final w = wire(initialSub: 'alice');
      w.manager.addServer(
        serverId: 's2',
        serverUrl: Uri.parse('http://s2.test'),
      );
      final other = w.manager.servers.value['s2']!;
      _login(other, 'carol');

      coordinator(w);

      // Live state on the untouched server.
      final otherRuntime = w.runtimeManager.getRuntime(other.connection);
      const otherKey = (serverId: 's2', roomId: 'room', threadId: 'thread');
      w.registry.register(otherKey, ManualAgentSession(otherKey));
      final otherTracker =
          w.uploadRegistry.trackerFor(entry: other, roomId: 'room');
      FileDownloads otherDownloads() =>
          w.downloadRegistry.downloadsFor(entry: other, source: _source);
      final otherDownloadsBefore = otherDownloads();
      w.docs.set(
          serverId: 's2', roomId: 'room', threadId: 'thread', docs: {_doc});
      w.databases.set(
          serverId: 's2', roomId: 'room', threadId: 'thread', names: {'wiki'});

      final captured = populate(w);
      w.entry.auth.logout();
      _login(w.entry, 'bob');

      expectEvicted(w, captured.runtime, captured.tracker, captured.downloads);
      // All six caches isolate per server; only s1 is torn down.
      expect(
        identical(w.runtimeManager.getRuntime(other.connection), otherRuntime),
        isTrue,
        reason: "other server's runtime should survive",
      );
      expect(w.registry.activeSession(otherKey), isNotNull,
          reason: "other server's run should survive");
      expect(
        identical(w.uploadRegistry.trackerFor(entry: other, roomId: 'room'),
            otherTracker),
        isTrue,
        reason: "other server's upload tracker should survive",
      );
      expect(identical(otherDownloads(), otherDownloadsBefore), isTrue,
          reason: "other server's file downloads should survive");
      expect(w.docs.get(serverId: 's2', roomId: 'room', threadId: 'thread'),
          isNotEmpty,
          reason: "other server's document selections should survive");
      expect(
          w.databases.get(serverId: 's2', roomId: 'room', threadId: 'thread'),
          isNotEmpty,
          reason: "other server's database selections should survive");
    });

    test('expiry then a different user signing in evicts the prior state', () {
      final w = wire(initialSub: 'alice');
      coordinator(w);
      final captured = populate(w);

      // Session expires without an explicit logout.
      w.entry.auth.markSessionExpired();
      expectRetained(w, captured.runtime, captured.tracker, captured.downloads);

      _login(w.entry, 'bob');
      expectEvicted(w, captured.runtime, captured.tracker, captured.downloads);
    });

    test('switching back to a prior user evicts again (baseline advances)', () {
      final w = wire(initialSub: 'alice');
      coordinator(w);

      // alice -> bob evicts alice's state.
      var captured = populate(w);
      w.entry.auth.logout();
      _login(w.entry, 'bob');
      expectEvicted(w, captured.runtime, captured.tracker, captured.downloads);

      // bob -> alice must evict again: the baseline has to have advanced to bob,
      // not stayed at the original alice.
      captured = populate(w);
      w.entry.auth.logout();
      _login(w.entry, 'alice');
      expectEvicted(w, captured.runtime, captured.tracker, captured.downloads);
    });

    test('a server signing in after wiring records a baseline, not a switch',
        () {
      final w = wire(initialSub: 'alice');
      coordinator(w);

      // A second server appears while the coordinator is already subscribed.
      w.manager.addServer(
        serverId: 's2',
        serverUrl: Uri.parse('http://s2.test'),
      );
      final other = w.manager.servers.value['s2']!;

      // Live state on s2 before its first sign-in.
      final otherRuntime = w.runtimeManager.getRuntime(other.connection);
      const otherKey = (serverId: 's2', roomId: 'room', threadId: 'thread');
      w.registry.register(otherKey, ManualAgentSession(otherKey));
      final otherTracker =
          w.uploadRegistry.trackerFor(entry: other, roomId: 'room');
      FileDownloads otherDownloads() =>
          w.downloadRegistry.downloadsFor(entry: other, source: _source);
      final otherDownloadsBefore = otherDownloads();
      w.docs.set(
          serverId: 's2', roomId: 'room', threadId: 'thread', docs: {_doc});

      // First sign-in on a newly-seen server is a baseline, not a switch.
      _login(other, 'carol');

      expect(
        identical(w.runtimeManager.getRuntime(other.connection), otherRuntime),
        isTrue,
        reason: 'runtime should be retained on a first sign-in',
      );
      expect(w.registry.activeSession(otherKey), isNotNull,
          reason: 'run should be retained on a first sign-in');
      expect(
        identical(w.uploadRegistry.trackerFor(entry: other, roomId: 'room'),
            otherTracker),
        isTrue,
        reason: 'upload tracker should be retained on a first sign-in',
      );
      expect(identical(otherDownloads(), otherDownloadsBefore), isTrue,
          reason: 'file downloads should be retained on a first sign-in');
      expect(w.docs.get(serverId: 's2', roomId: 'room', threadId: 'thread'),
          isNotEmpty,
          reason: 'document selections should be retained on a first sign-in');
    });

    test('a failing eviction is logged and the remaining caches still evict',
        () {
      final w = wire(initialSub: 'alice');
      // Wire a runtime manager whose evictServer throws. It is the first of the
      // steps, so a guard that wrapped the whole sequence — rather than
      // each step — would strand every later step and unwind the sign-in that
      // recorded the switch.
      final throwingRuntime = _ThrowingRuntimeManager(
        platform: TestPlatformConstraints(),
        toolRegistryResolver: (_) async => const ToolRegistry(),
        logger: testLogger(),
        servers: w.manager.servers,
      );
      addTearDown(throwingRuntime.dispose);
      final teardown = UserSwitchTeardown(
        servers: w.manager.servers,
        runtimeManager: throwingRuntime,
        registry: w.registry,
        uploadRegistry: w.uploadRegistry,
        downloadRegistry: w.downloadRegistry,
        documentSelections: w.docs,
        databaseSelections: w.databases,
        pendingQuotes: w.quotes,
      );
      addTearDown(teardown.dispose);

      w.registry.register(_key, ManualAgentSession(_key));
      final tracker =
          w.uploadRegistry.trackerFor(entry: w.entry, roomId: 'room');
      final downloads = downloadsOf(w);
      w.docs.set(
          serverId: 's1', roomId: 'room', threadId: 'thread', docs: {_doc});
      w.databases.set(
          serverId: 's1', roomId: 'room', threadId: 'thread', names: {'wiki'});

      expect(() {
        w.entry.auth.logout();
        _login(w.entry, 'bob');
      }, returnsNormally,
          reason: 'a throwing step must not unwind the sign-in');

      expect(w.registry.activeSession(_key), isNull,
          reason: 'run should be evicted despite the earlier step throwing');
      expect(
        identical(w.uploadRegistry.trackerFor(entry: w.entry, roomId: 'room'),
            tracker),
        isFalse,
        reason: 'upload tracker should be evicted despite the earlier throw',
      );
      expect(identical(downloadsOf(w), downloads), isFalse,
          reason: 'file downloads should be evicted despite the earlier throw');
      expect(w.docs.get(serverId: 's1', roomId: 'room', threadId: 'thread'),
          isEmpty,
          reason: 'document selections should be cleared despite the throw');
      expect(
          w.databases.get(serverId: 's1', roomId: 'room', threadId: 'thread'),
          isEmpty,
          reason: 'database selections should be cleared despite the throw');
    });
  });
}

/// Runtime manager whose [evictServer] throws, to exercise the per-step
/// teardown guard in [UserSwitchTeardown].
class _ThrowingRuntimeManager extends AgentRuntimeManager {
  _ThrowingRuntimeManager({
    required super.platform,
    required super.toolRegistryResolver,
    required super.logger,
    required super.servers,
  }) : super(
          forwardedPropsFor: (_) => () => const {},
          sendFullHistory: () => false,
        );

  @override
  void evictServer(String serverId) => throw StateError('evict boom');
}
