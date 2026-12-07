class SendError {
  const SendError(this.error, {this.unsentText});
  final Object error;

  /// The message that never went out, encoded as a composer draft — text with
  /// a marker holding each image's place. Restore it through the composer's
  /// `restoreDraft` rather than assigning it as text, or every image the user
  /// attached vanishes without them seeing it go.
  final String? unsentText;
}

/// What the error banner says when an A2UI action never reached the agent:
/// that the form was not sent, then [reason]. [canRetry] says whether
/// pressing the form's button again can succeed: not when the backend
/// refused the user, nor when the redirect to sign-in drops what they typed.
String unsentFormMessage(Object reason, {required bool canRetry}) => canRetry
    ? 'The form could not be sent; try again. $reason'
    : 'The form could not be sent. $reason';

/// What a log record says about the A2UI action [action]: which action, on
/// which surface, from which of its components. Its `context` is left out:
/// it holds what the user typed into the form.
Map<String, Object?> a2uiActionLogAttributes(Map<String, dynamic> action) => {
      'kind': 'a2uiAction',
      'name': action['name'],
      'surfaceId': action['surfaceId'],
      'sourceComponentId': action['sourceComponentId'],
    };
