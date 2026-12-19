import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../theme/app_theme.dart';

/// Premium RegentSpace logo (see `assets/logo_premium.svg`): plum-gradient
/// tile, geometric R, gold orbit ring + sparkle.
///
/// [animate] plays a one-shot fade + spring-scale entrance. [float] adds a
/// gentle continuous bob (splash screens).
class AppLogo extends StatelessWidget {
  final double size;
  final bool animate;
  final bool float;

  const AppLogo({super.key, this.size = 120, this.animate = true, this.float = false});

  @override
  Widget build(BuildContext context) {
    Widget logo = Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.29),
        boxShadow: AppShadows.floating,
      ),
      child: SvgPicture.asset(
        'assets/logo_premium.svg',
        width: size,
        height: size,
      ),
    );
    if (animate) {
      logo = logo
          .animate()
          .fadeIn(duration: 550.ms)
          .scaleXY(begin: 0.86, end: 1, curve: Curves.easeOutBack, duration: 650.ms);
    }
    if (float) {
      logo = logo
          .animate(onPlay: (controller) => controller.repeat(reverse: true))
          .moveY(begin: 0, end: -7, duration: 1900.ms, curve: Curves.easeInOut);
    }
    return logo;
  }
}
