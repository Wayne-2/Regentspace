import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../components/timeconverter.dart';
import '../../service/user_repository.dart';
import '../../theme/app_theme.dart';

class _InterestEntry {
  final String title;
  final double amount;
  final DateTime? date;
  final String category;

  const _InterestEntry({
    required this.title,
    required this.amount,
    this.date,
    required this.category,
  });
}

DateTime? _toDate(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}

String _money(num value) => NumberFormat.currency(
      locale: 'en_NG',
      symbol: '₦',
      decimalDigits: 2,
    ).format(value);

String _categoryFor(String text) {
  final value = text.toLowerCase();
  if (value.contains('airtime')) return 'Airtime Purchases';
  if (value.contains('data')) return 'Data Purchases';
  if (value.contains('cable') || value.contains('tv') || value.contains('dstv') || value.contains('gotv')) {
    return 'Cable TV Payments';
  }
  if (value.contains('electric') || value.contains('disco') || value.contains('meter')) {
    return 'Electricity Bills';
  }
  return 'Other Interest';
}

class MonitorInterestPage extends StatefulWidget {
  const MonitorInterestPage({super.key});

  @override
  State<MonitorInterestPage> createState() => _MonitorInterestPageState();
}

class _MonitorInterestPageState extends State<MonitorInterestPage> {
  String _selectedPeriod = 'This Month';
  int _retryCount = 0;

  final List<String> _periods = ['Today', 'This Week', 'This Month', 'This Year'];

  bool _inSelectedPeriod(DateTime? date, DateTime now) {
    if (date == null) return false;
    if (date.isAfter(now.add(const Duration(minutes: 1)))) return false;
    switch (_selectedPeriod) {
      case 'Today':
        return date.year == now.year && date.month == now.month && date.day == now.day;
      case 'This Week':
        final startOfWeek = DateTime(now.year, now.month, now.day).subtract(Duration(days: now.weekday - 1));
        return !date.isBefore(startOfWeek) && !date.isAfter(now);
      case 'This Year':
        return date.year == now.year;
      case 'This Month':
      default:
        return date.year == now.year && date.month == now.month;
    }
  }

