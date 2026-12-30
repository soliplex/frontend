import 'dart:convert';
import 'dart:math';

import 'package:soliplex_agent/soliplex_agent.dart' hide AuthException;
import 'package:soliplex_agent/soliplex_agent.dart' as agent show AuthException;
import 'package:soliplex_logging/soliplex_logging.dart';

import 'auth_failure_description.dart';
import 'auth_tokens.dart';
import 'connection_probe.dart';
import 'consent_notice.dart';
import 'default_backend_url.dart';
import 'inactivity_logout_storage.dart';
import 'platform/auth_flow.dart';
import 'pre_auth_state.dart';
import 'selected_server_storage.dart';
import 'server_entry.dart';
import 'server_manager.dart';

final Logger _logger = LogManager.instance.getLogger('soliplex.connect_flow');

/// A page to return to after signing in to the saved server `serverId`.
typedef ReturnTarget = ({String serverId, String path});

/// A random URL-safe value of 192 bits that ties a web callback to its sign-in.
String _createCallbackState() {
  final random = Random.secure();
  return base64UrlEncode(List.generate(24, (_) => random.nextInt(256)));
}

/// State of the server connection flow.
sealed class ConnectState {
  const ConnectState();
}

/// A message to show on the URL-input screen.
sealed class ConnectMessage {
  const ConnectMessage(this.text);
  final String text;
}

/// An alarming failure (network, server rejection, …) — rendered red.
final class ConnectError extends ConnectMessage {
  const ConnectError(super.text);
}

/// A neutral, non-alarming message (sign-in cancelled, session expired) —
/// rendered without error styling.
final class ConnectNotice extends ConnectMessage {
  const ConnectNotice(super.text);
}

final class UrlInput extends ConnectState {
  const UrlInput({this.message});
  final ConnectMessage? message;
}

final class Probing extends ConnectState {
  const Probing();
}

final class InsecureWarning extends ConnectState {
  const InsecureWarning({required this.probeResult, required this.providers});
  final ConnectionSuccess probeResult;
  final List<AuthProviderConfig> providers;
}

final class Consent extends ConnectState {
  const Consent({
    required this.notice,
    required this.probeResult,
    required this.providers,
  });
  final ConsentNotice notice;
  final ConnectionSuccess probeResult;
  final List<AuthProviderConfig> providers;
}

final class ProviderSelection extends ConnectState {
  const ProviderSelection({required this.probeResult, required this.providers});
  final ConnectionSuccess probeResult;
  final List<AuthProviderConfig> providers;
}

final class Authenticating extends ConnectState {
  const Authenticating();
}

final class Connected extends ConnectState {
  const Connected();
}

/// Orchestrates the server connection flow: probe → consent → auth.
///
/// Pure Dart — no Flutter dependency. Owns a [Signal] that widgets
/// subscribe to for state changes.
class ConnectFlow {
  ConnectFlow({
    required this.serverManager,
    required this.probeClient,
    required this.discover,
    required this.authFlow,
    required this.inactivityLogoutFlags,
    required this.preAuthStateStorage,
    this.consentNotice,
    this.onSignInCompleted,
    this.onServerConnected,
    ReturnTarget? returnTarget,
  }) : _returnTarget = _safeReturnTarget(returnTarget);

  final ServerManager serverManager;
  final SoliplexHttpClient probeClient;
  final DiscoverProviders discover;
  final AuthFlow authFlow;
  final InactivityLogoutFlagStorage inactivityLogoutFlags;
  final PreAuthStateStorage preAuthStateStorage;
  final ConsentNotice? consentNotice;

  /// Fired on native when the identity provider has accepted a sign-in, before
  /// its session is stored. On web the sign-in completes in
  /// `AuthCallbackScreen`.
  final void Function()? onSignInCompleted;

  /// Fired when a server establishes a fresh connection — after an OIDC login
  /// or when a no-auth server is added. Lets the app layer react (e.g. reset a
  /// server's dismissed status messages) without this flow depending on it.
  final void Function(Uri serverUrl)? onServerConnected;

