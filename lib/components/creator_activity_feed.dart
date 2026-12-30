import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../pages/dashboard/newusertab.dart';
import '../theme/app_theme.dart';
import 'recent_activities.dart';
import 'timeconverter.dart';

DateTime? _toDate(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}

/// Creator activity feed: transactions made by end users of every
/// generated app owned by the signed-in creator.
///
/// Sources (builder project, per generated app):
///   apps/{appId}/monnify_transactions,
///   datastation_transactions  — Firestore listeners (live)
/// plus the creator's own wallet ledger (regentsspace project users/{uid})
/// as a fallback/overlay, so the feed never goes empty for creators
/// without generated apps yet.
///
/// Each tile is badged with the originating app name and provider.
class CreatorActivityFeed extends StatefulWidget {
  final int limit;
  const CreatorActivityFeed({super.key, this.limit = 5});

  @override
  State<CreatorActivityFeed> createState() => _CreatorActivityFeedState();
}

class _CreatorActivityFeedState extends State<CreatorActivityFeed> {
  final Map<String, Map<String, dynamic>> _byKey = {};
  final Map<String, String> _appNames = {}; // appId -> display name
  final List<StreamSubscription<dynamic>> _subs = [];
  bool _ready = false;
  bool _sawAnySnapshot = false;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  void _upsert(String key, Map<String, dynamic> item) {
    _byKey[key] = item;
    if (mounted) setState(() => _ready = true);
  }

  void _remove(String key) {
    if (_byKey.remove(key) != null && mounted) setState(() {});
  }

  Future<void> _bootstrap() async {
    // 1) Own wallet ledger (main project) — always available.
    _subscribeOwnLedger();

    // 2) Generated-app transactions (builder project).
    FirebaseFirestore? db;
    try {
      db = await BuilderFirestore.instance;
    } catch (e) {
      debugPrint('[CreatorActivity] builder db unavailable: $e');
      if (mounted) setState(() => _ready = true);
      return;
    }
    final uid = _currentUid();
    if (uid == null || uid.isEmpty) {
      if (mounted) setState(() => _ready = true);
      return;
    }

    final appsCol = db.collection('apps').doc('regentspace-builder').collection('apps');
    _subs.add(
      appsCol.where('createdBy', isEqualTo: uid).snapshots().listen(
        (appsSnap) {
          _sawAnySnapshot = true;
          final seenAppIds = <String>{};
          for (final doc in appsSnap.docs) {
            seenAppIds.add(doc.id);
            final data = doc.data();
            final name = (data['appName'] as String?)?.trim();
            _appNames[doc.id] = (name != null && name.isNotEmpty) ? name : doc.id;
            if (!_subscribedApps.contains(doc.id)) {
              _subscribedApps.add(doc.id);
              _subscribeApp(db!, doc.id);
            }
          }
          // Drop subscriptions/feeds for apps no longer owned.
          for (final stale in List<String>.from(_subscribedApps)) {
            if (!seenAppIds.contains(stale)) {
              _subscribedApps.remove(stale);
              _byKey.removeWhere((k, _) => k.startsWith('$stale/'));
              _appNames.remove(stale);
            }
          }
          if (mounted) setState(() {});
        },
        onError: (Object e) {
          debugPrint('[CreatorActivity] apps stream error: $e');
          if (mounted) setState(() => _ready = true);
        },
      ),
    );
  }

  final Set<String> _subscribedApps = {};

  void _subscribeOwnLedger() {
    final uid = _currentUid();
    if (uid == null) return;
    _subs.add(
      FirebaseFirestore.instance.collection('users').doc(uid).snapshots().listen((snap) {
        final ledger = snap.data()?['ledger'];
        final seen = <String>{};
        if (ledger is List) {
          for (var i = 0; i < ledger.length; i++) {
            final entry = ledger[i];
            if (entry is! Map) continue;
            final item = Map<String, dynamic>.from(entry);
            item['provider'] = 'wallet';
            item['appName'] = 'Your wallet';
            final ref = (item['relatedReference'] ?? item['reference'] ?? 'ledger-$i').toString();
            final key = 'wallet/$ref';
            seen.add(key);
            _upsert(key, item);
          }
        }
        _byKey.removeWhere((k, _) => k.startsWith('wallet/') && !seen.contains(k));
        _sawAnySnapshot = true;
        if (mounted) setState(() => _ready = true);
      }, onError: (Object e) {
        debugPrint('[CreatorActivity] own ledger error: $e');
        if (mounted) setState(() => _ready = true);
      }),
    );
  }

