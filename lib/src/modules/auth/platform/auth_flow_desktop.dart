import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:soliplex_agent/soliplex_agent.dart' hide AuthException;
import 'package:soliplex_logging/soliplex_logging.dart';
import 'package:url_launcher/url_launcher.dart';

import 'auth_flow.dart';

final Logger _logger =
    LogManager.instance.getLogger('soliplex.auth_flow_desktop');

/// Desktop (Windows/Linux) OIDC flow: authorization code + PKCE using the
/// system browser and a loopback (`http://127.0.0.1:<port>/callback`)
/// redirect, per RFC 8252. `flutter_appauth` has no desktop implementation.
///
/// The IdP client must allow loopback redirect URIs.
class DesktopAuthFlow implements AuthFlow {
  DesktopAuthFlow({
    http.Client? httpClient,
    Duration? timeout,
    Future<bool> Function(Uri url)? launcher,
  })  : _http = httpClient ?? http.Client(),
        _timeout = timeout ?? const Duration(minutes: 5),
        _launch = launcher ?? _launchExternal;

  final http.Client _http;
  final Duration _timeout;
  final Future<bool> Function(Uri url) _launch;

  static Future<bool> _launchExternal(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  @override
  Future<AuthResult> authenticate(
    AuthProviderConfig provider, {
    Uri? backendUrl,
    bool forceLoginPrompt = false,
  }) async {
    final discovery = await _discover(provider.serverUrl);
    final authEndpoint = discovery['authorization_endpoint'] as String?;
    final tokenEndpoint = discovery['token_endpoint'] as String?;
    if (authEndpoint == null || tokenEndpoint == null) {
      throw const AuthException(
        'Discovery document missing endpoints',
        kind: AuthFailureKind.discoveryUnreachable,
      );
    }

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final redirectUri = 'http://127.0.0.1:${server.port}/callback';
      final verifier = _randomString(64);
      final challenge = base64Url
          .encode(sha256.convert(ascii.encode(verifier)).bytes)
          .replaceAll('=', '');
      final state = _randomString(32);

      final authUri = Uri.parse(authEndpoint).replace(
        queryParameters: {
          ...Uri.parse(authEndpoint).queryParameters,
          'client_id': provider.clientId,
          'response_type': 'code',
          'redirect_uri': redirectUri,
          if (provider.scope != null) 'scope': provider.scope!,
          'state': state,
          'code_challenge': challenge,
          'code_challenge_method': 'S256',
          if (forceLoginPrompt) 'prompt': 'login',
        },
      );

      if (!await _launch(authUri)) {
        throw const AuthException(
          'Could not open the system browser',
          kind: AuthFailureKind.noBrowser,
        );
      }

      final params = await _awaitCallback(server);
      if (params['state'] != state) {
        throw const AuthException(
          'State mismatch in sign-in callback',
          kind: AuthFailureKind.unknown,
        );
      }
      final error = params['error'];
      if (error != null) {
        throw AuthException(
          params['error_description'] ?? error,
          kind: error == 'access_denied'
              ? AuthFailureKind.cancelled
              : AuthFailureKind.idpRejected,
          oauthError: error,
        );
      }
      final code = params['code'];
      if (code == null) {
        throw const AuthException(
          'No authorization code in callback',
          kind: AuthFailureKind.unknown,
        );
      }

      return await _exchange(
        tokenEndpoint: tokenEndpoint,
        clientId: provider.clientId,
        code: code,
        redirectUri: redirectUri,
        verifier: verifier,
      );
    } finally {
      await server.close(force: true);
    }
  }

  Future<Map<String, dynamic>> _discover(String serverUrl) async {
    try {
      final r = await _http.get(
        Uri.parse('$serverUrl/.well-known/openid-configuration'),
      );
      if (r.statusCode != 200) {
        throw const AuthException(
          'Discovery document unreachable',
          kind: AuthFailureKind.discoveryUnreachable,
        );
      }
      return jsonDecode(r.body) as Map<String, dynamic>;
    } on SocketException catch (e) {
      _logger.warning('Discovery network failure', error: e);
      throw const AuthException(
        'Network error during discovery',
        kind: AuthFailureKind.network,
      );
    } on FormatException {
      throw const AuthException(
        'Discovery document was not JSON',
        kind: AuthFailureKind.discoveryUnreachable,
      );
    } on TypeError {
      throw const AuthException(
        'Discovery document was not a JSON object',
        kind: AuthFailureKind.discoveryUnreachable,
      );
    }
  }