  final ReturnTarget? _returnTarget;

  // A return target comes from a link, so one that fails [isSafeReturnTo]
  // is dropped here, before any sign-in, and logged without its value.
  static ReturnTarget? _safeReturnTarget(ReturnTarget? target) {
    if (target == null || isSafeReturnTo(target.path)) return target;
    _logger.warning('Dropped a return page that is not a safe in-app path');
    return null;
  }

  final Signal<ConnectState> state = Signal<ConnectState>(const UrlInput());

  bool _disposed = false;
  int _generation = 0;

  bool _isCancelled(int gen) => _disposed || gen != _generation;

  Future<void> connect(String url) async {
    if (state.value is! UrlInput) return;
    final gen = ++_generation;
    state.value = const Probing();

    try {
      final result = await probeConnection(
        input: url,
        httpClient: probeClient,
        discover: discover,
      );

      if (_isCancelled(gen)) return;

      switch (result) {
        case ConnectionSuccess():
          final resultId = serverIdFromUrl(result.serverUrl);
          final existing = serverManager.servers.value[resultId];
          if (existing != null && existing.isConnected) {
            // Reporting success straight from local state, without contacting
            // the IdP. Benign when the session really is live, but it is also
            // how a stale `isConnected` strands someone: every retry lands
            // here and no sign-in is ever attempted. Record it either way, and
            // escalate when the credentials backing that claim have already
            // expired, so the strand is visible in a field report.
            final session = existing.auth.session.value;
            final message = 'Probe succeeded; reporting the existing session '
                'as connected without re-authenticating';
            final attributes = {
              'serverId': resultId,
              'session': session.runtimeType.toString(),
              'requiresAuth': existing.requiresAuth,
            };
            if (session case ActiveSession(:final tokens)
                when tokens.expiresAt.isBefore(DateTime.now())) {
              _logger.warning(message, attributes: {
                ...attributes,
                'expiredAt': tokens.expiresAt.toIso8601String(),
              });
            } else {
              _logger.info(message, attributes: attributes);
            }
            await SelectedServerStorage.save(resultId);
            if (!_isCancelled(gen)) state.value = const Connected();
            return;
          }
          if (result.isInsecure) {
            state.value = InsecureWarning(
              probeResult: result,
              providers: result.providers,
            );
            return;
          }
          _proceedAfterProbe(result, result.providers);
        case ConnectionFailure(:final error, :final attemptedUrls):
          state.value = UrlInput(
            message: ConnectError(
              describeConnectionError(error, attemptedUrls),
            ),
          );
      }
    } catch (e, st) {
      _logger.error('connect failed', error: e, stackTrace: st);
      if (!_isCancelled(gen)) {
        state.value = UrlInput(
          message: ConnectError('Unexpected error connecting to $url: $e'),
        );
      }
    }
  }

  void acceptInsecure() {
    if (state.value
        case InsecureWarning(:final probeResult, :final providers)) {
      _proceedAfterProbe(probeResult, providers);
    }
  }

  void acknowledgeConsent() {
    if (state.value case Consent(:final probeResult, :final providers)) {
      _proceedAfterConsent(probeResult, providers);
    }
  }

  void selectProvider(AuthProviderConfig provider) {
    if (state.value case ProviderSelection(:final probeResult)) {
      _authenticate(provider, probeResult: probeResult);
    }
  }

  void reset() {
    _generation++;
    state.value = const UrlInput();
  }

  void dispose() {
    _disposed = true;
  }

  void _proceedAfterProbe(
    ConnectionSuccess probeResult,
    List<AuthProviderConfig> providers,
  ) {
    if (consentNotice != null) {
      state.value = Consent(
        notice: consentNotice!,
        probeResult: probeResult,
        providers: providers,
      );
    } else {
      _proceedAfterConsent(probeResult, providers);
    }
  }

