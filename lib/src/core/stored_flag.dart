import 'package:shared_preferences/shared_preferences.dart';
import 'package:soliplex_agent/soliplex_agent.dart';

/// A device-wide on/off setting kept in shared_preferences.
///
/// Off is the default, and what a failed read leaves. Storage is best-effort:
/// a failure is logged to the owner's logger, naming the setting by its label
/// and key, and never thrown, so a missing setting cannot stop the app
/// starting. Only for values that are not sensitive.
///
/// Call [load] once, before any [set]: a read replaces whatever [set] applied,
/// and its failure log assumes the value is still the default.
class StoredFlag {
  StoredFlag({
    required String key,
    required String label,
    required Logger logger,
    Future<SharedPreferences> Function()? prefsFactory,
  })  : _key = key,
        _label = label,
        _logger = logger,
        _prefsFactory = prefsFactory ?? SharedPreferences.getInstance;

  final String _key;
  final String _label;
  final Logger _logger;
  final Future<SharedPreferences> Function() _prefsFactory;

  final Signal<bool> _isOn = Signal<bool>(false);
  ReadonlySignal<bool> get isOn => _isOn;

  Future<void> load() async {
    try {
      final prefs = await _prefsFactory();
      _isOn.value = prefs.getBool(_key) ?? false;
    } catch (e, st) {
      // A shared_preferences failure carries no user or backend value.
      _logger.error(
        'Failed to read $_label; defaulting to off',
        error: e,
        stackTrace: st,
        attributes: {'key': _key},
      );
    }
  }

  /// Applies [value] at once; returns whether it was saved.
  Future<bool> set(bool value) async {
    _isOn.value = value;
    try {
      final prefs = await _prefsFactory();
      // Android reports a failed commit by returning false, not by throwing.
      final saved = await prefs.setBool(_key, value);
      if (!saved) {
        _logger.error(
          'Failed to save $_label',
          attributes: {'key': _key, 'value': value},
        );
      }
      return saved;
    } catch (e, st) {
      // A shared_preferences failure carries no user or backend value.
      _logger.error(
        'Failed to save $_label',
        error: e,
        stackTrace: st,
        attributes: {'key': _key, 'value': value},
      );
      return false;
    }
  }
}
