import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../pages/dashboard/newusertab.dart';
import '../theme/app_theme.dart';

DateTime? _toDate(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}

String _formatJoined(dynamic value) {
  final date = _toDate(value);
  if (date == null) return 'Joined date unavailable';
  return 'Joined ${date.day}/${date.month}/${date.year}';
}

String _initials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  if (parts.length == 1) return parts.first[0].toUpperCase();
  return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
}

class NewUsersPage extends StatefulWidget {
  final String? uid;

  /// Pre-select this generated app (e.g. tapped from the dashboard rail).
  final String? initialAppId;

  const NewUsersPage({super.key, this.uid, this.initialAppId});

  @override
  State<NewUsersPage> createState() => _NewUsersPageState();
}

class _NewUsersPageState extends State<NewUsersPage> {
  final _searchController = TextEditingController();
  String _query = '';
  String? _selectedAppId;
  int _retryCount = 0;

  @override
  void initState() {
    super.initState();
    _selectedAppId = widget.initialAppId;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: Colors.white,
        centerTitle: true,
        title: Text(
          'New Users',
          style: AppTextStyles.headline(color: AppColors.textPrimary),
        ),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded, size: 18, color: AppColors.textPrimary),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: FutureBuilder<FirebaseFirestore>(
        key: ValueKey(_retryCount),
        future: BuilderFirestore.instance,
        builder: (context, dbSnap) {
          if (dbSnap.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator(color: AppColors.primary));
          }
          final db = dbSnap.data;
          if (dbSnap.hasError || db == null) {
            return _messageCard(
              icon: Icons.cloud_off_rounded,
              title: "Couldn't load users",
              message: 'Check your connection and try again.',
              actionLabel: 'Retry',
              onAction: () => setState(() => _retryCount++),
            );
          }
          if (widget.uid == null || widget.uid!.isEmpty) {
            return _messageCard(
              icon: Icons.lock_outline_rounded,
              title: 'Sign in required',
              message: 'Sign in to view users for your generated app.',
            );
          }

          final appsQuery = db
              .collection('apps')
              .doc('regentspace-builder')
              .collection('apps')
              .where('createdBy', isEqualTo: widget.uid)
              .snapshots();

          return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: appsQuery,
            builder: (context, appsSnap) {
              if (appsSnap.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator(color: AppColors.primary));
              }
              if (appsSnap.hasError) {
                return _messageCard(
                  icon: Icons.cloud_off_rounded,
                  title: "Couldn't load your apps",
                  message: 'Check your connection and try again.',
                  actionLabel: 'Retry',
                  onAction: () => setState(() => _retryCount++),
                );
              }

              final apps = [...(appsSnap.data?.docs ?? [])]
                ..sort((a, b) {
                  final aDate = _toDate(a.data()['createdAt']);
                  final bDate = _toDate(b.data()['createdAt']);
                  if (aDate == null && bDate == null) return 0;
                  if (aDate == null) return 1;
                  if (bDate == null) return -1;
                  return bDate.compareTo(aDate);
                });

              if (apps.isEmpty) {
                return _messageCard(
                  icon: Icons.apps_rounded,
                  title: 'No generated app yet',
                  message: 'Build an app first. Users who sign up will appear here.',
                );
              }

              final appIds = apps.map((doc) => doc.id).toList();
              final selectedAppId =
                  _selectedAppId != null && appIds.contains(_selectedAppId)
                      ? _selectedAppId!
                      : appIds.first;
              final usersQuery = db
                  .collection('apps')
                  .doc('regentspace-builder')
                  .collection('apps')
                  .doc(selectedAppId)
                  .collection('users')
                  .snapshots();

              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (apps.length > 1) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            decoration: BoxDecoration(
                              color: AppColors.primarySoft,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: AppColors.primaryLight),
                            ),
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                isExpanded: true,
                                value: selectedAppId,
                                items: apps.map((doc) {
                                  final data = doc.data();
                                  final label = (data['appName'] as String?)?.trim();
                                  return DropdownMenuItem<String>(
                                    value: doc.id,
                                    child: Text(
                                      label == null || label.isEmpty ? doc.id : label,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTextStyles.body(color: AppColors.textPrimary),
                                    ),
                                  );
                                }).toList(),
                                onChanged: (value) => setState(() => _selectedAppId = value),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
                        TextField(
                          controller: _searchController,
                          textInputAction: TextInputAction.search,
                          style: AppTextStyles.body(color: AppColors.textPrimary),
                          decoration: InputDecoration(
                            hintText: 'Search name or email',
                            hintStyle: AppTextStyles.body(color: AppColors.textHint),
                            prefixIcon: const Icon(Icons.search_rounded, color: AppColors.textTertiary),
                            suffixIcon: _query.isEmpty
                                ? null
                                : IconButton(
                                    icon: const Icon(Icons.close_rounded, size: 18),
                                    onPressed: () {
                                      _searchController.clear();
                                      setState(() => _query = '');
                                    },
                                  ),
                            filled: true,
                            fillColor: AppColors.primarySoft,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(color: AppColors.primaryLight),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(color: AppColors.primaryLight),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(color: AppColors.primary, width: 1.3),
                            ),
                          ),
                          onChanged: (value) => setState(() => _query = value.trim().toLowerCase()),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: usersQuery,
                      builder: (context, usersSnap) {
                        if (usersSnap.connectionState == ConnectionState.waiting) {
                          return const Center(child: CircularProgressIndicator(color: AppColors.primary));
                        }
                        if (usersSnap.hasError) {
                          return _messageCard(
                            icon: Icons.cloud_off_rounded,
                            title: "Couldn't load users",
                            message: 'Check your connection and try again.',
                            actionLabel: 'Retry',
                            onAction: () => setState(() => _retryCount++),
                          );
                        }

                        final docs = [...(usersSnap.data?.docs ?? [])]
                          ..sort((a, b) {
                            final aDate = _toDate(a.data()['createdAt']);
                            final bDate = _toDate(b.data()['createdAt']);
                            if (aDate == null && bDate == null) return 0;
                            if (aDate == null) return 1;
                            if (bDate == null) return -1;
                            return bDate.compareTo(aDate);
                          });
                        final filtered = _query.isEmpty
                            ? docs
                            : docs.where((doc) {
                                final data = doc.data();
                                final name = ((data['username'] ?? data['displayName'] ?? '') as String).toLowerCase();
                                final email = ((data['email'] ?? '') as String).toLowerCase();
                                return name.contains(_query) || email.contains(_query);
                              }).toList();

                        if (filtered.isEmpty) {
                          return _messageCard(
                            icon: Icons.person_search_rounded,
                            title: _query.isEmpty ? 'No users yet' : 'No matching users',
                            message: _query.isEmpty
                                ? 'Users who sign up to this app will appear here.'
                                : 'Try a different name or email.',
                          );
                        }

                        return ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final doc = filtered[index];
                            final data = doc.data();
                            final email = (data['email'] as String?)?.trim() ?? '';
                            final name = (data['username'] as String?) ??
                                (data['displayName'] as String?) ??
                                (email.contains('@') ? email.split('@').first : 'User');
                            return Container(
                              decoration: BoxDecoration(
                                color: AppColors.primarySoft,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: AppColors.primaryLight),
                              ),
                              child: ListTile(
                                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                                leading: Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(color: AppColors.primaryLight),
                                  ),
                                  child: Center(
                                    child: Text(
                                      _initials(name),
                                      style: AppTextStyles.label(color: AppColors.primary),
                                    ),
                                  ),
                                ),
                                title: Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTextStyles.bodyStrong(color: AppColors.textPrimary),
                                ),
                                subtitle: Text(
                                  [
                                    if (email.isNotEmpty) email,
                                    _formatJoined(data['createdAt']),
                                  ].join(' • '),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTextStyles.caption(color: AppColors.textTertiary),
                                ),
                                trailing: const Icon(Icons.chevron_right_rounded, color: AppColors.textHint),
                                onTap: () => _showUserDetails(context, doc.id, data),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  void _showUserDetails(BuildContext context, String uid, Map<String, dynamic> data) {
    final email = (data['email'] as String?)?.trim() ?? '—';
    final phone = (data['phone'] as String?)?.trim();
    final name = (data['username'] as String?) ??
        (data['displayName'] as String?) ??
        (email.contains('@') ? email.split('@').first : 'User');
    showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(name, style: AppTextStyles.title(color: AppColors.textPrimary)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _detailRow('Email', email),
            const SizedBox(height: 8),
            _detailRow('Phone', phone == null || phone.isEmpty ? 'Not added' : phone),
            const SizedBox(height: 8),
            _detailRow('Joined', _formatJoined(data['createdAt'])),
            const SizedBox(height: 8),
            _detailRow('User ID', uid),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Close', style: AppTextStyles.body(color: AppColors.primary)),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 64,
          child: Text(label, style: AppTextStyles.caption(color: AppColors.textTertiary)),
        ),
        Expanded(child: Text(value, style: AppTextStyles.body(color: AppColors.textPrimary))),
      ],
    );
  }

  Widget _messageCard({
    required IconData icon,
    required String title,
    required String message,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Center(
        child: Container(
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
        ),
      ),
    );
  }
}