  void _subscribeApp(FirebaseFirestore db, String appId) {
    final appDoc = db.collection('apps').doc('regentspace-builder').collection('apps').doc(appId);
    const collections = ['monnify_transactions', 'datastation_transactions'];
    for (final collection in collections) {
      final provider = collection.split('_').first; // monnify | datastation
      _subs.add(
        appDoc.collection(collection).orderBy('createdAt', descending: true).limit(50).snapshots().listen(
          (snap) {
            _sawAnySnapshot = true;
            for (final change in snap.docChanges) {
              final key = '$appId/$collection/${change.doc.id}';
              if (change.type == DocumentChangeType.removed) {
                _remove(key);
              } else {
                final item = Map<String, dynamic>.from(change.doc.data() ?? {});
                item['provider'] = provider;
                item['appName'] = _appNames[appId] ?? appId;
                item['appId'] = appId;
                item['_endUserUid'] = item['uid']?.toString();
                _upsert(key, item);
              }
            }
            if (mounted) setState(() => _ready = true);
          },
          onError: (Object e) {
            debugPrint('[CreatorActivity] $appId/$collection error: $e');
            if (mounted) setState(() => _ready = true);
          },
        ),
      );
    }

    // End-user wallet ledgers (airtime/data/etc. purchases write here).
    _subs.add(
      appDoc.collection('users').snapshots().listen(
        (snap) {
          _sawAnySnapshot = true;
          for (final doc in snap.docs) {
            final ledger = doc.data()['ledger'];
            if (ledger is! List) continue;
            for (var i = 0; i < ledger.length; i++) {
              final entry = ledger[i];
              if (entry is! Map) continue;
              final item = Map<String, dynamic>.from(entry);
              item['provider'] = 'wallet';
              item['appName'] = _appNames[appId] ?? appId;
              item['appId'] = appId;
              item['_endUserUid'] = doc.id;
              final ref = (item['relatedReference'] ?? item['reference'] ?? 'ledger-$i').toString();
              _upsert('$appId/users/${doc.id}/$ref', item);
            }
          }
          if (mounted) setState(() => _ready = true);
        },
        onError: (Object e) {
          debugPrint('[CreatorActivity] $appId/users error: $e');
          if (mounted) setState(() => _ready = true);
        },
      ),
    );
  }

  String? _currentUid() => FirebaseAuth.instance.currentUser?.uid;

  @override
  Widget build(BuildContext context) {
    if (!_ready && !_sawAnySnapshot) return const _LoadingTiles();

    final items = _byKey.values.toList()
      ..sort((a, b) {
        final aDate = _toDate(a['recordedAt'] ?? a['createdAt'] ?? a['paidOn']);
        final bDate = _toDate(b['recordedAt'] ?? b['createdAt'] ?? b['paidOn']);
        if (aDate == null && bDate == null) return 0;
        if (aDate == null) return 1;
        if (bDate == null) return -1;
        return bDate.compareTo(aDate);
      });
    final visible = items.take(widget.limit).toList();

    if (visible.isEmpty) {
      return const RecentActivitiesEmpty();
    }

    return ListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: visible.length,
      itemBuilder: (_, index) => ActivityTile(item: visible[index]),
    );
  }
}

class _LoadingTiles extends StatelessWidget {
  const _LoadingTiles();

  @override
  Widget build(BuildContext context) {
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
        child: const Row(
          children: [
            SizedBox(
              width: 38,
              height: 38,
              child: DecoratedBox(
                decoration: BoxDecoration(color: AppColors.primarySoft, borderRadius: BorderRadius.all(Radius.circular(8))),
              ),
            ),
            SizedBox(width: 10),
            Expanded(child: SizedBox(height: 12, child: DecoratedBox(decoration: BoxDecoration(color: AppColors.primarySoft, borderRadius: BorderRadius.all(Radius.circular(4)))))),
          ],
        ),
      ),
    );
  }
}

/// Public empty state (also used by RecentActivities fallback).
class RecentActivitiesEmpty extends StatelessWidget {
  const RecentActivitiesEmpty({super.key});

  @override
  Widget build(BuildContext context) {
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
            child: const Icon(Icons.receipt_long_rounded, size: 26, color: AppColors.primary),
          ),
          const SizedBox(height: 14),
          Text('No recent activity yet', textAlign: TextAlign.center, style: AppTextStyles.title(color: AppColors.textPrimary)),
          const SizedBox(height: 4),
          Text(
            'Transactions from your generated apps\' users will appear here.',
            textAlign: TextAlign.center,
            style: AppTextStyles.caption(color: AppColors.textTertiary),
          ),
        ],
      ),
    );
  }
}

/// Single activity row shared by the creator feed and the legacy widget.
/// Badges the originating app + provider when present.
class ActivityTile extends StatelessWidget {
  final Map<String, dynamic> item;
  const ActivityTile({super.key, required this.item});

  @override
  Widget build(BuildContext context) {
    final amount = (item['amount'] as num?) ?? (item['amountPaid'] as num?) ?? 0;
    final type = (item['transactionType'] as String? ?? '').toLowerCase();
    final provider = (item['provider'] as String? ?? '').toLowerCase();
    final isCredit = type == 'credit' || type == 'refund' || provider == 'monnify';
    final isDebit = type == 'debit';
    final sign = isCredit ? '+' : (isDebit ? '-' : '');
    final amountStr = '$sign${NumberFormat.currency(locale: 'en_NG', symbol: '₦', decimalDigits: 2).format(amount)}';
    final title = (item['transactionTypeDisplay'] ??
            item['productName'] ??
            item['serviceID'] ??
            item['type'] ??
            'Transaction')
        .toString();
    final date = _toDate(item['recordedAt'] ?? item['createdAt'] ?? item['paidOn']);
    final timeStr = date != null ? formatTime(date.toIso8601String()) : '';
    final statusLabel = isCredit ? 'Credit' : (isDebit ? 'Debit' : 'Successful');
    final statusColor = isCredit ? AppColors.success : (isDebit ? AppColors.error : AppColors.textTertiary);
    final appName = (item['appName'] as String?)?.trim();
    final badge = [
      if (appName != null && appName.isNotEmpty) appName,
      if (provider.isNotEmpty) provider,
    ].join(' • ');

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
            child: Center(child: Icon(getServiceIcon(title), size: 18, color: AppColors.primary)),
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
                      child: Text(title, overflow: TextOverflow.ellipsis, style: AppTextStyles.body(color: AppColors.textPrimary)),
                    ),
                    Text(
                      amountStr,
                      style: AppTextStyles.titleSmall(color: isCredit ? AppColors.success : AppColors.textPrimary),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        badge.isEmpty ? statusLabel : '$statusLabel • $badge',
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.caption(color: statusColor),
                      ),
                    ),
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
