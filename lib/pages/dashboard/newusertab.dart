import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:shimmer/shimmer.dart';
import '../../components/newuserpage.dart';
import '../../theme/app_theme.dart';

/// Secondary Firebase app for reading from regentspace-builder project.
/// The regentspace app itself runs on `regentsspace` project,
/// but generated apps live under `regentspace-builder`.
class BuilderFirestore {
  static FirebaseApp? _app;
  static FirebaseFirestore? _db;

  static Future<FirebaseFirestore> get instance async {
    if (_db != null) return _db!;

    // Try to get existing app first (covers native-level registration persisting across sessions)
    try {
      _app = Firebase.app('regentspace-builder');
      _db = FirebaseFirestore.instanceFor(app: _app!);
      return _db!;
    } catch (_) {}

    try {
      _app = await Firebase.initializeApp(
        name: 'regentspace-builder',
        options: const FirebaseOptions(
          apiKey: 'AIzaSyDKvRGEE-9HcPtrJqrAlR0ZD4020BKa9NQ',
          appId: '1:540697819834:android:fea3c4853d6afb31c82083',
          messagingSenderId: '540697819834',
          projectId: 'regentspace-builder',
          storageBucket: 'regentspace-builder.firebasestorage.app',
        ),
      );
    } catch (e) {
      // Already initialized natively — recover without crashing
      try {
        _app = Firebase.app('regentspace-builder');
      } catch (_) {
        debugPrint('[BuilderFirestore] Init error: $e');
        rethrow;
      }
    }

    _db = FirebaseFirestore.instanceFor(app: _app!);
    return _db!;
  }
}

/// Dashboard rail of the signed-in creator's generated apps and their end
/// users. Reads the builder project (`regentspace-builder`):
///   apps/regentspace-builder/apps/{appId}            (createdBy == uid)
///   apps/regentspace-builder/apps/{appId}/users/{uid}
/// Each app card shows a live end-user count; tapping it opens that app's
/// full user list ([NewUsersPage]). Legacy single-app mode: when [appId]
/// is given, only that app's users are shown.
class UserList extends StatelessWidget {
  final String? appId;

  /// Creator uid — required to list owned apps when [appId] is null.
  final String? createdBy;

  const UserList({super.key, this.appId, this.createdBy});

  String _getInitials(String name) {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return (parts.first[0] + parts.last[0]).toUpperCase();
  }