  List<_InterestEntry> _interestEntries(dynamic ledger, DateTime now) {
    if (ledger is! List) return [];
    final entries = <_InterestEntry>[];
    for (final raw in ledger) {
      if (raw is! Map) continue;
      final display = (raw['transactionTypeDisplay'] ?? '').toString();
      final type = (raw['transactionType'] ?? '').toString().toLowerCase();
      if (type == 'debit' || !display.toLowerCase().contains('interest')) continue;
      final date = _toDate(raw['recordedAt'] ?? raw['createdAt']);
      if (!_inSelectedPeriod(date, now)) continue;
      entries.add(
        _InterestEntry(
          title: display.trim().isEmpty ? 'Interest credited' : display.trim(),
          amount: (raw['amount'] as num?)?.toDouble() ?? 0,
          date: date,
          category: _categoryFor(display),
        ),
      );
    }
    entries.sort((a, b) {
      final aDate = a.date;
      final bDate = b.date;
      if (aDate == null && bDate == null) return 0;
      if (aDate == null) return 1;
      if (bDate == null) return -1;
      return bDate.compareTo(aDate);
    });
    return entries;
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
        title: Text("Monitor Interest", style: AppTextStyles.headline(color: AppColors.textPrimary)),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded, size: 18, color: AppColors.textPrimary),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Period selector ──
            Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: AppColors.primarySoft,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: _periods.map((period) {
                  final isSelected = _selectedPeriod == period;
                  return Expanded(
                    child: GestureDetector(
                      onTap: () => setState(() => _selectedPeriod = period),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        decoration: BoxDecoration(
                          color: isSelected ? Colors.white : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                          boxShadow: isSelected
                              ? [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 4, offset: const Offset(0, 2))]
                              : null,
                        ),
                        child: Center(
                          child: Text(
                            period,
                            style: AppTextStyles.caption(
                              color: isSelected ? AppColors.primary : AppColors.textTertiary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 20),
            if (uid == null)
              _buildPlaceholder(
                Icons.lock_outline_rounded,
                'Sign in required',
                'Sign in to view your interest earnings.',
              )
            else
              StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                key: ValueKey(_retryCount),
                stream: UserRepository.instance.watchUser(uid),
                builder: (context, snap) {
                  if (snap.connectionState == ConnectionState.waiting && !snap.hasData) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: Center(child: CircularProgressIndicator(color: AppColors.primary)),
                    );
                  }
                  if (snap.hasError) {
                    return _buildPlaceholder(
                      Icons.cloud_off_rounded,
                      "Couldn't load interest",
                      'Check your connection and try again.',
                      actionLabel: 'Retry',
                      onAction: () => setState(() => _retryCount++),
                    );
                  }

                  final data = snap.data?.data();
                  final now = DateTime.now();
                  final entries = _interestEntries(data?['ledger'], now);
                  final total = entries.fold<double>(0, (runningTotal, entry) => runningTotal + entry.amount);
                  final average = entries.isEmpty ? 0.0 : total / entries.length;
                  final rate = data?['interestRate'];
                  final rateText = rate is num
                      ? '${rate.toStringAsFixed(1)}%'
                      : (rate is String && rate.trim().isNotEmpty ? rate.trim() : '—');

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // ── Interest summary card ──
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: AppColors.primarySoft,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: AppColors.primaryLight, width: 1),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text("Interest Earnings", style: AppTextStyles.titleSmall(color: AppColors.primaryDark)),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(child: _buildSummaryItem("Total Earned", _money(total))),
                                Container(width: 1, height: 40, color: AppColors.primaryLight),
                                Expanded(child: _buildSummaryItem("Interest Rate", rateText)),
                              ],
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(child: _buildSummaryItem("Transactions", '${entries.length}')),
                                Container(width: 1, height: 40, color: AppColors.primaryLight),
                                Expanded(child: _buildSummaryItem("Avg. per Transaction", _money(average))),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 24),

                      // ── Interest breakdown ──
                      Text("Interest Breakdown", style: AppTextStyles.title(color: AppColors.textPrimary)),
                      const SizedBox(height: 12),
                      ...[
                        ('Airtime Purchases', Icons.phone_android, const Color(0xFF4CAF50)),
                        ('Data Purchases', Icons.wifi, const Color(0xFF2196F3)),
                        ('Cable TV Payments', Icons.tv, const Color(0xFFFF9800)),
                        ('Electricity Bills', Icons.flash_on, const Color(0xFF9C27B0)),
                        ('Other Interest', Icons.savings_rounded, AppColors.primary),
                      ].map((item) {
                        final categoryEntries = entries.where((entry) => entry.category == item.$1).toList();
                        final categoryTotal = categoryEntries.fold<double>(0, (runningTotal, entry) => runningTotal + entry.amount);
                        return _buildBreakdownItem(
                          item.$1,
                          _money(categoryTotal),
                          categoryEntries.isEmpty
                              ? 'No interest in this period'
                              : '${categoryEntries.length} transaction${categoryEntries.length == 1 ? '' : 's'}',
                          item.$2,
                          item.$3,
                        );
                      }),
                      const SizedBox(height: 24),

                      // ── Recent interest entries ──
                      Text("Recent Interest Entries", style: AppTextStyles.title(color: AppColors.textPrimary)),
                      const SizedBox(height: 12),
                      if (entries.isEmpty)
                        _buildPlaceholder(
                          Icons.savings_outlined,
                          'No interest yet',
                          'Interest credits for $_selectedPeriod will appear here.',
                        )
                      else
                        ...entries.take(5).map(
                              (entry) => _buildInterestEntry(
                                entry.title,
                                _money(entry.amount),
                                entry.date == null ? '' : formatTime(entry.date!.toIso8601String()),
                              ),
                            ),
                    ],
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPlaceholder(IconData icon, String title, String message, {String? actionLabel, VoidCallback? onAction}) {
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
            decoration: const BoxDecoration(color: AppColors.primarySoft, shape: BoxShape.circle),
            child: Icon(icon, size: 26, color: AppColors.primary),
          ),
          const SizedBox(height: 14),
          Text(title, textAlign: TextAlign.center, style: AppTextStyles.title(color: AppColors.textPrimary)),
          const SizedBox(height: 4),
          Text(message, textAlign: TextAlign.center, style: AppTextStyles.caption(color: AppColors.textTertiary)),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: onAction,
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.primary,
                side: const BorderSide(color: AppColors.primaryLight),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              child: Text(actionLabel),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSummaryItem(String label, String value) {
    return Column(
      children: [
        Text(label, style: AppTextStyles.caption(color: AppColors.textTertiary)),
        const SizedBox(height: 4),
        Text(value, style: AppTextStyles.titleSmall(color: AppColors.textPrimary)),
      ],
    );
  }

  Widget _buildBreakdownItem(String title, String amount, String subtitle, IconData icon, Color color) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 20, color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: AppTextStyles.body(color: AppColors.textPrimary)),
                const SizedBox(height: 2),
                Text(subtitle, style: AppTextStyles.caption(color: AppColors.textTertiary)),
              ],
            ),
          ),
          Text(amount, style: AppTextStyles.titleSmall(color: AppColors.textPrimary)),
        ],
      ),
    );
  }

  Widget _buildInterestEntry(String service, String amount, String time) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  service,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.body(color: AppColors.textPrimary),
                ),
                const SizedBox(height: 2),
                Text(time, style: AppTextStyles.caption(color: AppColors.textTertiary)),
              ],
            ),
          ),
          Text('+$amount', style: AppTextStyles.titleSmall(color: const Color(0xFF4CAF50))),
        ],
      ),
    );
  }
}
