import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../theme/app_theme.dart';
import '../../service/app_tenant.dart';
import 'timeconverter.dart';

class RecentActivities extends StatelessWidget {
  final int limit;
  const RecentActivities({super.key, this.limit = 5});

  @override
  Widget build(BuildContext context) {
    final tenant = AppTenant.current;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: tenant.plustiveTransactions.orderBy('createdAt', descending: true).limit(limit).snapshots(),
      builder: (context, txSnap) {
        if (txSnap.connectionState == ConnectionState.waiting) {
          return _buildLoading();
        }
        if (txSnap.hasError) {
          debugPrint('[RecentActivities] Transactions stream error: ${txSnap.error}');
          return _buildEmpty();
        }
        final items = txSnap.data?.docs.map((doc) => doc.data()).toList() ?? [];
        if (items.isEmpty) {
          return _buildEmpty();
        }

        // Sort by timestamp descending
        final sortedItems = List.of(items)..sort((a, b) {
          final aTime = a['createdAt'] as Timestamp?;
          final bTime = b['createdAt'] as Timestamp?;
          final aDt = aTime?.toDate() ?? DateTime(2000);
          final bDt = bTime?.toDate() ?? DateTime(2000);
          return bDt.compareTo(aDt);
        });

        return ListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: sortedItems.length,
          itemBuilder: (_, index) {
            final item = sortedItems[index];
            return _buildActivityTile(item);
          },
        );
      },
    );
  }

  Widget _buildLoading() {
    return ListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: 3,
      itemBuilder: (_, __) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFE8E8EA)),
        ),
        child: Row(
          children: [
            Container(
              width: 38, height: 38,
              decoration: BoxDecoration(
                color: AppColors.primarySoft,
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(width: 80, height: 12, decoration: BoxDecoration(color: AppColors.primarySoft, borderRadius: BorderRadius.circular(4))),
                  const SizedBox(height: 4),
                  Container(width: 120, height: 10, decoration: BoxDecoration(color: AppColors.primarySoft, borderRadius: BorderRadius.circular(4))),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmpty() {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Center(
        child: Column(
          children: [
            Icon(Icons.receipt_long_rounded, size: 36, color: AppColors.textHint),
            const SizedBox(height: 8),
            Text('No recent activity yet', style: AppTextStyles.body(color: AppColors.textTertiary)),
          ],
        ),
      ),
    );
  }

  Widget _buildActivityTile(Map<String, dynamic> item) {
    final amount = item['amount'] ?? 0;
    final amountStr = NumberFormat.currency(locale: 'en_NG', symbol: '₦', decimalDigits: 2).format(amount);
    final timestamp = item['createdAt'] as Timestamp?;
    final timeStr = timestamp != null ? formatTime(timestamp.toDate().toIso8601String()) : '';

    final serviceUsed = item['serviceID'] ?? item['type'] ?? 'Service';

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE8E8EA)),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: const Color(0xFFFDF4FF),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFEAC5F7), width: 1),
            ),
            child: Center(
              child: Icon(getServiceIcon(serviceUsed), size: 18, color: AppColors.primary),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(child: Text(item['username'] ?? 'User', overflow: TextOverflow.ellipsis, style: AppTextStyles.body(color: AppColors.textPrimary))),
                    Text(amountStr, style: AppTextStyles.titleSmall(color: AppColors.textPrimary)),
                  ],
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(child: Text(serviceUsed, overflow: TextOverflow.ellipsis, style: AppTextStyles.caption(color: AppColors.textTertiary))),
                    Text(timeStr, style: AppTextStyles.caption(color: AppColors.textHint)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ActivityItem {
  final String username;
  final String serviceUsed;
  final num amount;
  final Timestamp? timestamp;
  final String appId;

  _ActivityItem({
    required this.username,
    required this.serviceUsed,
    required this.amount,
    this.timestamp,
    required this.appId,
  });
}

IconData getServiceIcon(String service) {
  service = service.toLowerCase();
  if (service.contains("airtime")) return Icons.phone_android;
  if (service.contains("data")) return Icons.wifi;
  if (service.contains("tv") || service.contains("cable")) return Icons.tv;
  if (service.contains("electricity") || service.contains("electric")) return Icons.flash_on;
  if (service.contains("bet")) return Icons.sports_soccer;
  return Icons.receipt_rounded;
}