  CollectionReference<Map<String, dynamic>> _appsCol(FirebaseFirestore db) =>
      db.collection('apps').doc('regentspace-builder').collection('apps');

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 96,
      child: FutureBuilder<FirebaseFirestore>(
        future: BuilderFirestore.instance,
        builder: (context, dbSnap) {
          if (dbSnap.connectionState == ConnectionState.waiting) {
            return ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: 5,
              itemBuilder: (_, _) => shimmerUserItem(),
            );
          }
          final db = dbSnap.data;
          if (db == null) {
            return const Center(
              child: Text('Config error', style: TextStyle(fontFamily: 'DMSans', fontSize: 12, color: Color(0xFFC62828))),
            );
          }

          if (appId != null && appId!.isNotEmpty) {
            return _AppUserRail(db: db, appId: appId!, getInitials: _getInitials);
          }

          if (createdBy == null || createdBy!.isEmpty) {
            return const Center(
              child: Text('No new user yet', style: TextStyle(fontFamily: 'DMSans', fontSize: 12, color: Color(0xFFAAAAAA))),
            );
          }

          return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _appsCol(db).where('createdBy', isEqualTo: createdBy).snapshots(),
            builder: (context, appsSnap) {
              if (appsSnap.connectionState == ConnectionState.waiting) {
                return ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: 5,
                  itemBuilder: (_, _) => shimmerUserItem(),
                );
              }
              if (appsSnap.hasError) {
                return const Center(
                  child: Text('Couldn\'t load your apps', style: TextStyle(fontFamily: 'DMSans', fontSize: 12, color: Color(0xFFAAAAAA))),
                );
              }
              final apps = appsSnap.data?.docs ?? [];
              if (apps.isEmpty) {
                return const Center(
                  child: Text('No generated app yet', style: TextStyle(fontFamily: 'DMSans', fontSize: 12, color: Color(0xFFAAAAAA))),
                );
              }
              return ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: apps.length,
                itemBuilder: (context, index) {
                  final doc = apps[index];
                  final data = doc.data();
                  final appName = (data['appName'] as String?)?.trim();
                  final label = (appName != null && appName.isNotEmpty) ? appName : doc.id;
                  return Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: GestureDetector(
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => NewUsersPage(uid: createdBy, initialAppId: doc.id),
                        ),
                      ),
                      child: SizedBox(
                        width: 76,
                        child: Column(
                          children: [
                            Container(
                              width: 48,
                              height: 48,
                              decoration: BoxDecoration(
                                gradient: AppGradients.primarySoft,
                                borderRadius: BorderRadius.circular(14),
                                boxShadow: AppShadows.card,
                              ),
                              child: Center(
                                child: Text(
                                  _getInitials(label),
                                  style: const TextStyle(
                                    fontFamily: 'DMSans',
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              label,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              style: const TextStyle(
                                fontFamily: 'DMSans',
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textPrimary,
                              ),
                            ),
                            StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                              stream: _appsCol(db).doc(doc.id).collection('users').snapshots(),
                              builder: (context, usersSnap) {
                                final count = usersSnap.data?.docs.length ?? 0;
                                final text = usersSnap.connectionState == ConnectionState.waiting
                                    ? '…'
                                    : count == 0
                                        ? 'No users yet'
                                        : count == 1
                                            ? '1 user'
                                            : '$count users';
                                return Text(
                                  text,
                                  style: const TextStyle(
                                    fontFamily: 'DMSans',
                                    fontSize: 10,
                                    color: Color(0xFFAAAAAA),
                                  ),
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          );
        },
      ),
    );
  }
}

/// Legacy per-app rail: end users of one generated app.
class _AppUserRail extends StatelessWidget {
  final FirebaseFirestore db;
  final String appId;
  final String Function(String) getInitials;

  const _AppUserRail({required this.db, required this.appId, required this.getInitials});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: db
          .collection('apps')
          .doc('regentspace-builder')
          .collection('apps')
          .doc(appId)
          .collection('users')
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return ListView.builder(
            scrollDirection: Axis.horizontal,
            itemCount: 5,
            itemBuilder: (_, _) => shimmerUserItem(),
          );
        }
        final docs = snapshot.data?.docs ?? [];
        if (docs.isEmpty) {
          return const Center(
            child: Text('No new user yet', style: TextStyle(fontFamily: 'DMSans', fontSize: 12, color: Color(0xFFAAAAAA))),
          );
        }
        return ListView.builder(
          scrollDirection: Axis.horizontal,
          itemCount: docs.length,
          itemBuilder: (_, index) {
            final data = docs[index].data();
            final username = (data['username'] as String?) ?? (data['email'] as String?) ?? 'User';
            return Padding(
              padding: const EdgeInsets.only(right: 14),
              child: Column(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFDF4FF),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: const Color(0xFFEAC5F7), width: 1),
                    ),
                    child: Center(
                      child: Text(
                        getInitials(username),
                        style: const TextStyle(
                          fontFamily: 'DMSans',
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AppColors.primary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  SizedBox(
                    width: 64,
                    child: Text(
                      username,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'DMSans',
                        fontSize: 10.5,
                        fontWeight: FontWeight.w400,
                        color: Color(0xFFAAAAAA),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

Widget shimmerUserItem() {
  return Padding(
    padding: const EdgeInsets.only(right: 14),
    child: Column(
      children: [
        Shimmer.fromColors(
          baseColor: const Color(0xFFEAC5F7).withValues(alpha: 0.4),
          highlightColor: const Color(0xFFEAC5F7).withValues(alpha: 0.1),
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: const Color(0xFFFDF4FF),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFEAC5F7), width: 1),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Shimmer.fromColors(
          baseColor: Colors.grey.shade300,
          highlightColor: Colors.grey.shade100,
          child: Container(
            width: 64,
            height: 10,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
      ],
    ),
  );
}
