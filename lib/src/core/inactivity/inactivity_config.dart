/// Compile-time configuration for the inactivity-logout feature.
///
/// `warningDuration` is the idle interval before the "stay signed in?"
/// dialog appears. `graceDuration` is the further idle interval before the
/// app performs a local logout, and the dialog shows the part that is left.
/// Defaults: 10 minutes of inactivity, then a 5-minute grace.
///
/// Pass [InactivityConfig.disabled] to opt out. Setting only one duration to
/// zero trips an assert in a debug build and turns the limit off in a release
/// build.
class InactivityConfig {
  const InactivityConfig({
    this.warningDuration = defaultWarningDuration,
    this.graceDuration = defaultGraceDuration,
  });

  static const Duration defaultWarningDuration = Duration(minutes: 10);
  static const Duration defaultGraceDuration = Duration(minutes: 5);

  static const InactivityConfig disabled = InactivityConfig(
    warningDuration: Duration.zero,
    graceDuration: Duration.zero,
  );

  final Duration warningDuration;
  final Duration graceDuration;

  /// The whole idle interval before the local logout.
  Duration get limit => warningDuration + graceDuration;

  bool get isEnabled =>
      warningDuration > Duration.zero && graceDuration > Duration.zero;
}
