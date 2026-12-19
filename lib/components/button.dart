import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'shine_button.dart';

/// Shared primary button (Login / Create account). Visual-only: callers
/// wrap it in a GestureDetector for taps, so the shine overlay is
/// pointer-transparent by design.
class Button extends StatelessWidget {
  const Button({super.key, required this.label, this.icon});
  final String label;
  final IconData? icon;
  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      height: 48,
      decoration: BoxDecoration(
        gradient: AppGradients.primarySoft,
        borderRadius: BorderRadius.circular(12),
        boxShadow: AppShadows.glowPrimary,
      ),
      child: ShineSweep(
        borderRadius: BorderRadius.circular(12),
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, color: Colors.white, size: 18),
                const SizedBox(width: 8),
              ],
              Text(
                label,
                style: const TextStyle(
                  fontFamily: 'DMSans',
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}