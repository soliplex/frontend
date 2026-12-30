import 'package:flutter/foundation.dart' show kIsWeb, Listenable;
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_client_native/soliplex_client_native.dart';
import 'package:soliplex_logging/soliplex_logging.dart'
    show Logger, LoggerFactory, describeFailure;

import '../core/app_identity.dart';
import '../core/app_module.dart';
import '../core/inactivity/inactivity_config.dart';
import '../core/inactivity/last_activity.dart';
import '../core/routes.dart';
import '../core/status_message_config.dart';
import '../core/storage_migration.dart';
import '../core/stored_flag.dart';
import '../interfaces/auth_state.dart' show Authenticated;
import '../modules/auth/auth_module.dart';
import '../modules/auth/consent_notice.dart';
import '../modules/auth/default_backend_url.dart';
import '../modules/auth/auth_session.dart';
import '../modules/auth/inactivity_logout_storage.dart';
import '../modules/auth/platform/auth_flow.dart';
import '../modules/auth/platform/callback_params.dart';
import '../modules/auth/secure_server_storage.dart';
import '../modules/auth/server_inactivity_sessions.dart';
import '../modules/auth/server_manager.dart';
import '../modules/auth/server_storage.dart';
import '../modules/diagnostics/diagnostics_module.dart';
import '../modules/diagnostics/network_inspector.dart';
import '../modules/lobby/lobby_module.dart';
import '../modules/preferences/bandwidth_preference.dart';
import '../modules/preferences/preferences_module.dart';
import '../modules/quiz/quiz_module.dart';
import '../modules/room/agent_runtime_manager.dart';
import '../modules/room/execution_tracker_extension.dart';
import '../modules/room/file_sort_preference.dart';
import '../modules/room/human_approval_extension.dart';
import '../modules/room/room_module.dart';
import '../stores/stores_module.dart';
import '../modules/versions/versions_module.dart';

/// The module graph and derived boot inputs (`initialRoute`,
/// `refreshListenable`, `inactivity`, `statusMessage`) produced by
/// [buildStandardKit], plus `serverManager` — the shared-state handle custom
/// modules build on.
///
/// `signedOutLandingPath` is echoed back rather than only consumed: it is
/// already folded into `initialRoute`, but [Flavor] validates it separately,
/// and a fork hand-building its own [Flavor] can forward only what this record
/// carries.
typedef StandardKit = ({
  List<AppModule> modules,
  Listenable refreshListenable,
  String initialRoute,
  String? signedOutLandingPath,
  InactivityConfig inactivity,
  StatusMessageConfig statusMessage,
  ServerManager serverManager,
});

