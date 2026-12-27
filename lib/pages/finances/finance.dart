import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shimmer/shimmer.dart';
import '../../theme/app_theme.dart';
import '../../components/loadingpopup.dart';
import '../../components/creator_activity_feed.dart';
import '../../service/app_notifications.dart';
import '../../service/monnify_service.dart';
import '../../service/monnify_error.dart';
import '../../components/monnify_error_sheet.dart';
import '../../components/recover_account_dialog.dart';
import '../../service/user_repository.dart';
import 'managerates.dart';
import 'monitor_interest.dart';
import 'all_recent_activity.dart';
import 'withdraw_profit_sheet.dart';
import 'balance_page.dart';

class Finances extends StatefulWidget {
  const Finances({super.key});

  @override
  State<Finances> createState() => _FinancesState();
}

class _FinancesState extends State<Finances> {
  @override
  void initState() {
    super.initState();
    unawaited(MonnifyService.instance.ensureDisplayName().catchError((_) => null));
  }

  String _fmtBalance(num? v) {
    if (v == null) return '₦0.00';
    return NumberFormat.currency(locale: 'en_NG', symbol: '₦', decimalDigits: 2).format(v);
  }

  /// Pull-to-refresh: force server fetches so the streamed balance,
  /// summary, and recent activity reflect the latest webhook totals.
  Future<void> _onRefresh() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final userSnap = await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .get(const GetOptions(source: Source.server));
      final primary = userSnap.data()?['primaryVirtualAccount'] as Map<String, dynamic>?;
      final ref = (primary?['accountReference'] as String?)?.trim();
      if (ref != null && ref.isNotEmpty) {
        await MonnifyService.instance.getReservedAccountBalance(ref);
      }
      await Future.delayed(const Duration(milliseconds: 400));
      if (!mounted) return;
      messenger.showSnackBar(const SnackBar(content: Text('Balance refreshed'), backgroundColor: Color(0xFF740690), duration: Duration(seconds: 1)));
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('Refresh failed: $e'), backgroundColor: Color(0xFF740690)));
    }
  }

  void _openWithdrawSheet(double balance) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => WithdrawProfitSheet(balance: balance),
    );
  }

  final List<Map<String, String>> supportedBanks = const [
    {"name": "Wema Bank", "code": "035"},
    {"name": "Sterling Bank", "code": "232"},
  ];

  void _showBankSelectionSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      backgroundColor: Colors.white,
      builder: (context) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Container(width: 40, height: 4, decoration: BoxDecoration(color: AppColors.border, borderRadius: BorderRadius.circular(10))),
            const SizedBox(height: 20),
            Text("Select Preferred Bank", style: AppTextStyles.title()),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text("Choose a bank for your virtual account", style: AppTextStyles.caption(color: AppColors.textTertiary)),
            ),
            const SizedBox(height: 12),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: supportedBanks.length,
                itemBuilder: (context, index) {
                  final bank = supportedBanks[index];
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      color: AppColors.primarySoft,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.primaryLight),
                    ),
                    child: ListTile(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      leading: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(Icons.account_balance, color: AppColors.primary, size: 20),
                      ),
                      title: Text(bank["name"]!, style: AppTextStyles.body(color: AppColors.textPrimary)),
                      onTap: () {
                        Navigator.pop(context);
                        _confirmCreateAccount(context, bank["name"]!, bank["code"]!);
                      },
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 16),
          ],
        );
      },
    );
  }

  void _confirmCreateAccount(BuildContext context, String bankName, String bankCode) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        backgroundColor: Colors.white,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24),
        title: Text("Create Virtual Account", textAlign: TextAlign.center, style: AppTextStyles.title(color: AppColors.textPrimary)),
        content: Text("Proceed to create a virtual account with $bankName?", textAlign: TextAlign.center, style: AppTextStyles.body(color: AppColors.textSecondary)),
        actions: [
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Divider(height: 0.5, thickness: 0.5, color: AppColors.border),
              TextButton(
                onPressed: () {
                  Navigator.pop(context);
                  _createVirtualAccount(bankCode);
                },
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: const RoundedRectangleBorder(),
                  minimumSize: const Size(double.infinity, 48),
                ),
                child: Text("Continue", style: AppTextStyles.body(color: AppColors.primary).copyWith(fontWeight: FontWeight.w600)),
              ),
              Divider(height: 0.5, thickness: 0.5, color: AppColors.border),
              TextButton(
                onPressed: () => Navigator.pop(context),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: const RoundedRectangleBorder(),
                  minimumSize: const Size(double.infinity, 48),
                ),
                child: Text("Cancel", style: AppTextStyles.body(color: AppColors.primary)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _createVirtualAccount(String bankCode) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    showDialog(context: context, barrierDismissible: false, builder: (_) => const Center(child: Loadingpopup()));
    try {
      final doc = await MonnifyService.instance.createReservedAccount(
        getAllAvailableBanks: false,
        preferredBanks: [bankCode],
      );
      final acct = (doc['primaryAccountNumber'] ?? doc['accounts']?[0]?['accountNumber'] ?? bankCode).toString();
      final bank = (doc['primaryBankName'] ?? bankCode).toString();
      // (Notification is fired centrally by MonnifyService on persist.)
      if (!mounted) return;
      navigator.pop();
      messenger.showSnackBar(
        SnackBar(content: Text('Virtual account created: $bank • $acct'), backgroundColor: AppColors.primary),
      );
    } catch (e) {
      debugPrint('[Monnify] manual create failed:\n${monnifySupportReportFor(e)}');
      if (!mounted) return;
      navigator.pop();
      await AppNotifications.virtualAccountFailed();
      if (!mounted) return;
      // Show the full Monnify error (status, response code/message,
      // endpoint, sanitized request, raw body) with a copy button the
      // user can forward verbatim to the Monnify integration team.
      showMonnifyErrorSheet(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _onRefresh,
          color: AppColors.primary,
          child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Header with user name from Firestore ──
              StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                stream: uid == null ? null : UserRepository.instance.watchUser(uid),
                builder: (context, snap) {
                  final data = snap.data?.data();
                  final username = (data?['username'] ?? data?['displayName'] ?? 'User') as String;
                  final initials = username.length >= 2 ? username.substring(0, 2).toUpperCase() : username.toUpperCase();
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text("Hello Again", style: AppTextStyles.caption(color: AppColors.textTertiary)),
                            const SizedBox(height: 2),
                            Text(username, style: AppTextStyles.headline(color: AppColors.textPrimary)),
                          ],
                        ),
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: const Color(0xFFFDF4FF),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: const Color(0xFFEAC5F7), width: 1),
                          ),
                          child: Center(
                            child: Text(initials, style: AppTextStyles.title(color: AppColors.primary)),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),

              // ── Balance ──
              StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                stream: uid == null ? null : UserRepository.instance.watchUser(uid),
                builder: (context, userSnap) {
                  final userData = userSnap.data?.data();
                  final primary = userData?['primaryVirtualAccount'] as Map<String, dynamic>?;
                  final bankName = (primary?['bankName'] as String?) ?? '';
                  final acctNo = (primary?['accountNumber'] as String?) ?? '';
                  final acctRef = (primary?['accountReference'] as String?) ?? '';
                  final hasAccount = bankName.isNotEmpty && acctNo.isNotEmpty;

                  if (!hasAccount) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text("Total Balance", style: AppTextStyles.caption(color: AppColors.textTertiary)),
                          const SizedBox(height: 4),
                          Text('₦0.00', style: AppTextStyles.display(color: AppColors.primaryDark)),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Shimmer.fromColors(
                                baseColor: AppColors.primary.withValues(alpha: 0.3),
                                highlightColor: AppColors.primary.withValues(alpha: 0.1),
                                child: Container(
                                  width: 8,
                                  height: 8,
                                  decoration: const BoxDecoration(
                                    color: AppColors.primary,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text('Setting up virtual account...', style: AppTextStyles.caption(color: AppColors.textTertiary)),
                            ],
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: () => _showBankSelectionSheet(context),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppColors.primary,
                              side: const BorderSide(color: AppColors.primaryLight),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            ),
                            icon: const Icon(Icons.add_rounded, size: 18),
                            label: const Text('Create virtual account'),
                          ),
                          const SizedBox(height: 8),
                          TextButton(
                            onPressed: () => showRecoverAccountDialog(context),
                            child: const Text('Already created? Recover it'),
                          ),
                        ],
                      ),
                    );
                  }

                  return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                    stream: acctRef.isEmpty
                        ? null
                        : FirebaseFirestore.instance.collection('monnify_reserved_accounts').doc(acctRef).snapshots(),
                    builder: (context, acctSnap) {
                      final acctData = acctSnap.data?.data();
                      final received = (acctData?['totalReceived'] as num?)?.toDouble();
                      final withdrawn = (acctData?['totalWithdrawn'] as num?)?.toDouble() ?? 0;
                      final balance = received != null
                          ? (received - withdrawn < 0 ? 0.0 : received - withdrawn)
                          : (primary?['balance'] as num?) ?? 0;
                      final displayBalance = _fmtBalance(balance);
                      final last4 = acctNo.length >= 4 ? acctNo.substring(acctNo.length - 4) : acctNo;

                      return Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text("Total Balance", style: AppTextStyles.caption(color: AppColors.textTertiary)),
                                  const SizedBox(height: 4),
                                  Text(displayBalance, style: AppTextStyles.display(color: AppColors.primaryDark)),
                                  const SizedBox(height: 2),
                                  Text('$bankName • $last4', style: AppTextStyles.caption(color: AppColors.textTertiary)),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Material(
                              color: Colors.transparent,
                              child: InkWell(
                                onTap: balance > 0 ? () => _openWithdrawSheet(balance.toDouble()) : null,
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                  decoration: BoxDecoration(
                                    color: balance > 0 ? AppColors.primary : AppColors.border,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.arrow_upward_rounded, size: 16, color: balance > 0 ? Colors.white : AppColors.textHint),
                                      const SizedBox(width: 6),
                                      Text(
                                        'Withdraw',
                                        style: AppTextStyles.label(color: balance > 0 ? Colors.white : AppColors.textHint),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  );
                },
              ),

              const SizedBox(height: 8),

              // ── Action buttons ──
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (context) => const ManageRatesPage())),
                          borderRadius: BorderRadius.circular(14),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            decoration: BoxDecoration(
                              color: AppColors.primary,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 38,
                                  height: 38,
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: const Icon(Icons.speed_rounded, size: 19, color: Colors.white),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text('Manage Rates', style: AppTextStyles.label(color: Colors.white)),
                                      const SizedBox(height: 1),
                                      Text('Airtime & data', style: AppTextStyles.caption(color: Colors.white.withValues(alpha: 0.7))),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (context) => const MonitorInterestPage())),
                          borderRadius: BorderRadius.circular(14),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            decoration: BoxDecoration(
                              color: AppColors.primarySoft,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: AppColors.primaryLight, width: 1),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 38,
                                  height: 38,
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: const Icon(Icons.trending_up_rounded, size: 19, color: AppColors.textSecondary),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text('Interests', style: AppTextStyles.label(color: AppColors.textPrimary)),
                                      const SizedBox(height: 1),
                                      Text('Earnings tracker', style: AppTextStyles.caption(color: AppColors.textTertiary)),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 6),

              // ── Finance summary card ──
              _FinanceSummaryCard(uid: uid),

              const SizedBox(height: 16),

              // ── Recent Activity ──
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Recent Activity', style: AppTextStyles.title(color: AppColors.textPrimary)),
                    GestureDetector(
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (context) => const AllRecentActivityPage())),
                      child: Text('See all', style: AppTextStyles.caption(color: AppColors.accent)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: CreatorActivityFeed(limit: 5),
              ),
              const SizedBox(height: 20),
            ],
          ),
        ),
        ),
      ),
    );
  }
}

