import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:intl/intl.dart';

import '../../components/shine_button.dart';
import '../../service/user_repository.dart';
import '../../theme/app_theme.dart';
import 'withdraw_profit_sheet.dart';

String _money(num value) => NumberFormat.currency(
      locale: 'en_NG',
      symbol: '₦',
      decimalDigits: 2,
    ).format(value);

/// Today's interest from the user's ledger (mirrors the Finance summary
/// card logic in finance.dart).
double _todayInterest(dynamic ledger) {
  if (ledger is! List) return 0;
  final now = DateTime.now();
  double sum = 0;
  for (final entry in ledger) {
    if (entry is! Map) continue;
    final display = (entry['transactionTypeDisplay'] ?? '').toString().toLowerCase();
    if (!display.contains('interest')) continue;
    final type = (entry['transactionType'] ?? '').toString().toLowerCase();
    if (type == 'debit') continue;
    final raw = entry['recordedAt'] ?? entry['createdAt'];
    DateTime? date;
    if (raw is Timestamp) date = raw.toDate();
    if (raw is DateTime) date = raw;
    if (date == null) continue;
    if (date.year != now.year || date.month != now.month || date.day != now.day) continue;
    sum += (entry['amount'] as num?)?.toDouble() ?? 0;
  }
  return sum;
}

/// Balance page — available funds, interest snapshot, and the
/// **Withdraw Balance** action (opens the existing Monnify withdraw sheet).
class BalancePage extends StatelessWidget {
  const BalancePage({super.key});

  void _openWithdraw(BuildContext context, double available) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => WithdrawProfitSheet(balance: available),
    );
  }

  @override
  Widget build(BuildContext context) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: Colors.white,
        centerTitle: true,
        title: Text('Balance', style: AppTextStyles.headline(color: AppColors.textPrimary)),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded, size: 18, color: AppColors.textPrimary),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: uid == null
          ? const SizedBox.shrink()
          : StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
              stream: UserRepository.instance.watchUser(uid),
              builder: (context, userSnap) {
                final data = userSnap.data?.data();
                final primary = data?['primaryVirtualAccount'] as Map<String, dynamic>?;
                final acctRef = (primary?['accountReference'] as String?) ?? '';
                final acctNumber = (primary?['accountNumber'] as String?) ?? '';
                final bankName = (primary?['bankName'] as String?) ?? '';
                final last4 = acctNumber.length >= 4 ? acctNumber.substring(acctNumber.length - 4) : acctNumber;

                return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                  stream: acctRef.isEmpty
                      ? null
                      : FirebaseFirestore.instance
                          .collection('monnify_reserved_accounts')
                          .doc(acctRef)
                          .snapshots(),
                  builder: (context, acctSnap) {
                    final acct = acctSnap.data?.data();
                    final received = (acct?['totalReceived'] as num?) ?? (primary?['balance'] as num?) ?? 0;
                    final withdrawn = (acct?['totalWithdrawn'] as num?) ?? 0;
                    final net = received - withdrawn;
                    final available = net < 0 ? 0.0 : net.toDouble();
                    final todayEarnings = _todayInterest(data?['ledger']);
                    final rate = data?['interestRate'];
                    final rateText = rate is num
                        ? '${rate.toStringAsFixed(1)}%'
                        : (rate is String && rate.trim().isNotEmpty ? rate.trim() : '—');

                    return SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                      physics: const BouncingScrollPhysics(),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // ── Hero balance card ──
                          Container(
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              gradient: AppGradients.primary,
                              borderRadius: BorderRadius.circular(24),
                              boxShadow: AppShadows.glowPrimary,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Available Balance',
                                  style: AppTextStyles.caption(color: Colors.white.withValues(alpha: 0.75)),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  _money(available),
                                  style: const TextStyle(
                                    fontFamily: 'DMSans',
                                    fontSize: 34,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: -0.8,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  acctRef.isEmpty
                                      ? 'No virtual account yet'
                                      : '$bankName •••• $last4',
                                  style: AppTextStyles.caption(color: Colors.white.withValues(alpha: 0.8)),
                                ),
                                const SizedBox(height: 16),
                                Container(height: 1, color: Colors.white.withValues(alpha: 0.22)),
                                const SizedBox(height: 14),
                                Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text('Total received', style: AppTextStyles.caption(color: Colors.white.withValues(alpha: 0.7))),
                                          const SizedBox(height: 2),
                                          Text(_money(received), style: AppTextStyles.titleSmall(color: Colors.white)),
                                        ],
                                      ),
                                    ),
                                    Container(width: 1, height: 30, color: Colors.white.withValues(alpha: 0.22)),
                                    const SizedBox(width: 16),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text('Total withdrawn', style: AppTextStyles.caption(color: Colors.white.withValues(alpha: 0.7))),
                                          const SizedBox(height: 2),
                                          Text(_money(withdrawn), style: AppTextStyles.titleSmall(color: Colors.white)),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ).animate().fadeIn(duration: 450.ms).slideY(begin: 0.08, end: 0, curve: Curves.easeOutCubic),

                          const SizedBox(height: 14),

                          // ── Interest snapshot ──
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                            decoration: BoxDecoration(
                              color: AppColors.primarySoft,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(color: AppColors.primaryLight),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    children: [
                                      Text('Interest Rate', style: AppTextStyles.caption(color: AppColors.accent), textAlign: TextAlign.center),
                                      const SizedBox(height: 2),
                                      Text(rateText, style: AppTextStyles.titleSmall(color: AppColors.textPrimary), textAlign: TextAlign.center),
                                    ],
                                  ),
                                ),
                                Container(width: 1, height: 32, color: AppColors.primaryLight),
                                Expanded(
                                  child: Column(
                                    children: [
                                      Text("Today's Earnings", style: AppTextStyles.caption(color: AppColors.accent), textAlign: TextAlign.center),
                                      const SizedBox(height: 2),
                                      Text(_money(todayEarnings), style: AppTextStyles.titleSmall(color: AppColors.textPrimary), textAlign: TextAlign.center),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ).animate(delay: 90.ms).fadeIn(duration: 400.ms).slideY(begin: 0.08, end: 0, curve: Curves.easeOutCubic),

                          const SizedBox(height: 22),

                          // ── Withdraw Balance ──
                          ShineButton(
                            label: 'Withdraw Balance',
                            icon: Icons.arrow_upward_rounded,
                            enabled: available > 0,
                            height: 56,
                            onTap: () => _openWithdraw(context, available),
                          ).animate(delay: 170.ms).fadeIn(duration: 420.ms).slideY(begin: 0.08, end: 0, curve: Curves.easeOutCubic),
                          const SizedBox(height: 10),
                          Text(
                            available > 0
                                ? 'Withdrawals are processed through Monnify to your bank account.'
                                : 'Your balance will be available to withdraw once money is received into your virtual account.',
                            textAlign: TextAlign.center,
                            style: AppTextStyles.caption(),
                          ).animate(delay: 240.ms).fadeIn(duration: 400.ms),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
    );
  }
}