  Future<Map<String, String>> _awaitCallback(HttpServer server) async {
    try {
      await for (final req in server.timeout(_timeout)) {
        if (req.uri.path != '/callback') {
          req.response.statusCode = 404;
          await req.response.close();
          continue;
        }
        req.response
          ..headers.contentType = ContentType.html
          // Browsers only honour window.close() for some tabs, so the text
          // stays as the fallback.
          ..write('<html><body style="font-family:sans-serif">'
              '<h3>Signed in. You can close this tab and return to '
              'Soliplex.</h3>'
              '<script>setTimeout(function(){window.close();},1500);'
              '</script></body></html>');
        await req.response.close();
        return req.uri.queryParameters;
      }
    } on TimeoutException {
      throw const AuthException(
        'Sign-in timed out',
        kind: AuthFailureKind.cancelled,
      );
    }
    throw const AuthException(
      'Sign-in was interrupted',
      kind: AuthFailureKind.cancelled,
    );
  }

  Future<AuthResult> _exchange({
    required String tokenEndpoint,
    required String clientId,
    required String code,
    required String redirectUri,
    required String verifier,
  }) async {
    final http.Response r;
    try {
      r = await _http.post(
        Uri.parse(tokenEndpoint),
        body: {
          'grant_type': 'authorization_code',
          'code': code,
          'redirect_uri': redirectUri,
          'client_id': clientId,
          'code_verifier': verifier,
        },
      );
    } on SocketException catch (e) {
      _logger.warning('Token exchange network failure', error: e);
      throw const AuthException(
        'Network error during token exchange',
        kind: AuthFailureKind.network,
      );
    }
    final Map<String, dynamic> json;
    try {
      json = jsonDecode(r.body) as Map<String, dynamic>;
    } on Object catch (e, st) {
      // The body is a token response, and a FormatException carries a window
      // of its source, so only the failure's shape is logged.
      _logger.warning(
        'Token endpoint returned an unparseable body',
        attributes: {
          'status': r.statusCode,
          'bodyLength': r.body.length,
          'failure': describeFailure(e),
        },
        stackTrace: st,
      );
      throw AuthException(
        'Token endpoint returned an unreadable response '
        '(HTTP ${r.statusCode})',
        kind: r.statusCode == 200
            ? AuthFailureKind.unknown
            : AuthFailureKind.idpRejected,
      );
    }
    if (r.statusCode != 200) {
      final error = json['error'];
      final description = json['error_description'];
      throw AuthException(
        description is String
            ? description
            : error is String
                ? error
                : 'Token exchange failed (HTTP ${r.statusCode})',
        kind: AuthFailureKind.idpRejected,
        oauthError: error is String ? error : null,
      );
    }
    final accessToken = json['access_token'];
    if (accessToken is! String) {
      throw const AuthException(
        'IdP returned success but no access token',
        kind: AuthFailureKind.unknown,
      );
    }
    final expiresIn = json['expires_in'];
    return AuthResult(
      accessToken: accessToken,
      refreshToken: json['refresh_token'] as String?,
      idToken: json['id_token'] as String?,
      expiresAt: expiresIn is num
          ? DateTime.now().add(Duration(seconds: expiresIn.toInt()))
          : null,
    );
  }

  @override
  Future<void> endSession({
    required String discoveryUrl,
    required String? endSessionEndpoint,
    required String? idToken,
    required String clientId,
  }) async {
    var endpoint = endSessionEndpoint;
    if (endpoint == null) {
      try {
        final r = await _http.get(Uri.parse(discoveryUrl));
        endpoint = (jsonDecode(r.body)
            as Map<String, dynamic>)['end_session_endpoint'] as String?;
      } on Object catch (e) {
        // Forwarded whole: all this can carry is the discovery URL, a public
        // setting, and a public discovery document's parse position. No
        // credential is read here.
        _logger.warning('End-session discovery failed', error: e);
      }
    }
    if (endpoint == null) return;
    final uri = Uri.parse(endpoint).replace(
      queryParameters: {
        ...Uri.parse(endpoint).queryParameters,
        'client_id': clientId,
        if (idToken != null) 'id_token_hint': idToken,
      },
    );
    await _launch(uri);
  }

  static String _randomString(int length) {
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';
    final rnd = Random.secure();
    return List.generate(length, (_) => chars[rnd.nextInt(chars.length)])
        .join();
  }
}
