import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../../../core/inactivity/inactivity_provider.dart';
import '../../../core/routes.dart';
import '../auth_failure_description.dart';
import '../auth_providers.dart';
import '../auth_tokens.dart';
import '../default_backend_url.dart';
import '../platform/auth_flow.dart';
import '../platform/callback_params.dart';
import '../pre_auth_state.dart';
import '../selected_server_storage.dart';
import '../server_entry.dart';
import '../server_manager.dart';
import 'home_shell.dart';
import 'package:soliplex_design/soliplex_design.dart';

final Logger _logger =
    LogManager.instance.getLogger('soliplex.auth_callback_screen');

class AuthCallbackScreen extends ConsumerStatefulWidget {
  const AuthCallbackScreen({
    super.key,
    required this.serverManager,
    this.appName = 'Soliplex',
    this.logo,
  });

  final ServerManager serverManager;
  final String appName;
  final Widget? logo;

  @override
  ConsumerState<AuthCallbackScreen> createState() => _AuthCallbackScreenState();
}

class _AuthCallbackScreenState extends ConsumerState<AuthCallbackScreen> {
  String? _error;
  bool _processing = true;

  @override
  void initState() {
    super.initState();
    _processCallback();
  }

  Future<void> _processCallback() async {
    try {
      final params = ref.read(callbackParamsProvider);

      switch (params) {
        case NoCallbackParams():
          _fail('No callback parameters received.');
          return;
        case WebCallbackMalformed():
          _fail('The sign-in response could not be read. Please try again.');
          return;
        case WebCallbackError(:final error):
          _logger.warning(
            'Auth callback returned an OAuth error',
            error: error,
          );
          _fail(describeAuthFailure(
            kind: AuthFailureKind.idpRejected,
            oauthError: error,
          ));
          return;
        case WebCallbackSuccess():
          break;
      }

      final accessToken = params.accessToken;

      final preAuth = await ref.read(preAuthStateStorageProvider).load();
      if (!mounted) return;
      if (preAuth == null) {
        _fail('Authentication session expired or missing. Please try again.');
        return;
      }

      // Before the clear: a callback for some other sign-in must leave this
      // one able to complete.
      if (params.state == null || params.state != preAuth.callbackState) {
        _logger.warning(
          'Rejected a callback that does not match the pending sign-in',
          attributes: {
            'callbackHasState': params.state != null,
            'pendingHasState': preAuth.callbackState != null,
            'serverId': serverIdFromUrl(preAuth.serverUrl),
            'providerId': preAuth.providerId,
            'pendingCreatedAt': preAuth.createdAt.toIso8601String(),
          },
        );
        _fail('This sign-in response does not match the latest sign-in started '
            'in this browser. Please sign in again.');
        return;
      }

      await ref.read(preAuthStateStorageProvider).clearBestEffort();
      if (!mounted) return;

      ref.read(inactivityMonitorProvider)?.recordSignIn();

      final serverId = serverIdFromUrl(preAuth.serverUrl);
      final entry = widget.serverManager.addServer(
        serverId: serverId,
        serverUrl: preAuth.serverUrl,
        name: preAuth.serverName,
        description: preAuth.serverDescription,
      );

      entry.auth.login(
        provider: OidcProvider(
          discoveryUrl: preAuth.discoveryUrl,
          clientId: preAuth.clientId,
        ),
        tokens: AuthTokens(
          accessToken: accessToken,
          refreshToken: params.refreshToken ?? '',
          expiresAt: params.expiresIn != null
              ? DateTime.now().add(Duration(seconds: params.expiresIn!))
              : DateTime.now().add(AuthTokens.defaultLifetime),
          idToken: params.idToken,
        ),
      );

      // Web: the inactivity flag survived the redirect via storage.
      // Clear it now that a credential-challenged sign-in has completed.
      await ref.read(inactivityLogoutFlagsProvider).clear(serverId);

      // Record the connected server as the active selection so the lobby
      // restores it on its next boot (best-effort; never throws).
      await SelectedServerStorage.save(serverId);

      // Mirror the native sign-in: persist the backend URL so the empty home
      // screen prefills it (best-effort; never throws).
      await DefaultBackendUrlStorage.save(preAuth.serverUrl.toString());

      // Every PreAuthState's return page passed isSafeReturnTo in its
      // constructor.
      if (mounted) context.go(preAuth.frontendReturnTo ?? AppRoutes.lobby);
    } catch (e, st) {
      // Through `describeFailure`: an `expires_in` past DateTime's range
      // throws a RangeError carrying a value derived from the callback link,
      // so only its type and parameter name are logged.
      _logger.error(
        'Auth callback failed',
        attributes: {'failure': describeFailure(e)},
        stackTrace: st,
      );
      _fail('Something went wrong. Please try again.');
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _error = message;
      _processing = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_processing && _error == null) {
      return HomeShell(
        appName: widget.appName,
        logo: widget.logo,
        child: const Center(
          child: Padding(
            padding: EdgeInsets.all(SoliplexSpacing.s4),
            child: CircularProgressIndicator(),
          ),
        ),
      );
    }

    final theme = Theme.of(context);
    return HomeShell(
      appName: widget.appName,
      logo: widget.logo,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.error_outline, size: 48, color: theme.colorScheme.error),
          const SizedBox(height: SoliplexSpacing.s4),
          SelectableText(
            _error ?? 'An error occurred',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: SoliplexSpacing.s4),
          SoliplexButton.filled(
            onPressed: () => context.go(AppRoutes.home),
            child: const Text('Back to home'),
          ),
        ],
      ),
    );
  }
}
