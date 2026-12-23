import 'package:flutter/material.dart';
import 'package:soliplex_design/soliplex_design.dart';

/// Reports that the thread's latest messages could not be loaded, and why.
class LatestRunMissingBanner extends StatefulWidget {
  const LatestRunMissingBanner({
    required this.reason,
    required this.shutsThread,
    required this.onRetry,
    super.key,
  });

  final String reason;

  /// Whether the thread takes no message until a retry.
  final bool shutsThread;

  /// Loads the thread again. Completes when the load ends, whether or not it
  /// succeeded. Null when loading again cannot help.
  final Future<void> Function()? onRetry;

  @override
  State<LatestRunMissingBanner> createState() => _LatestRunMissingBannerState();
}

class _LatestRunMissingBannerState extends State<LatestRunMissingBanner> {
  bool _retrying = false;

  Future<void> _retry(Future<void> Function() load) async {
    setState(() => _retrying = true);
    await load();
    if (mounted) setState(() => _retrying = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onRetry = widget.onRetry;
    final style = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onErrorContainer,
    );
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.shutsThread
                      ? "Couldn't load the latest messages. Retry to continue "
                          'this thread.'
                      : "Couldn't load the latest messages.",
                  style: style,
                ),
                Text(widget.reason, style: style),
              ],
            ),
          ),
          if (onRetry != null)
            SoliplexButton.text(
              isCompact: true,
              isLoading: _retrying,
              onPressed: () => _retry(onRetry),
              child: const Text('Retry'),
            ),
        ],
      ),
    );
  }
}