  void _proceedAfterConsent(
    ConnectionSuccess probeResult,
    List<AuthProviderConfig> providers,
  ) {
    if (providers.isEmpty) {
      _addServerNoAuth(probeResult);
    } else if (providers.length == 1) {
      _authenticate(providers.first, probeResult: probeResult);
    } else {
      state.value = ProviderSelection(
        probeResult: probeResult,
        providers: providers,
      );
    }
  }

  Future<void> _addServerNoAuth(ConnectionSuccess probeResult) async {
    final gen = _generation;
    final serverId = serverIdFromUrl(probeResult.serverUrl);
    serverManager.addServer(
      serverId: serverId,
      serverUrl: probeResult.serverUrl,
      requiresAuth: false,
      name: probeResult.info?.name,
      description: probeResult.info?.description,
    );
    DefaultBackendUrlStorage.save(probeResult.serverUrl.toString());
    await SelectedServerStorage.save(serverId);
    if (!_isCancelled(gen)) {
      _notifyConnected(probeResult.serverUrl);
      state.value = const Connected();
    }
  }

  /// Fires [onServerConnected], isolating any throw so a misbehaving callback
  /// can neither escape as an unhandled async error nor bounce an
  /// already-connected user to the error state.
  void _notifyConnected(Uri serverUrl) {
    try {
      onServerConnected?.call(serverUrl);
    } on Object catch (e, st) {
      _logger.warning('onServerConnected callback failed',
          error: e, stackTrace: st);
    }
  }

  Future<void> _authenticate(
    AuthProviderConfig provider, {
    required ConnectionSuccess probeResult,
  }) async {
    final gen = ++_generation;
    state.value = const Authenticating();

    final discoveryUrl =
        '${provider.serverUrl}/.well-known/openid-configuration';

    // Everything that can throw sits inside the `try`: the callers don't
    // await this method, so a throw outside it would leave the spinner up.
    try {
      final serverId = serverIdFromUrl(probeResult.serverUrl);
      final callbackState = _createCallbackState();
      await preAuthStateStorage.save(PreAuthState(
        serverUrl: probeResult.serverUrl,
        providerId: provider.id,
        discoveryUrl: discoveryUrl,
        clientId: provider.clientId,
        callbackState: callbackState,
        createdAt: DateTime.timestamp(),
        // Only the server the target was issued for gets it: the address
        // in the field can differ from the one the link named.
        frontendReturnTo:
            _returnTarget?.serverId == serverId ? _returnTarget?.path : null,
        serverName: probeResult.info?.name,
        serverDescription: probeResult.info?.description,
      ));
      final forceLoginPrompt = await inactivityLogoutFlags.isMarked(serverId);

      if (_isCancelled(gen)) return;

      final authResult = await authFlow.authenticate(
        provider,
        callbackState: callbackState,
        backendUrl: probeResult.serverUrl,
        forceLoginPrompt: forceLoginPrompt,
      );

      if (_isCancelled(gen)) return;

      onSignInCompleted?.call();

      final entry = serverManager.addServer(
        serverId: serverId,
        serverUrl: probeResult.serverUrl,
        name: probeResult.info?.name,
        description: probeResult.info?.description,
      );

      entry.auth.login(
        provider: OidcProvider(
          discoveryUrl: discoveryUrl,
          clientId: provider.clientId,
        ),
        tokens: AuthTokens(
          accessToken: authResult.accessToken,
          refreshToken: authResult.refreshToken ?? '',
          expiresAt: authResult.expiresAt ??
              DateTime.now().add(AuthTokens.defaultLifetime),
          idToken: authResult.idToken,
        ),
      );

      if (!_isCancelled(gen)) _notifyConnected(probeResult.serverUrl);

      // Post-login housekeeping is best-effort: the user is already
      // signed in, so a storage failure here must not bounce them to the
      // error state. The PreAuthState clear is guarded; the shipped inactivity
      // flag store and the two storage saves swallow their own failures. A
      // fork's flag store that throws still lands in the catch below.
      await preAuthStateStorage.clearBestEffort();
      // Only clear after a successful login. If the IdP challenge was
      // cancelled or failed, the flag stays set so the next attempt
      // also forces prompt=login.
      await inactivityLogoutFlags.clear(serverId);
      DefaultBackendUrlStorage.save(probeResult.serverUrl.toString());
      if (!_isCancelled(gen)) {
        await SelectedServerStorage.save(serverId);
        if (!_isCancelled(gen)) state.value = const Connected();
      }
    } on AuthRedirectInitiated {
      // Web: browser is redirecting to IdP. The flag stays set;
      // AuthCallbackScreen clears it after persisting the new tokens.
    } on AuthException catch (e) {
      await preAuthStateStorage.clearBestEffort();
      if (!_isCancelled(gen)) {
        final description = describeAuthFailure(
          kind: e.kind,
          oauthError: e.oauthError,
          serverUrl: probeResult.serverUrl.toString(),
        );
        state.value = UrlInput(
          message: e.kind == AuthFailureKind.cancelled
              ? ConnectNotice(description)
              : ConnectError(description),
        );
      }
    } catch (e, st) {
      if (e is Error) {
        // A bug. An Error can carry the value it rejected
        // (`ArgumentError.value`), so only what `describeFailure` keeps is
        // logged.
        _logger.error(
          'Authentication failed',
          attributes: {'failure': describeFailure(e)},
          stackTrace: st,
        );
      } else {
        // Anything else keeps `error:`. Here it is a PreAuthState save
        // failing (a PlatformException, or on web a DOMException from
        // localStorage, which is not a Dart Exception), on web the login URL
        // failing to parse, or a fork's InactivityLogoutFlagStorage failing
        // in `isMarked` or `clear`: platform text (a browser's names the
        // storage key, not the value), the server's host and the provider
        // id, none of them secret. A browser that refuses the login URL can
        // quote it, callback state included; the clear below makes that state
        // useless. A fork's exception text is the fork's to keep free of
        // secrets.
        _logger.error('Authentication failed', error: e, stackTrace: st);
      }
      await preAuthStateStorage.clearBestEffort();
      if (!_isCancelled(gen)) {
        state.value = UrlInput(
          message: ConnectError(
            describeAuthFailure(kind: AuthFailureKind.unknown),
          ),
        );
      }
    }
  }
}

