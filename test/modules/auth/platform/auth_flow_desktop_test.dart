import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:soliplex_client/soliplex_client.dart' hide AuthException;
import 'package:soliplex_frontend/src/modules/auth/platform/auth_flow.dart';
import 'package:soliplex_frontend/src/modules/auth/platform/auth_flow_desktop.dart';

const _provider = AuthProviderConfig(
  id: 'pydio',
  name: 'Authenticate with Enfold',
  serverUrl: 'https://idp.example/realms/r',
  clientId: 'client-1',
  scope: 'openid email profile',
);

const _discovery = {
  'authorization_endpoint': 'https://idp.example/realms/r/auth',
  'token_endpoint': 'https://idp.example/realms/r/token',
  'end_session_endpoint': 'https://idp.example/realms/r/logout',
};

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

/// Simulates the browser: hits the loopback redirect with [callback]'s
/// query parameters (given the authorization URL's own `state`).
Future<bool> Function(Uri) _browser(
  Map<String, String> Function(Uri authUri) callback, {
  void Function(Uri authUri)? onLaunch,
  String path = '/callback',
}) {
  return (authUri) async {
    onLaunch?.call(authUri);
    final redirect = Uri.parse(authUri.queryParameters['redirect_uri']!);
    final target = redirect.replace(
      path: path,
      queryParameters: callback(authUri),
    );
    unawaited(Future(() async {
      final client = HttpClient();
      try {
        final req = await client.getUrl(target);
        final res = await req.close();
        await res.drain<void>();
      } finally {
        client.close(force: true);
      }
    }));
    return true;
  };
}

