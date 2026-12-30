import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_frontend/src/modules/auth/platform/callback_params.dart';
import 'package:soliplex_frontend/src/modules/auth/platform/callback_params_parser.dart';
import 'package:soliplex_frontend/src/modules/auth/platform/web_login_url.dart';

Uri _loginUrl({
  Uri? backendUrl,
  String callbackState = 'callback-state-1',
  bool forceLoginPrompt = false,
}) =>
    webLoginUrl(
      frontendOrigin: 'https://app.example.com',
      backendUrl: backendUrl,
      providerId: 'keycloak',
      callbackState: callbackState,
      forceLoginPrompt: forceLoginPrompt,
    );

void main() {
  group('webLoginUrl', () {
    test('points at the backend, or at the frontend origin without one', () {
      expect(
        '${_loginUrl(backendUrl: Uri.parse('https://api.example.com'))}',
        startsWith('https://api.example.com/api/login/keycloak?'),
      );
      expect(
        '${_loginUrl()}',
        startsWith('https://app.example.com/api/login/keycloak?'),
      );
    });

    test('asks for a login prompt only when forced', () {
      expect(_loginUrl().queryParameters, isNot(contains('prompt')));
      expect(
        _loginUrl(forceLoginPrompt: true).queryParameters['prompt'],
        'login',
      );
    });

    test('return_to brings the callback state back to the parser', () {
      const callbackState = 'a+b&c=d';
      final url = _loginUrl(callbackState: callbackState);

      // A fragment on the login URL would never reach the backend.
      expect(url.fragment, isEmpty);
      final returnTo = url.queryParameters['return_to']!;
      expect(returnTo, startsWith('https://app.example.com/#'));

      // The backend adds its parameters to the query in the fragment.
      final callback = '$returnTo&token=abc';
      final query =
          callbackQueryFromHash(callback.substring(callback.indexOf('#')));
      final params = captureCallback(stashedQuery: query, hash: '').params;

      expect(
        params,
        isA<WebCallbackSuccess>()
            .having((p) => p.state, 'state', callbackState)
            .having((p) => p.accessToken, 'accessToken', 'abc'),
      );
    });
  });
}
