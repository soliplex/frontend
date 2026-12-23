import 'package:flutter/material.dart';
import 'package:soliplex_design/soliplex_design.dart';

/// Reports that the thread's latest messages could not be loaded, so it takes
/// no message until a retry loads them.
class LatestRunMissingBanner extends StatefulWidget {
  const LatestRunMissingBanner({required this.onRetry, super.key});

  /// Loads the thread again. Completes when the load ends, whether or not it
  /// succeeded.
  final Future<void> Function() onRetry;

  @override
  State<LatestRunMissingBanner> createState() => _LatestRunMissingBannerState();
}

class _LatestRunMissingBannerState extends State<LatestRunMissingBanner> {
  bool _retrying = false;

  Future<void> _retry() async {
    setState(() => _retrying = true);
    await widget.onRetry();
    if (mounted) setState(() => _retrying = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Ink(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: SoliplexSpacing.s3,
        vertical: SoliplexSpacing.s2,
      ),
      color: theme.colorScheme.errorContainer,
      child: Row(
        children: [
          Icon(Icons.error_outline, size: 16, color: theme.colorScheme.error),
          const SizedBox(width: SoliplexSpacing.s2),
          Expanded(
            child: Text(
              "Couldn't load the latest messages. Retry to continue this "
              'thread.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onErrorContainer,
              ),
            ),
          ),
          SoliplexButton.text(
            isCompact: true,
            isLoading: _retrying,
            onPressed: _retry,
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}
