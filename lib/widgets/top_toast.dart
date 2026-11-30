import 'dart:async';

import 'package:flutter/material.dart';

enum TopToastStyle {
  success,
  info,
  error,
}

/// Reusable top-of-screen toast rendered in the root [Overlay],
/// appearing below the status bar / safe area and above modal bottom sheets.
class TopToast {
  TopToast._();

  static OverlayEntry? _currentEntry;

  static void dismiss() {
    final entry = _currentEntry;
    _currentEntry = null;
    if (entry != null && entry.mounted) {
      entry.remove();
    }
  }

  static void show(
    BuildContext context,
    String message, {
    TopToastStyle style = TopToastStyle.info,
    Duration duration = const Duration(seconds: 3),
  }) {
    dismiss();
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (overlayCtx) => _TopToastBanner(
        message: message,
        style: style,
        duration: duration,
        onDismiss: () {
          if (_currentEntry == entry) {
            _currentEntry = null;
          }
          if (entry.mounted) {
            entry.remove();
          }
        },
      ),
    );

    _currentEntry = entry;
    overlay.insert(entry);
  }
}

class _TopToastBanner extends StatefulWidget {
  const _TopToastBanner({
    required this.message,
    required this.style,
    required this.duration,
    required this.onDismiss,
  });

  final String message;
  final TopToastStyle style;
  final Duration duration;
  final VoidCallback onDismiss;

  @override
  State<_TopToastBanner> createState() => _TopToastBannerState();
}

class _TopToastBannerState extends State<_TopToastBanner> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.duration, widget.onDismiss);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final (Color bg, Color fg, IconData icon) = switch (widget.style) {
      TopToastStyle.success => (
          isDark ? const Color(0xFF065F46) : const Color(0xFF047857),
          Colors.white,
          Icons.check_circle_outline,
        ),
      TopToastStyle.error => (
          isDark ? const Color(0xFF991B1B) : const Color(0xFFB91C1C),
          Colors.white,
          Icons.error_outline,
        ),
      TopToastStyle.info => (
          isDark ? const Color(0xFF1E293B) : const Color(0xFF0F172A),
          Colors.white,
          Icons.info_outline,
        ),
    };

    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Material(
            color: Colors.transparent,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onDismiss,
              child: Container(
                key: const ValueKey('top_toast_container'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x33000000),
                      blurRadius: 12,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(icon, color: fg, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        widget.message,
                        style: TextStyle(
                          color: fg,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          height: 1.3,
                        ),
                        softWrap: true,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
