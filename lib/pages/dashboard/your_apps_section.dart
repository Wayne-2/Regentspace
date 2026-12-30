import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:intl/intl.dart';

import '../../service/build_tracker.dart';
import '../../theme/app_theme.dart';
import '../../components/generated_app_icon.dart';
import '../../components/install_app_sheet.dart';

/// "Your Apps" banner — replaces the old build-result banner at the same
/// size/position, with the generated app's identity and the full build
/// status details merged in:
///
/// - Latest build drives the banner: app icon/name, status pill, elapsed
///   timer while building, sanitized error detail on failure.
/// - Actions: Cancel (building), dismiss (terminal states); the pulsing
///   Ready pill is the install tap target (opens the install sheet).
/// - Tapping the banner opens the app preview/install page; when there
///   are older builds, their icons appear as a small tappable stack in
///   the meta row (each opens its own preview).
class YourAppsSection extends StatefulWidget {
  const YourAppsSection({super.key});

  @override
  State<YourAppsSection> createState() => _YourAppsSectionState();
}

class _YourAppsSectionState extends State<YourAppsSection> {
  Timer? _elapsedTimer;
  Duration _elapsed = Duration.zero;

  @override
  void initState() {
    super.initState();
    _startElapsedTimer();
  }

  @override
  void dispose() {
    _elapsedTimer?.cancel();
    super.dispose();
  }

