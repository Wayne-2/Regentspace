import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import '../service/user_repository.dart';
import 'timeconverter.dart';

DateTime? _toDate(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}

class RecentActivities extends StatelessWidget {
  final int limit;
  const RecentActivities({super.key, this.limit = 5});

  @override
  Widget build(BuildContext context) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return _buildEmpty();

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: UserRepository.instance.watchUser(uid),
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting && !snap.hasData) {
          return _buildLoading();
        }
        if (snap.hasError) {
          debugPrint('[RecentActivities] User stream error: ${snap.error}');
          return _buildEmpty();
        }

        final rawLedger = snap.data?.data()?['ledger'];
        final items = <Map<String, dynamic>>[];
        if (rawLedger is List) {
          for (final entry in rawLedger) {
            if (entry is Map) items.add(entry.cast<String, dynamic>());
          }
        }

        items.sort((a, b) {
          final aDate = _toDate(a['recordedAt'] ?? a['createdAt']);
          final bDate = _toDate(b['recordedAt'] ?? b['createdAt']);
          if (aDate == null && bDate == null) return 0;
          if (aDate == null) return 1;
          if (bDate == null) return -1;
          return bDate.compareTo(aDate);
        });

        final visible = items.take(limit).toList();
        if (visible.isEmpty) return _buildEmpty();

        return ListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: visible.length,
          itemBuilder: (_, index) => _buildActivityTile(visible[index]),
        );
      },
    );
  }

  Widget _buildLoading() {
    return ListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: 3,
      itemBuilder: (_, _) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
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
                  Container(
                    width: 80,
                    height: 12,
                    decoration: BoxDecoration(
                      color: AppColors.primarySoft,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Container(
                    width: 120,
                    height: 10,
                    decoration: BoxDecoration(
                      color: AppColors.primarySoft,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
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
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: const BoxDecoration(
              color: AppColors.primarySoft,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.receipt_long_rounded,
              size: 26,
              color: AppColors.primary,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'No recent activity yet',
            textAlign: TextAlign.center,
            style: AppTextStyles.title(color: AppColors.textPrimary),
          ),
          const SizedBox(height: 4),
          Text(
            'Your transaction history will appear here once you start using your wallet.',
            textAlign: TextAlign.center,
            style: AppTextStyles.caption(color: AppColors.textTertiary),
          ),
        ],
      ),
    );
  }

  Widget _buildActivityTile(Map<String, dynamic> item) {
    final amount = (item['amount'] as num?) ?? 0;
    final type = (item['transactionType'] as String? ?? '').toLowerCase();
    final isCredit = type == 'credit' || type == 'refund';
    final isDebit = type == 'debit';
    final sign = isCredit ? '+' : (isDebit ? '-' : '');
    final amountStr =
        '$sign${NumberFormat.currency(locale: 'en_NG', symbol: '₦', decimalDigits: 2).format(amount)}';
    final title = (item['transactionTypeDisplay'] ??
            item['serviceID'] ??
            item['type'] ??
            'Transaction')
        .toString();
    final date = _toDate(item['recordedAt'] ?? item['createdAt']);
    final timeStr = date != null ? formatTime(date.toIso8601String()) : '';
    final statusLabel =
        isCredit ? 'Credit' : (isDebit ? 'Debit' : 'Successful');
    final statusColor = isCredit
        ? AppColors.success
        : (isDebit ? AppColors.error : AppColors.textTertiary);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: AppColors.primarySoft,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.primaryLight, width: 1),
            ),
            child: Center(
              child: Icon(
                getServiceIcon(title),
                size: 18,
                color: AppColors.primary,
              ),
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
                    Expanded(
                      child: Text(
                        title,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.body(color: AppColors.textPrimary),
                      ),
                    ),
                    Text(
                      amountStr,
                      style: AppTextStyles.titleSmall(
                        color: isCredit
                            ? AppColors.success
                            : AppColors.textPrimary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        statusLabel,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.caption(color: statusColor),
                      ),
                    ),
                    Text(
                      timeStr,
                      style: AppTextStyles.caption(color: AppColors.textHint),
                    ),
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

IconData getServiceIcon(String service) {
  service = service.toLowerCase();
  if (service.contains('airtime')) return Icons.phone_android;
  if (service.contains('data')) return Icons.wifi;
  if (service.contains('tv') || service.contains('cable')) return Icons.tv;
  if (service.contains('electricity') || service.contains('electric')) {
    return Icons.flash_on;
  }
  if (service.contains('bet')) return Icons.sports_soccer;
  if (service.contains('fund') ||
      service.contains('deposit') ||
      service.contains('credit')) {
    return Icons.account_balance_wallet_rounded;
  }
  if (service.contains('withdraw') || service.contains('debit')) {
    return Icons.arrow_upward_rounded;
  }
  if (service.contains('refund')) return Icons.replay_rounded;
  return Icons.receipt_rounded;
}