/// Builds the standard flavor's module graph and shared state.
///
/// Owns construction order and cross-module wiring (auth, server discovery,
/// agent runtime, the shared stores). `standardFlavor` maps this onto a
/// `Flavor`; flavor authors can call this directly to build their own module
/// set on top of the same shared state.
Future<StandardKit> buildStandardKit({
  required AppIdentity identity,
  String redirectScheme = 'ai.soliplex.client',
  String defaultBackendUrl = 'http://localhost:8000',
  CallbackParams callbackParams = const NoCallbackParams(),
  ConsentNotice? consentNotice,
  // Where a signed-out launch lands. Replaces only that branch below — an
  // in-flight auth callback and an already-connected stored server still win.
  // The module that registers the path declares it public.
  String? signedOutLandingPath,
  Duration inactivityWarningDuration = InactivityConfig.defaultWarningDuration,
  Duration inactivityGraceDuration = InactivityConfig.defaultGraceDuration,
  bool enableDocumentFilter = true,
  String statusMessageFilePath = StatusMessageConfig.defaultFilePath,
  Duration statusMessagePollInterval = StatusMessageConfig.defaultPollInterval,
}) async {
  final brandLogo = BrandLogo(identity: identity);

  final inspector = NetworkInspector();
  final httpLogger = LogManager.instance.getLogger('http_stack');

  void onHttpDiagnostic(
    Object error,
    StackTrace stackTrace, {
    required String message,
  }) =>
      logHttpDiagnostic(httpLogger, error, stackTrace, message: message);

  SoliplexHttpClient buildClient({
    String? Function()? getToken,
    TokenRefresher? tokenRefresher,
  }) =>
      createAgentHttpClient(
        innerClient: createPlatformClient(onDiagnostic: onHttpDiagnostic),
        observers: [inspector],
        getToken: getToken,
        tokenRefresher: tokenRefresher,
        onDiagnostic: onHttpDiagnostic,
      );

  final plainClient = buildClient();
  final refreshService = TokenRefreshService(httpClient: plainClient);

  AuthSession buildAuth() => AuthSession(refreshService: refreshService);

  final serverStorage = SecureServerStorage();
  await clearServersIfFreshInstall(serverStorage);
  await migrateStorage();

  final serverManager = ServerManager(
    authFactory: buildAuth,
    clientFactory: buildClient,
    storage: serverStorage,
  );
  await serverManager.restoreServers();

  final inactivity = InactivityConfig(
    warningDuration: inactivityWarningDuration,
    graceDuration: inactivityGraceDuration,
  );
  final inactivityLogoutFlags = LocalInactivityLogoutFlagStorage();
  final inactivitySessions = ServerInactivitySessions(
    servers: serverManager.servers,
    inactivityLogoutFlags: inactivityLogoutFlags,
  );
  final lastActivity = LastActivity();
  if (inactivity.isEnabled) {
    await lastActivity.load();
    if (lastActivity.isPast(inactivity.limit)) {
      await inactivitySessions.signOutForInactivity(lastActivity);
      // The stored tokens stay until these writes finish.
      await Future.wait(
        serverManager.servers.value.keys.map(serverManager.whenPersisted),
      );
    }
  }

  final savedUrl = await DefaultBackendUrlStorage.load();
  final resolvedUrl = savedUrl ??
      platformDefaultBackendUrl(
        configUrl: defaultBackendUrl,
        isWeb: kIsWeb,
        webOrigin: kIsWeb ? Uri.base : null,
      );

  final authFlow = createAuthFlow(redirectScheme: redirectScheme);

  final bandwidthPreference = BandwidthPreference();
  await bandwidthPreference.load();
  final fileSort = FileSortPreference();
  await fileSort.load();
  final threadSidebarHidden = StoredFlag(
    key: 'soliplex_thread_sidebar_hidden',
    label: 'the thread sidebar setting',
    logger: LogManager.instance.getLogger('soliplex.thread_sidebar'),
  );
  await threadSidebarHidden.load();
  final sendFullHistory = StoredFlag(
    key: 'soliplex_send_full_history',
    label: 'the full message history setting',
    logger: LogManager.instance.getLogger('soliplex.send_full_history'),
  );
  await sendFullHistory.load();

  final runtimeManager = AgentRuntimeManager(
    platform: kIsWeb
        ? const WebPlatformConstraints()
        : const NativePlatformConstraints(),
    toolRegistryResolver: (_) async => const ToolRegistry(),
    logger: LogManager.instance.getLogger('room'),
    extensionFactory: () async => [
      ExecutionTrackerExtension(
        logger: LogManager.instance
            .getLogger('soliplex_frontend.execution_tracker'),
      ),
      HumanApprovalExtension(),
    ],
    servers: serverManager.servers,
    forwardedPropsFor: bandwidthPreference.forwardedPropsFor,
    sendFullHistory: () => sendFullHistory.isOn.value,
  );

  // The state lobby and room both read, and its server-removal cleanup.
  // Registered before the features, so it is disposed after them.
  final stores = StoresAppModule(serverManager: serverManager);

  final authMod = AuthAppModule(
    serverManager: serverManager,
    probeClient: plainClient,
    authFlow: authFlow,
    appName: identity.appName,
    inactivityLogoutFlags: inactivityLogoutFlags,
    inactivitySessions: inactivitySessions,
    lastActivity: lastActivity,
    callbackParams: callbackParams is! NoCallbackParams ? callbackParams : null,
    consentNotice: consentNotice,
    logo: brandLogo,
    defaultBackendUrl: resolvedUrl,
  );

  final initialRoute = callbackParams is! NoCallbackParams
      ? AppRoutes.authCallback
      : (serverManager.authState.value is Authenticated
          ? AppRoutes.lobby
          : (signedOutLandingPath ?? AppRoutes.home));

  return (
    modules: List<AppModule>.unmodifiable(<AppModule>[
      DiagnosticsAppModule(
        appName: identity.appName,
        logo: brandLogo,
        inspector: inspector,
      ),
      authMod,
      stores,
      LobbyAppModule(
        serverManager: serverManager,
        identity: identity,
        registry: stores.registry,
        roomReadMarkers: stores.roomReadMarkers,
        serverReadMarkers: stores.serverReadMarkers,
      ),
      RoomAppModule(
        serverManager: serverManager,
        runtimeManager: runtimeManager,
        registry: stores.registry,
        roomReadMarkers: stores.roomReadMarkers,
        serverReadMarkers: stores.serverReadMarkers,
        documentSelections: stores.documentSelections,
        databaseSelections: stores.databaseSelections,
        appName: identity.appName,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        logo: brandLogo,
        enableDocumentFilter: enableDocumentFilter,
      ),
      QuizAppModule(serverManager: serverManager),
      VersionsAppModule(
        appName: identity.appName,
        logo: brandLogo,
        serverManager: serverManager,
      ),
      PreferencesAppModule(
        appName: identity.appName,
        logo: brandLogo,
        preference: bandwidthPreference,
        sendFullHistory: sendFullHistory,
        serverManager: serverManager,
      ),
    ]),
    refreshListenable: authMod.refreshListenable,
    initialRoute: initialRoute,
    signedOutLandingPath: signedOutLandingPath,
    inactivity: inactivity,
    statusMessage: StatusMessageConfig(
      filePath: statusMessageFilePath,
      pollInterval: statusMessagePollInterval,
    ),
    serverManager: serverManager,
  );
}

/// Writes an HTTP-stack diagnostic to [logger].
///
/// Uses `describeFailure` rather than `error:` because this sink carries
/// exceptions this package did not construct. The request-body pipes forward
/// whatever a caller-supplied upload stream raises — a `FileSystemException`
/// renders the path it failed on — and the observer and redaction guards
/// forward whatever host-app code throws. Either would otherwise render into
/// the buffer the diagnostics screen displays and can export.
void logHttpDiagnostic(
  Logger logger,
  Object error,
  StackTrace stackTrace, {
  required String message,
}) {
  logger.error(
    message,
    attributes: {'failure': describeFailure(error)},
    stackTrace: stackTrace,
  );
}