String describeConnectionError(Object error, List<Uri> attemptedUrls) {
  final url = attemptedUrls.join(' or ');
  final String detail;
  final String? serverDetail;
  switch (error) {
    case agent.AuthException(:final statusCode, :final serverMessage):
      serverDetail = serverMessage;
      detail = statusCode == 401
          ? 'Authentication required. $url requires login '
              'credentials. ($statusCode)'
          : 'Access denied by $url. The server may require additional '
              'configuration or may be blocking this connection. '
              '($statusCode)';
    case NotFoundException(:final serverMessage):
      serverDetail = serverMessage;
      detail = 'Server at $url was reached, but the expected API '
          'endpoint was not found. The server version may be '
          'incompatible. (404)';
    case CancelledException(:final reason):
      serverDetail = null;
      detail =
          reason != null ? 'Request cancelled: $reason' : 'Request cancelled.';
    case NetworkException(:final isTimeout, :final message):
      serverDetail = isTimeout ? null : message;
      detail = isTimeout
          ? 'Connection to $url timed out. '
              'The server may be slow or unreachable.'
          : 'Cannot reach $url. Check the URL and your '
              'network connection.';
    case ApiException(:final statusCode, :final serverMessage):
      serverDetail = serverMessage;
      detail = statusCode >= 500
          ? 'Server error at $url. '
              'Please try again later. ($statusCode)'
          : 'Unexpected response from $url. ($statusCode)';
    default:
      return 'Connection to $url failed: $error';
  }
  return serverDetail != null ? '$detail\n\nDetails: $serverDetail' : detail;
}