  void _startElapsedTimer() {
    _elapsedTimer?.cancel();
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) {
        _elapsedTimer?.cancel();
        return;
      }
      final builds = BuildTracker.instance.builds.value;
      final active = builds.where((b) => b.status == 'building' || b.status == 'preparing');
      if (active.isEmpty) {
        _elapsedTimer?.cancel();
        return;
      }
      setState(() {
        _elapsed += const Duration(seconds: 1);
      });
    });
  }

  String _fmtElapsed(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    if (m == 0) return '${s}s';
    return '${m}m ${s}s';
  }

  String _sanitizeError(String error) {
    return error
        .replaceAll(RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]'), '')
        .replaceAll(RegExp(r'Woah!.*?root\.\s*'), '')
        .replaceAll(RegExp(r'/\s*'), '')
        .replaceAll(RegExp(r'📎\s*'), '')
        .trim();
  }

  void _showCancelDialog(BuildContext context, BuildInfo build) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        backgroundColor: Colors.white,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24),
        title: Text('Cancel Build?', textAlign: TextAlign.center, style: AppTextStyles.title(color: AppColors.textPrimary)),
        content: Text(
          'Are you sure you want to cancel building "${build.appName}"? This cannot be undone.',
          textAlign: TextAlign.center,
          style: AppTextStyles.body(color: AppColors.textSecondary),
        ),
        actions: [
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Divider(height: 0.5, thickness: 0.5, color: AppColors.border),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: const RoundedRectangleBorder(),
                  minimumSize: const Size(double.infinity, 48),
                ),
                child: Text('No, keep', style: AppTextStyles.body(color: AppColors.textSecondary)),
              ),
              const Divider(height: 0.5, thickness: 0.5, color: AppColors.border),
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  BuildTracker.instance.cancelBuild(build.buildId);
                },
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: const RoundedRectangleBorder(),
                  minimumSize: const Size(double.infinity, 48),
                ),
                child: Text('Yes, cancel', style: AppTextStyles.body(color: AppColors.error).copyWith(fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<BuildInfo>>(
      valueListenable: BuildTracker.instance.builds,
      builder: (context, builds, _) {
        if (builds.isEmpty) return const SizedBox.shrink();

        final latest = builds.first;
        final isBuilding = latest.status == 'building' || latest.status == 'preparing';
        final isCompleted = latest.status == 'completed';
        final isFailed = latest.status == 'failed';
        final isCancelled = latest.status == 'cancelled';
        final others = builds.length > 1 ? builds.sublist(1) : const <BuildInfo>[];

        // Restart timer when build starts (same behaviour as old banner).
        if (isBuilding && (_elapsedTimer == null || !_elapsedTimer!.isActive)) {
          _elapsed = DateTime.now().difference(latest.createdAt);
          _startElapsedTimer();
        }

        final bgColor = isCompleted
            ? const Color(0xFFE8F5E9)
            : isFailed || isCancelled
                ? const Color(0xFFFFEBEE)
                : const Color(0xFFF3E5F5);
        final borderColor = isCompleted
            ? const Color(0xFF00875A)
            : isFailed || isCancelled
                ? const Color(0xFFC62828)
                : const Color(0xFF740690);

        final statusIcon = isCancelled
            ? Icons.cancel_rounded
            : isFailed
                ? Icons.error_rounded
                : Icons.build_rounded;

        final String subtitle;
        if (isBuilding) {
          subtitle = 'Elapsed: ${_fmtElapsed(_elapsed)} — Please keep the app open';
        } else if (isCompleted) {
          subtitle = '${latest.appName} is ready to download';
        } else if (isFailed) {
          subtitle = _sanitizeError(latest.error ?? 'An error occurred during build');
        } else if (isCancelled) {
          subtitle = 'The build was cancelled. You can restart from the canva.';
        } else {
          subtitle = 'Processing...';
        }

        final sizeText = latest.apkSize != null
            ? '${(latest.apkSize! / 1024 / 1024).toStringAsFixed(1)} MB'
            : '';
        final dateText = DateFormat('d MMM yyyy').format(latest.createdAt);
        final metaText = [if (sizeText.isNotEmpty) sizeText, dateText].join(' • ');

        return GestureDetector(
          // Completed apps: tap straight into the install sheet (no
          // preview page). Building/failed states keep banner actions only.
          onTap: isCompleted ? () => showInstallAppSheet(context, latest) : null,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: borderColor.withValues(alpha: 0.3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    // App icon (completed) / status box (building, failed)
                    if (isBuilding)
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: borderColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Center(
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: borderColor,
                            ),
                          ),
                        ),
                      )
                    else if (isCompleted)
                      GeneratedAppIcon(
                        buildInfo: latest,
                        size: 44,
                        heroTag: 'gen-app-icon-${latest.buildId}',
                      )
                    else
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: borderColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(statusIcon, size: 20, color: borderColor),
                      ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  latest.appName,
                                  style: TextStyle(
                                    fontFamily: 'DMSans',
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: borderColor,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 8),
                              _MiniStatusPill(
                                status: latest.status,
                                onTap: isCompleted
                                    ? () => showInstallAppSheet(context, latest)
                                    : null,
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            style: TextStyle(fontFamily: 'DMSans', fontSize: 11, color: Colors.black.withValues(alpha: 0.55)),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  metaText,
                                  style: TextStyle(fontFamily: 'DMSans', fontSize: 10, color: Colors.black.withValues(alpha: 0.4)),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (others.isNotEmpty) ...[
                                const SizedBox(width: 8),
                                // Older apps: small tappable icon stack.
                                SizedBox(
                                  height: 20,
                                  width: 20.0 + 14.0 * (others.take(3).length - 1),
                                  child: Stack(
                                    children: [
                                      for (var i = 0; i < others.take(3).length; i++)
                                        Positioned(
                                          left: i * 14.0,
                                          child: GestureDetector(
                                            onTap: others[i].status == 'completed'
                                                ? () => showInstallAppSheet(context, others[i])
                                                : null,
                                            child: Container(
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                border: Border.all(color: Colors.white, width: 1.5),
                                              ),
                                              child: GeneratedAppIcon(buildInfo: others[i], size: 20),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (isBuilding) ...[
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: () => _showCancelDialog(context, latest),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: const Color(0xFFC62828).withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: const Color(0xFFC62828).withValues(alpha: 0.3)),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.stop_rounded, size: 14, color: Color(0xFFC62828)),
                              SizedBox(width: 4),
                              Text('Cancel', style: TextStyle(fontFamily: 'DMSans', fontSize: 11, fontWeight: FontWeight.w600, color: Color(0xFFC62828))),
                            ],
                          ),
                        ),
                      ),
                    ],
                    // (No separate Download button — the pulsing Ready pill
                    // in the title row is the install tap target, and the
                    // install sheet it opens carries the download options.)
                    if (isCompleted || isFailed || isCancelled) ...[
                      const SizedBox(width: 4),
                      GestureDetector(
                        onTap: () => BuildTracker.instance.dismissBuild(0),
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.05),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(Icons.close_rounded, size: 16, color: Colors.black.withValues(alpha: 0.4)),
                        ),
                      ),
                    ],
                  ],
                ),
                // Show error details for failed builds (same as old banner)
                if (isFailed && latest.error != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFC62828).withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _sanitizeError(latest.error!),
                      style: const TextStyle(fontFamily: 'DMSans', fontSize: 10, color: Color(0xFFC62828), height: 1.4),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _MiniStatusPill extends StatelessWidget {
  final String status;

  /// When set (completed builds), the pill becomes the banner's
  /// download/install affordance — tapping it opens the install sheet,
  /// replacing the old separate Download button.
  final VoidCallback? onTap;

  const _MiniStatusPill({required this.status, this.onTap});

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (status) {
      'completed' => ('Ready', const Color(0xFF0D9229)),
      'failed' => ('Failed', AppColors.error),
      'cancelled' => ('Cancelled', const Color(0xFF757575)),
      _ => ('Building', AppColors.primary),
    };
    final tappable = onTap != null;
    Widget pill = Container(
      padding: EdgeInsets.symmetric(horizontal: tappable ? 10 : 8, vertical: tappable ? 6 : 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: tappable ? 0.16 : 0.12),
        borderRadius: BorderRadius.circular(99),
        border: tappable ? Border.all(color: color.withValues(alpha: 0.35)) : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(fontFamily: 'DMSans', fontSize: 10, fontWeight: FontWeight.w700, color: color),
          ),
          if (tappable) ...[
            const SizedBox(width: 4),
            Icon(Icons.download_rounded, size: 12, color: color),
          ],
        ],
      ),
    );
    if (status == 'completed') {
      // Gentle pulse on ready apps — subtle, premium, not noisy.
      pill = pill
          .animate(onPlay: (controller) => controller.repeat(reverse: true))
          .scaleXY(begin: 1, end: 1.07, duration: 1100.ms, curve: Curves.easeInOut);
    }
    if (!tappable) return pill;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: pill,
    );
  }
}