class _FinanceSummaryCard extends StatelessWidget {
  final String? uid;
  const _FinanceSummaryCard({this.uid});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: uid == null ? null : UserRepository.instance.watchUser(uid!),
        builder: (context, userSnap) {
          final data = userSnap.data?.data();
          final primary = data?['primaryVirtualAccount'] as Map<String, dynamic>?;
          final acctRef = (primary?['accountReference'] as String?) ?? '';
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

              return Container(
                padding: const EdgeInsets.all(14),
                width: double.infinity,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  color: AppColors.primarySoft,
                  border: Border.all(color: AppColors.primaryLight, width: 1),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("Finance Summary", style: AppTextStyles.titleSmall(color: AppColors.primaryDark)),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(child: _tile("Interest Rate", rateText)),
                        Container(width: 1, height: 32, color: AppColors.primaryLight),
                        Expanded(child: _tile("Today's Earnings", _money(todayEarnings))),
                        Container(width: 1, height: 32, color: AppColors.primaryLight),
                        Expanded(
                          child: GestureDetector(
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute(builder: (_) => const BalancePage()),
                            ),
                            child: _tile("Balance", _money(available)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }

  static String _money(num value) => NumberFormat.currency(
        locale: 'en_NG',
        symbol: '₦',
        decimalDigits: 2,
      ).format(value);

  static double _todayInterest(dynamic ledger) {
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

  static Widget _tile(String label, String value) {
    return Column(
      children: [
        Text(label, style: AppTextStyles.caption(color: AppColors.accent), textAlign: TextAlign.center),
        const SizedBox(height: 2),
        Text(value, style: AppTextStyles.titleSmall(color: AppColors.textPrimary), textAlign: TextAlign.center),
      ],
    );
  }
}
