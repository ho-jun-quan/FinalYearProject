import 'package:flutter/material.dart';

class ConnectionStatusBanner extends StatefulWidget {
  const ConnectionStatusBanner({
    super.key,
    required this.online,
    required this.message,
  });

  /// Null means connectivity is still being checked.
  final bool? online;
  final String message;

  @override
  State<ConnectionStatusBanner> createState() => _ConnectionStatusBannerState();
}

class _ConnectionStatusBannerState extends State<ConnectionStatusBanner>
    with SingleTickerProviderStateMixin {
  static const _countdownEnd = 8000 / 8350;
  bool? _lastKnownOnline;
  late final _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 8350),
  );

  @override
  void initState() {
    super.initState();
    _lastKnownOnline = widget.online;
    if (widget.online == true) {
      // Mounting an already-online screen is not a reconnection.
      _animation.value = 1;
    } else if (widget.online == false) {
      _animation.forward();
    }
  }

  @override
  void didUpdateWidget(ConnectionStatusBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Account-service and translated text changes must not replay the notice.
    if (widget.online != oldWidget.online) {
      final reconnected = widget.online == true && _lastKnownOnline == false;
      if (widget.online != null) _lastKnownOnline = widget.online;
      _animation.reset();
      if (widget.online == false || reconnected) {
        _animation.forward();
      } else if (widget.online == true) {
        _animation.value = 1;
      }
    }
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) {
        if (_animation.isCompleted) {
          return const SizedBox.shrink();
        }
        final exit = const Interval(
          _countdownEnd,
          1,
          curve: Curves.easeInOutCubic,
        ).transform(_animation.value);
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: 1 - exit,
            child: FractionalTranslation(
              translation: Offset(0, -exit),
              child: ColoredBox(
                color: theme.colorScheme.surfaceContainerHighest,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    child!,
                    if (widget.online != null)
                      LinearProgressIndicator(
                        value:
                            1 - (_animation.value / _countdownEnd).clamp(0, 1),
                        minHeight: 2,
                        borderRadius: BorderRadius.zero,
                        // A shrinking left-anchored bar moves right to left.
                        backgroundColor: Colors.transparent,
                        color: theme.colorScheme.primary,
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
      child: Semantics(
        liveRegion: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          child: Row(
            children: [
              Icon(
                widget.online == true
                    ? Icons.cloud_done_outlined
                    : Icons.cloud_off_outlined,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(widget.message, style: theme.textTheme.bodySmall),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