void main() {
  late Map<String, String> tokenBody;
  late int tokenStatus;
  late Object tokenResponse;

  MockClient idp() => MockClient((request) async {
        if (request.url.path.endsWith('openid-configuration')) {
          return _json(_discovery);
        }
        if (request.url.toString() == _discovery['token_endpoint']) {
          tokenBody = request.bodyFields;
          return _json(tokenResponse, tokenStatus);
        }
        return http.Response('not found', 404);
      });

  setUp(() {
    tokenBody = {};
    tokenStatus = 200;
    tokenResponse = {
      'access_token': 'at',
      'refresh_token': 'rt',
      'id_token': 'idt',
      'expires_in': 300,
    };
  });

  group('DesktopAuthFlow.authenticate', () {
    test('returns tokens and sends a valid PKCE exchange', () async {
      late Uri launched;
      final flow = DesktopAuthFlow(
        httpClient: idp(),
        launcher: _browser(
          (u) => {'code': 'abc', 'state': u.queryParameters['state']!},
          onLaunch: (u) => launched = u,
        ),
      );

      final before = DateTime.now();
      final result = await flow.authenticate(_provider);

      expect(result.accessToken, 'at');
      expect(result.refreshToken, 'rt');
      expect(result.idToken, 'idt');
      expect(
        result.expiresAt!.isAfter(before.add(const Duration(seconds: 299))),
        isTrue,
      );

      final q = launched.queryParameters;
      expect(launched.origin, 'https://idp.example');
      expect(q['client_id'], 'client-1');
      expect(q['response_type'], 'code');
      expect(q['scope'], 'openid email profile');
      expect(q['code_challenge_method'], 'S256');
      expect(q['redirect_uri'], startsWith('http://127.0.0.1:'));
      expect(q['redirect_uri'], endsWith('/callback'));
      expect(q.containsKey('prompt'), isFalse);

      expect(tokenBody['grant_type'], 'authorization_code');
      expect(tokenBody['code'], 'abc');
      expect(tokenBody['client_id'], 'client-1');
      expect(tokenBody['redirect_uri'], q['redirect_uri']);
      final expected = base64Url
          .encode(
              sha256.convert(ascii.encode(tokenBody['code_verifier']!)).bytes)
          .replaceAll('=', '');
      expect(q['code_challenge'], expected);
    });

    test('forceLoginPrompt adds prompt=login', () async {
      late Uri launched;
      final flow = DesktopAuthFlow(
        httpClient: idp(),
        launcher: _browser(
          (u) => {'code': 'abc', 'state': u.queryParameters['state']!},
          onLaunch: (u) => launched = u,
        ),
      );

      await flow.authenticate(_provider, forceLoginPrompt: true);

      expect(launched.queryParameters['prompt'], 'login');
    });

    test('closes the loopback listener afterwards', () async {
      late Uri launched;
      final flow = DesktopAuthFlow(
        httpClient: idp(),
        launcher: _browser(
          (u) => {'code': 'abc', 'state': u.queryParameters['state']!},
          onLaunch: (u) => launched = u,
        ),
      );
      await flow.authenticate(_provider);

      final port = Uri.parse(launched.queryParameters['redirect_uri']!).port;
      await expectLater(
        Socket.connect(InternetAddress.loopbackIPv4, port),
        throwsA(isA<SocketException>()),
      );
    });

    test('ignores requests to other paths until the callback arrives',
        () async {
      final flow = DesktopAuthFlow(
        httpClient: idp(),
        launcher: (authUri) async {
          final redirect = Uri.parse(authUri.queryParameters['redirect_uri']!);
          unawaited(Future(() async {
            final c = HttpClient();
            try {
              final res = await (await c.getUrl(
                redirect.replace(path: '/favicon.ico'),
              ))
                  .close();
              await res.drain<void>();
              final ok = await (await c.getUrl(
                redirect.replace(queryParameters: {
                  'code': 'abc',
                  'state': authUri.queryParameters['state']!,
                }),
              ))
                  .close();
              await ok.drain<void>();
            } finally {
              c.close(force: true);
            }
          }));
          return true;
        },
      );

      final result = await flow.authenticate(_provider);

      expect(result.accessToken, 'at');
    });

    test('rejects a callback whose state does not match', () async {
      final flow = DesktopAuthFlow(
        httpClient: idp(),
        launcher: _browser((_) => {'code': 'abc', 'state': 'forged'}),
      );

      await expectLater(
        flow.authenticate(_provider),
        throwsA(
          isA<AuthException>()
              .having((e) => e.kind, 'kind', AuthFailureKind.unknown),
        ),
      );
      expect(tokenBody, isEmpty, reason: 'no token exchange on bad state');
    });

    test('maps access_denied to cancelled', () async {
      final flow = DesktopAuthFlow(
        httpClient: idp(),
        launcher: _browser(
          (u) => {
            'error': 'access_denied',
            'state': u.queryParameters['state']!,
          },
        ),
      );

      await expectLater(
        flow.authenticate(_provider),
        throwsA(
          isA<AuthException>()
              .having((e) => e.kind, 'kind', AuthFailureKind.cancelled)
              .having((e) => e.oauthError, 'oauthError', 'access_denied'),
        ),
      );
    });

    test('maps other IdP errors to idpRejected with the error code', () async {
      final flow = DesktopAuthFlow(
        httpClient: idp(),
        launcher: _browser(
          (u) => {
            'error': 'invalid_scope',
            'error_description': 'bad scope',
            'state': u.queryParameters['state']!,
          },
        ),
      );

      await expectLater(
        flow.authenticate(_provider),
        throwsA(
          isA<AuthException>()
              .having((e) => e.kind, 'kind', AuthFailureKind.idpRejected)
              .having((e) => e.oauthError, 'oauthError', 'invalid_scope')
              .having((e) => e.message, 'message', 'bad scope'),
        ),
      );
    });

    test('fails when the callback carries no code', () async {
      final flow = DesktopAuthFlow(
        httpClient: idp(),
        launcher: _browser((u) => {'state': u.queryParameters['state']!}),
      );

      await expectLater(
        flow.authenticate(_provider),
        throwsA(
          isA<AuthException>()
              .having((e) => e.kind, 'kind', AuthFailureKind.unknown),
        ),
      );
    });

    test('maps a token endpoint error to idpRejected', () async {
      tokenStatus = 400;
      tokenResponse = {
        'error': 'invalid_grant',
        'error_description': 'Code not valid',
      };
      final flow = DesktopAuthFlow(
        httpClient: idp(),
        launcher: _browser(
          (u) => {'code': 'abc', 'state': u.queryParameters['state']!},
        ),
      );

      await expectLater(
        flow.authenticate(_provider),
        throwsA(
          isA<AuthException>()
              .having((e) => e.kind, 'kind', AuthFailureKind.idpRejected)
              .having((e) => e.oauthError, 'oauthError', 'invalid_grant'),
        ),
      );
    });

    test('keeps an unparseable token body out of the exception', () async {
      final flow = DesktopAuthFlow(
        httpClient: MockClient((request) async {
          if (request.url.path.endsWith('openid-configuration')) {
            return _json(_discovery);
          }
          return http.Response('{"access_token": "SECRET-TOKEN" oops', 200);
        }),
        launcher: _browser(
          (u) => {'code': 'abc', 'state': u.queryParameters['state']!},
        ),
      );

      await expectLater(
        flow.authenticate(_provider),
        throwsA(
          isA<AuthException>()
              .having((e) => e.kind, 'kind', AuthFailureKind.unknown)
              .having((e) => e.toString(), 'text', isNot(contains('SECRET'))),
        ),
      );
    });

    test('maps a non-JSON token error body to idpRejected', () async {
      final flow = DesktopAuthFlow(
        httpClient: MockClient((request) async {
          if (request.url.path.endsWith('openid-configuration')) {
            return _json(_discovery);
          }
          return http.Response('<html>bad gateway</html>', 502);
        }),
        launcher: _browser(
          (u) => {'code': 'abc', 'state': u.queryParameters['state']!},
        ),
      );

      await expectLater(
        flow.authenticate(_provider),
        throwsA(
          isA<AuthException>()
              .having((e) => e.kind, 'kind', AuthFailureKind.idpRejected)
              .having((e) => e.message, 'message', contains('502')),
        ),
      );
    });

    test('fails when the token response has no access token', () async {
      tokenResponse = {'id_token': 'idt'};
      final flow = DesktopAuthFlow(
        httpClient: idp(),
        launcher: _browser(
          (u) => {'code': 'abc', 'state': u.queryParameters['state']!},
        ),
      );

      await expectLater(
        flow.authenticate(_provider),
        throwsA(
          isA<AuthException>()
              .having((e) => e.kind, 'kind', AuthFailureKind.unknown),
        ),
      );
    });

    test('reports noBrowser when the browser cannot be launched', () async {
      final flow = DesktopAuthFlow(
        httpClient: idp(),
        launcher: (_) async => false,
      );

      await expectLater(
        flow.authenticate(_provider),
        throwsA(
          isA<AuthException>()
              .having((e) => e.kind, 'kind', AuthFailureKind.noBrowser),
        ),
      );
    });

    test('treats no callback within the timeout as cancelled', () async {
      final flow = DesktopAuthFlow(
        httpClient: idp(),
        timeout: const Duration(milliseconds: 100),
        launcher: (_) async => true,
      );

      await expectLater(
        flow.authenticate(_provider),
        throwsA(
          isA<AuthException>()
              .having((e) => e.kind, 'kind', AuthFailureKind.cancelled),
        ),
      );
    });

    test('reports discoveryUnreachable on a non-200 discovery', () async {
      final flow = DesktopAuthFlow(
        httpClient: MockClient((_) async => http.Response('nope', 500)),
        launcher: (_) async => true,
      );

      await expectLater(
        flow.authenticate(_provider),
        throwsA(
          isA<AuthException>().having(
            (e) => e.kind,
            'kind',
            AuthFailureKind.discoveryUnreachable,
          ),
        ),
      );
    });

    test('reports discoveryUnreachable when endpoints are missing', () async {
      final flow = DesktopAuthFlow(
        httpClient: MockClient((_) async => _json({'issuer': 'x'})),
        launcher: (_) async => true,
      );

      await expectLater(
        flow.authenticate(_provider),
        throwsA(
          isA<AuthException>().having(
            (e) => e.kind,
            'kind',
            AuthFailureKind.discoveryUnreachable,
          ),
        ),
      );
    });

    test('reports discoveryUnreachable when discovery is not an object',
        () async {
      final flow = DesktopAuthFlow(
        httpClient: MockClient((_) async => _json(['not', 'an', 'object'])),
        launcher: (_) async => true,
      );

      await expectLater(
        flow.authenticate(_provider),
        throwsA(
          isA<AuthException>().having(
            (e) => e.kind,
            'kind',
            AuthFailureKind.discoveryUnreachable,
          ),
        ),
      );
    });

    test('reports network on a discovery socket failure', () async {
      final flow = DesktopAuthFlow(
        httpClient: MockClient((_) async => throw const SocketException('x')),
        launcher: (_) async => true,
      );

      await expectLater(
        flow.authenticate(_provider),
        throwsA(
          isA<AuthException>()
              .having((e) => e.kind, 'kind', AuthFailureKind.network),
        ),
      );
    });
  });

  group('DesktopAuthFlow.endSession', () {
    test('opens the given end-session endpoint with id_token_hint', () async {
      Uri? launched;
      final flow = DesktopAuthFlow(
        httpClient: idp(),
        launcher: (u) async {
          launched = u;
          return true;
        },
      );

      await flow.endSession(
        discoveryUrl: 'https://idp.example/.well-known/openid-configuration',
        endSessionEndpoint: 'https://idp.example/realms/r/logout',
        idToken: 'idt',
        clientId: 'client-1',
      );

      expect(launched!.path, '/realms/r/logout');
      expect(launched!.queryParameters['id_token_hint'], 'idt');
      expect(launched!.queryParameters['client_id'], 'client-1');
    });

    test('falls back to the discovery document and omits a null hint',
        () async {
      Uri? launched;
      final flow = DesktopAuthFlow(
        httpClient: idp(),
        launcher: (u) async {
          launched = u;
          return true;
        },
      );

      await flow.endSession(
        discoveryUrl:
            'https://idp.example/realms/r/.well-known/openid-configuration',
        endSessionEndpoint: null,
        idToken: null,
        clientId: 'client-1',
      );

      expect(launched!.path, '/realms/r/logout');
      expect(launched!.queryParameters.containsKey('id_token_hint'), isFalse);
    });

    test('does nothing when no end-session endpoint is known', () async {
      var launches = 0;
      final flow = DesktopAuthFlow(
        httpClient: MockClient((_) async => _json({'issuer': 'x'})),
        launcher: (_) async {
          launches++;
          return true;
        },
      );

      await flow.endSession(
        discoveryUrl: 'https://idp.example/.well-known/openid-configuration',
        endSessionEndpoint: null,
        idToken: 'idt',
        clientId: 'client-1',
      );

      expect(launches, 0);
    });
  });
}
