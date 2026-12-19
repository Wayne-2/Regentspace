import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Fancy reflection overlay for buttons/cards: a glossy top highlight plus
/// a soft diagonal light band that periodically sweeps across (like a
/// polished-metal/specular shine — shimmer, but directional and physical).
///
/// The sweep runs once per [period] (default 2.8s, sweeping during the
/// first ~38% of the cycle, then resting). The overlay is
/// `IgnorePointer`, so it never interferes with taps/ripples beneath it.
class ShineSweep extends StatefulWidget {
  final Widget child;
  final BorderRadius borderRadius;

  /// When false, only the static top gloss is shown (no sweeping band) —
  /// use for disabled buttons.
  final bool enabled;

  final Duration period;

  /// Peak opacity of the sweeping band (0–1).
  final double intensity;

  const ShineSweep({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
    this.enabled = true,
    this.period = const Duration(milliseconds: 2800),
    this.intensity = 0.38,
  });

  @override
  State<ShineSweep> createState() => _ShineSweepState();
}

class _ShineSweepState extends State<ShineSweep> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.period)..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final bandWidth = math.max(36.0, width * 0.42);
        return ClipRRect(
          borderRadius: widget.borderRadius,
          child: Stack(
            children: [
              widget.child,
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _controller,
                    builder: (context, _) {
                      final t = widget.enabled
                          ? const Interval(0.0, 0.38, curve: Curves.easeInOut)
                              .transform(_controller.value)
                          : 0.0;
                      final x = (width + bandWidth) * t - bandWidth;
                      return Stack(
                        children: [
                          // Static top gloss — light catching the top edge.
                          Positioned(
                            left: 0,
                            right: 0,
                            top: 0,
                            height: height * 0.55,
                            child: Container(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Colors.white.withValues(alpha: 0.20),
                                    Colors.white.withValues(alpha: 0.0),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          // Interior hairline highlight along the top edge.
                          Positioned(
                            left: 0,
                            right: 0,
                            top: 0,
                            height: 1,
                            child: Container(color: Colors.white.withValues(alpha: 0.35)),
                          ),
                          // Sweeping diagonal specular band.
                          if (widget.enabled)
                            Positioned(
                              left: x,
                              top: -height * 0.35,
                              width: bandWidth,
                              height: height * 1.7,
                              child: Transform.rotate(
                                angle: -0.38,
                                child: Container(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.centerLeft,
                                      end: Alignment.centerRight,
                                      colors: [
                                        Colors.white.withValues(alpha: 0.0),
                                        Colors.white.withValues(alpha: widget.intensity * 0.55),
                                        Colors.white.withValues(alpha: widget.intensity),
                                        Colors.white.withValues(alpha: widget.intensity * 0.55),
                                        Colors.white.withValues(alpha: 0.0),
                                      ],
                                      stops: const [0.0, 0.32, 0.5, 0.68, 1.0],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Premium gradient CTA button with a periodic shine sweep, top gloss,
/// press-down scale feedback, and an optional loading spinner.
class ShineButton extends StatefulWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool enabled;
  final bool loading;
  final double height;
  final Gradient gradient;
  final BorderRadius borderRadius;
  final List<BoxShadow>? boxShadow;

  const ShineButton({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
    this.enabled = true,
    this.loading = false,
    this.height = 52,
    this.gradient = AppGradients.primarySoft,
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
    this.boxShadow,
  });

  @override
  State<ShineButton> createState() => _ShineButtonState();
}

class _ShineButtonState extends State<ShineButton> {
  bool _pressed = false;

  bool get _active => widget.enabled && !widget.loading;

  void _setPressed(bool value) {
    if (!_active) value = false;
    if (mounted && value != _pressed) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final interactive = _active;
    return Listener(
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: _pressed ? 0.97 : 1.0,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOutCubic,
        child: Opacity(
          opacity: widget.enabled ? 1.0 : 0.55,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: interactive ? widget.onTap : null,
              borderRadius: widget.borderRadius,
              child: Container(
                height: widget.height,
                width: double.infinity,
                decoration: BoxDecoration(
                  gradient: widget.gradient,
                  borderRadius: widget.borderRadius,
                  boxShadow: widget.boxShadow ?? (interactive ? AppShadows.glowPrimary : null),
                ),
                child: ShineSweep(
                  borderRadius: widget.borderRadius,
                  enabled: interactive,
                  child: Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.loading)
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        else if (widget.icon != null)
                          Icon(widget.icon, color: Colors.white, size: 19),
                        if (widget.loading || widget.icon != null) const SizedBox(width: 8),
                        Text(widget.label, style: AppTextStyles.button(color: Colors.white)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
