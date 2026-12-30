@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_agent/soliplex_agent.dart' hide AuthException;
import 'package:soliplex_frontend/src/modules/auth/platform/auth_flow.dart';
import 'package:soliplex_frontend/src/modules/auth/platform/auth_flow_web.dart';
import 'package:soliplex_frontend/src/modules/auth/platform/web_login_url.dart';

const _provider = AuthProviderConfig(
  id: 'keycloak',
  name: 'Keycloak',
  serverUrl: 'https://sso.example.com/realms/app',
  clientId: 'soliplex',
  scope: 'openid email profile',
);

class FakeUrlNavigator implements UrlNavigator {
  String? lastNavigatedUrl;

  @override
  String get origin => 'https://app.example.com';

  @override
  void navigateTo(String url) {
    lastNavigatedUrl = url;
  }
}

void main() {
  group('WebAuthFlow', () {
    late FakeUrlNavigator navigator;
    late WebAuthFlow authFlow;

    setUp(() {
      navigator = FakeUrlNavigator();
      authFlow = WebAuthFlow(navigator: navigator);
    });

    test('authenticate navigates to the login URL', () async {
      final backendUrl = Uri.parse('https://api.example.com');

      await expectLater(
        authFlow.authenticate(
          _provider,
          callbackState: 'callback-state-1',
          backendUrl: backendUrl,
          forceLoginPrompt: true,
        ),
        throwsA(isA<AuthRedirectInitiated>()),
      );

      expect(
        navigator.lastNavigatedUrl,
        '${webLoginUrl(
          frontendOrigin: navigator.origin,
          backendUrl: backendUrl,
          providerId: _provider.id,
          callbackState: 'callback-state-1',
          forceLoginPrompt: true,
        )}',
      );
    });

    test('endSession redirects to IdP logout endpoint', () async {
      await authFlow.endSession(
        discoveryUrl:
            'https://sso.example.com/.well-known/openid-configuration',
        endSessionEndpoint: 'https://sso.example.com/logout',
        idToken: 'my_id_token',
        clientId: 'soliplex',
      );

      expect(navigator.lastNavigatedUrl, isNotNull);
      final uri = Uri.parse(navigator.lastNavigatedUrl!);
      expect(uri.host, 'sso.example.com');
      expect(uri.path, '/logout');
      expect(uri.queryParameters['post_logout_redirect_uri'],
          'https://app.example.com');
      expect(uri.queryParameters['client_id'], 'soliplex');
      expect(uri.queryParameters['id_token_hint'], 'my_id_token');
    });

    test('endSession preserves existing query params on endpoint', () async {
      await authFlow.endSession(
        discoveryUrl:
            'https://sso.example.com/.well-known/openid-configuration',
        endSessionEndpoint: 'https://sso.example.com/logout?tenant=xyz',
        idToken: 'my_id_token',
        clientId: 'soliplex',
      );

      final uri = Uri.parse(navigator.lastNavigatedUrl!);
      expect(uri.queryParameters['tenant'], 'xyz');
      expect(uri.queryParameters['client_id'], 'soliplex');
    });

    test('endSession does nothing when endSessionEndpoint is null', () async {
      await authFlow.endSession(
        discoveryUrl:
            'https://sso.example.com/.well-known/openid-configuration',
        endSessionEndpoint: null,
        idToken: 'my_id_token',
        clientId: 'soliplex',
      );

      expect(navigator.lastNavigatedUrl, isNull);
    });

    test('endSession omits id_token_hint when there is no id token', () async {
      await authFlow.endSession(
        discoveryUrl:
            'https://sso.example.com/.well-known/openid-configuration',
        endSessionEndpoint: 'https://sso.example.com/logout',
        idToken: null,
        clientId: 'soliplex',
      );

      final uri = Uri.parse(navigator.lastNavigatedUrl!);
      expect(uri.queryParameters.containsKey('id_token_hint'), isFalse);
    });
  });
}
