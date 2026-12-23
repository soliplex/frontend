import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_design/soliplex_design.dart';

import '../../core/routes.dart';
import '../../core/stored_flag.dart';
import '../auth/server_entry.dart';
import '../auth/ui/home_shell.dart';
import 'bandwidth_preference.dart';

const _lowBandwidthTitle = 'Low bandwidth mode';
const _fullHistoryTitle = 'Send full message history';

class PreferencesScreen extends StatefulWidget {
  const PreferencesScreen({
    super.key,
    required this.appName,
    required this.preference,
    required this.sendFullHistory,
    required this.servers,
    this.logo,
  });

  final String appName;
  final Widget? logo;
  final BandwidthPreference preference;
  final StoredFlag sendFullHistory;

  /// The servers whose support for low bandwidth mode the page lists.
  final ReadonlySignal<Map<String, ServerEntry>> servers;

  @override
  State<PreferencesScreen> createState() => _PreferencesScreenState();
}

class _PreferencesScreenState extends State<PreferencesScreen> {
  /// The titles of the settings whose last change failed to save. A later save
  /// of the same setting that succeeds removes it, so a banner never speaks
  /// for a value already stored.
  final Set<String> _unsaved = {};

  @override
  void initState() {
    super.initState();
    // While the mode is on, opening the page looks each server up again,
    // which also picks up a profile name the server has since changed; while
    // it is off, the page shows no result to refresh.
    if (widget.preference.lowBandwidth.value) _checkServers();
  }

  void _checkServers() => unawaited(
        widget.preference.checkServers([
          for (final entry in widget.servers.value.values) entry.connection,
        ]),
      );

  /// Shows or clears the banner of the setting titled [title] once [save]
  /// says whether its change was saved.
  Future<void> _report(String title, Future<bool> save) async {
    final saved = await save;
    if (!mounted) return;
    setState(() => saved ? _unsaved.remove(title) : _unsaved.add(title));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            HomeShellHeader(
              appName: widget.appName,
              logo: widget.logo,
              showUtilityMenu: false,
              leading: IconButton(
                icon: Icon(Icons.adaptive.arrow_back),
                tooltip: 'Back',
                onPressed: () => context.canPop()
                    ? context.pop()
                    : context.go(AppRoutes.home),
              ),
            ),
            for (final title in _unsaved)
              _UnsavedBanner(
                title: title,
                onDismiss: () => setState(() => _unsaved.remove(title)),
              ),
            Expanded(
              child: ListView(
                children: [
                  Watch(
                    (context) => SwitchListTile(
                      title: const Text(_lowBandwidthTitle),
                      subtitle: const Text(
                        "Show each reply once it's complete instead of "
                        "streaming it as it's written. Uses less data on "
                        'slow connections, on servers that support it.',
                      ),
                      value: widget.preference.lowBandwidth.value,
                      onChanged: (value) => _report(
                        _lowBandwidthTitle,
                        widget.preference.setLowBandwidth(value),
                      ),
                    ),
                  ),
                  _ServerSupport(
                    preference: widget.preference,
                    servers: widget.servers,
                  ),
                  Watch(
                    (context) => SwitchListTile(
                      title: const Text(_fullHistoryTitle),
                      subtitle: const Text(
                        'Send the whole conversation with each message '
                        "instead of only what's new. For troubleshooting. "
                        'Uses more data, and some networks may block it.',
                      ),
                      value: widget.sendFullHistory.isOn.value,
                      onChanged: (value) => _report(
                        _fullHistoryTitle,
                        widget.sendFullHistory.set(value),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// While low bandwidth mode is on, lists the servers that cannot honour it
/// and, on a line of their own, those whose support could not be checked,
/// with a progress row while any lookup is in flight.
class _ServerSupport extends StatelessWidget {
  const _ServerSupport({required this.preference, required this.servers});

  final BandwidthPreference preference;
  final ReadonlySignal<Map<String, ServerEntry>> servers;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Watch((context) {
      if (!preference.lowBandwidth.value) return const SizedBox.shrink();
      final lookups = preference.profileLookups.value;
      final entries = servers.value.values;
      List<String> namesWhere(bool Function(ProfileLookup?) test) => [
            for (final entry in entries)
              if (test(lookups[entry.serverId])) entry.displayName,
          ];
      final checkingServers = preference.checkingServers.value;
      final checking =
          entries.any((entry) => checkingServers.contains(entry.serverId));
      final notOffered = namesWhere((l) => l is ProfileNotOffered);
      final unchecked = namesWhere((l) => l is ProfileCouldNotCheck);
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          SoliplexSpacing.s4,
          0,
          SoliplexSpacing.s4,
          SoliplexSpacing.s2,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (checking)
              Row(
                children: [
                  const SizedBox.square(
                    dimension: SoliplexSpacing.s3,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: SoliplexSpacing.s2),
                  Text('Checking servers…', style: style),
                ],
              ),
            if (notOffered.isNotEmpty)
              Text('Not available on: ${notOffered.join(', ')}', style: style),
            if (unchecked.isNotEmpty)
              Text("Couldn't check: ${unchecked.join(', ')}", style: style),
          ],
        ),
      );
    });
  }
}

/// Tells the user the last change to the setting titled [title] applies to
/// this session only.
class _UnsavedBanner extends StatelessWidget {
  const _UnsavedBanner({required this.title, required this.onDismiss});

  final String title;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = SoliplexTheme.of(context).colors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: SoliplexSpacing.s3,
        vertical: SoliplexSpacing.s2,
      ),
      color: colors.warningContainer,
      child: Row(
        children: [
          Icon(
            Icons.warning_amber_rounded,
            size: 16,
            color: colors.onWarningContainer,
          ),
          const SizedBox(width: SoliplexSpacing.s2),
          Expanded(
            child: Text(
              'Couldn\'t save "$title". The change applies until the app '
              'restarts.',
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: colors.onWarningContainer),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 16),
            tooltip: 'Dismiss',
            onPressed: onDismiss,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
          ),
        ],
      ),
    );
  }
}
