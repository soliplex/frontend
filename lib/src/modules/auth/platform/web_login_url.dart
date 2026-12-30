import 'callback_params_parser.dart';

/// The backend's login address for [providerId], on [backendUrl] or, without
/// one, on [frontendOrigin].
///
/// `return_to` is the sign-in callback route with [callbackState] as its
/// `state`. The backend adds the tokens to the same query.
Uri webLoginUrl({
  required String frontendOrigin,
  required Uri? backendUrl,
  required String providerId,
  required String callbackState,
  required bool forceLoginPrompt,
}) {
  final returnTo = '$frontendOrigin/$authCallbackHash'
      '?state=${Uri.encodeQueryComponent(callbackState)}';

  // Build the query with Uri so values are percent-encoded. The '#' in
  // return_to must become %23; left bare it starts a fragment the browser
  // keeps client-side, dropping the callback path, the state and the prompt
  // before the request reaches the backend.
  return Uri.parse('${backendUrl ?? frontendOrigin}/api/login/$providerId')
      .replace(
    queryParameters: {
      'return_to': returnTo,
      if (forceLoginPrompt) 'prompt': 'login',
    },
  );
}
