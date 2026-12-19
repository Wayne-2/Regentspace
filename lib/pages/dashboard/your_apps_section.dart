import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:intl/intl.dart';
import 'package:shimmer/shimmer.dart';

import '../../service/build_tracker.dart';
import '../../theme/app_theme.dart';
import 'generated_app_preview.dart';

/// "Your Apps" — every build submitted from the Canva, newest first
/// (ready apps first). Tap a card to open its live preview + install page.
class YourAppsSection extends StatelessWidget {
  const YourAppsSection({super.key});

  static int _rank(BuildInfo b) => switch (b.status) {
        'completed' => 0,
        'building' || 'preparing' => 1,
        'failed' => 2,
        _ => 3,
      };

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<BuildInfo>>(
      valueListenable: BuildTracker.instance.builds,
      builder: (context, builds, _) {
        if (builds.isEmpty) return const SizedBox.shrink();

        final sorted = [...builds]..sort((a, b) {
            final byRank = _rank(a).compareTo(_rank(b));
            if (byRank != 0) return byRank;
            return b.createdAt.compareTo(a.createdAt);
          });
        final readyCount = builds.where((b) => b.status == 'completed').length;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('Your Apps', style: AppTextStyles.title()),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    gradient: AppGradients.primarySoft,
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    '$readyCount ready',
                    style: const TextStyle(
                      fontFamily: 'DMSans',
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ),
                const Spacer(),
                Text(
                  'Tap to preview & install',
                  style: AppTextStyles.caption(),
                ),
              ],
            ).animate().fadeIn(duration: 350.ms).slideX(begin: -0.06, end: 0),
            const SizedBox(height: 12),
            SizedBox(
              height: 176,
              child: ListView.separated(
                // (bottom spacing lives on the section so it appears
                // exactly when the section itself is visible)
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                itemCount: sorted.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (context, index) {
                  final build = sorted[index];
                  return _AppCard(buildInfo: build, index: index);
                },
              ),
            ),
            const SizedBox(height: 16),
          ],
        );
      },
    );
  }
}

class _AppCard extends StatelessWidget {
  final BuildInfo buildInfo;
  final int index;
  const _AppCard({required this.buildInfo, required this.index});

  bool get _isBuilding => buildInfo.status == 'building' || buildInfo.status == 'preparing';
  bool get _isCompleted => buildInfo.status == 'completed';
  bool get _isFailed => buildInfo.status == 'failed';

  @override
  Widget build(BuildContext context) {
    final sizeText = buildInfo.apkSize != null
        ? '${(buildInfo.apkSize! / 1024 / 1024).toStringAsFixed(1)} MB'
        : 'APK';
    final dateText = DateFormat('d MMM').format(buildInfo.createdAt);

    return GestureDetector(
      onTap: () => Navigator.of(context).push(generatedAppPreviewRoute(buildInfo)),
      child: Container(
        width: 156,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: _isCompleted
                ? const Color(0xFF0D9229).withValues(alpha: 0.25)
                : AppColors.border,
          ),
          boxShadow: AppShadows.card,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_isBuilding)
                  Shimmer.fromColors(
                    baseColor: AppColors.primarySoft.withValues(alpha: 0.25),
                    highlightColor: Colors.white,
                    child: GeneratedAppIcon(buildInfo: buildInfo, size: 52),
                  )
                else
                  GeneratedAppIcon(
                    buildInfo: buildInfo,
                    size: 52,
                    heroTag: 'gen-app-icon-${buildInfo.buildId}',
                  ),
                const Spacer(),
                _MiniStatusPill(status: buildInfo.status),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              buildInfo.appName,
              style: AppTextStyles.titleSmall(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 2),
            Text(
              '$sizeText · $dateText',
              style: AppTextStyles.caption(),
            ),
            const Spacer(),
            if (_isBuilding)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: const LinearProgressIndicator(
                      minHeight: 4,
                      color: AppColors.primary,
                      backgroundColor: AppColors.primarySoft,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text('Building…', style: AppTextStyles.captionStrong()),
                ],
              )
            else if (_isFailed)
              Text(
                'Tap to view details',
                style: AppTextStyles.caption(color: AppColors.error),
              )
            else
              Row(
                children: [
                  const Icon(Icons.visibility_rounded, size: 13, color: AppColors.primary),
                  const SizedBox(width: 4),
                  Text(
                    _isCompleted ? 'Preview & install' : 'View details',
                    style: AppTextStyles.labelSmall(color: AppColors.primary),
                  ),
                  const Spacer(),
                  const Icon(Icons.arrow_forward_rounded, size: 14, color: AppColors.primary),
                ],
              ),
          ],
        ),
      ),
    ).animate(delay: Duration(milliseconds: index * 90))
        .fadeIn(duration: 380.ms)
        .slideY(begin: 0.18, end: 0, curve: Curves.easeOutCubic);
  }
}

class _MiniStatusPill extends StatelessWidget {
  final String status;
  const _MiniStatusPill({required this.status});

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (status) {
      'completed' => ('Ready', const Color(0xFF0D9229)),
      'failed' => ('Failed', AppColors.error),
      'cancelled' => ('Cancelled', const Color(0xFF757575)),
      _ => ('Building', AppColors.primary),
    };
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(99),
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
        ],
      ),
    );
    if (status != 'completed') return pill;
    // Gentle pulse on ready apps — subtle, premium, not noisy.
    return pill
        .animate(onPlay: (controller) => controller.repeat(reverse: true))
        .scaleXY(begin: 1, end: 1.07, duration: 1100.ms, curve: Curves.easeInOut);
  }
}
