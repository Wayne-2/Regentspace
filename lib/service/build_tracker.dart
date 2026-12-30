import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'push_notification_service.dart';
import '../pages/dashboard/newusertab.dart';

const String kBuildServerUrl = 'https://regentspace-builder-production.up.railway.app';

class BuildInfo {
  final String buildId;
  final String appName;
  final String appId;
  String status;
  int? apkSize;
  String? downloadUrl;
  String? error;
  final DateTime createdAt;

  // ── Preview / install metadata (captured from the submitted build JSON;
  // null for builds submitted before this existed) ──
  final String? packageName;
  final String? version;
  final String? primaryColorHex;
  final String? accentColorHex;
  final String? backgroundHex;
  final String? iconBase64;

  /// Subset of the submitted build JSON used to render the generated-app
  /// preview: `{'screens': [...], 'theme': {...}}`.
  final Map<String, dynamic>? previewData;

  BuildInfo({
    required this.buildId,
    required this.appName,
    required this.appId,
    this.status = 'building',
    this.apkSize,
    this.downloadUrl,
    this.error,
    DateTime? createdAt,
    this.packageName,
    this.version,
    this.primaryColorHex,
    this.accentColorHex,
    this.backgroundHex,
    this.iconBase64,
    this.previewData,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, dynamic> toMap() => {
    'buildId': buildId,
    'appName': appName,
    'appId': appId,
    'status': status,
    'apkSize': apkSize,
    'downloadUrl': downloadUrl,
    'error': error,
    'createdAt': createdAt.toIso8601String(),
    'packageName': packageName,
    'version': version,
    'primaryColorHex': primaryColorHex,
    'accentColorHex': accentColorHex,
    'backgroundHex': backgroundHex,
    'iconBase64': iconBase64,
    'previewData': previewData,
  };

  factory BuildInfo.fromMap(Map<String, dynamic> m) => BuildInfo(
    buildId: m['buildId'],
    appName: m['appName'],
    appId: m['appId'],
    status: m['status'] ?? 'building',
    apkSize: m['apkSize'],
    downloadUrl: m['downloadUrl'],
    error: m['error'],
    createdAt: DateTime.tryParse(m['createdAt'] ?? '') ?? DateTime.now(),
    packageName: m['packageName'] as String?,
    version: m['version'] as String?,
    primaryColorHex: m['primaryColorHex'] as String?,
    accentColorHex: m['accentColorHex'] as String?,
    backgroundHex: m['backgroundHex'] as String?,
    iconBase64: m['iconBase64'] as String?,
    previewData: m['previewData'] is Map
        ? Map<String, dynamic>.from(m['previewData'] as Map)
        : null,
  );
}

class BuildTracker {
  BuildTracker._();
  static final instance = BuildTracker._();

  static const String _boxName = 'builds';
  Box? _box;

  final ValueNotifier<List<BuildInfo>> builds = ValueNotifier([]);

  Timer? _pollTimer;

  Future<void> init() async {
    _box = await Hive.openBox(_boxName);
    _loadBuilds();
    await _verifyCompletedBuilds();
  }

  /// Completed builds live only on the build server; if it restarted or
  /// redeployed, the APK is gone. Verify against the server so the UI shows
  /// an in-app "no longer available" state instead of sending the user to a
  /// browser page that says the build/app was not found.
  Future<void> _verifyCompletedBuilds() async {
    var changed = false;
    for (final build in builds.value.where((b) => b.status == 'completed')) {
      try {
        final response = await http.get(Uri.parse('$kBuildServerUrl/status/${build.buildId}'));
        if (response.statusCode == 404) {
          build.status = 'failed';
          build.error =
              'APK no longer available on the build server (server restarted). Please rebuild to download again.';
          build.downloadUrl = null;
          changed = true;
        }
      } catch (e) {
        debugPrint('[BuildTracker] verify ${build.buildId} failed: $e');
      }
    }
    if (changed) {
      await _saveBuilds();
      builds.value = List<BuildInfo>.from(builds.value);
    }
  }

  /// Clears all in-memory and persisted builds. Call on logout / user switch
  /// so a different account never sees the previous user's builds or APKs.
  Future<void> reset() async {
    _pollTimer?.cancel();
    _pollTimer = null;
    builds.value = [];
    try {
      await _box?.clear();
    } catch (e) {
      debugPrint('[BuildTracker] reset clear failed: $e');
    }
  }

  void _loadBuilds() {
    final list = <BuildInfo>[];
    for (var i = 0; i < (_box?.length ?? 0); i++) {
      final raw = _box!.getAt(i);
      if (raw is Map) {
        list.add(BuildInfo.fromMap(Map<String, dynamic>.from(raw)));
      }
    }
    list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    builds.value = list;
  }

  Future<void> _saveBuilds() async {
    await _box?.clear();
    for (final b in builds.value) {
      await _box?.add(b.toMap());
    }
  }

  Future<void> submitBuild(Map<String, dynamic> buildJson) async {
    final appName = buildJson['app']['name'] ?? 'App';
    final appId = buildJson['app']['id'] ?? 'default';
    final uid = FirebaseAuth.instance.currentUser?.uid;

    // Bounded so the persistent "Starting build…" snackbar in the Canva
    // always resolves (success or the error path) within 30s.
    final response = await http
        .post(
          Uri.parse('$kBuildServerUrl/build'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(buildJson),
        )
        .timeout(const Duration(seconds: 30));

    if (response.statusCode != 200) {
      throw Exception('Build server error: ${response.statusCode}');
    }

    final data = jsonDecode(response.body);
    final buildId = data['buildId'] as String;

    // Write app metadata to builder Firestore so the dashboard (and the
    // matching generated app, which self-registers the same doc) find it.
    if (uid != null) {
      try {
        final builderDb = await BuilderFirestore.instance;
        final appMeta = buildJson['app'] as Map?;
        final themeMeta = buildJson['theme'] as Map?;
        await builderDb
            .collection('apps')
            .doc('regentspace-builder')
            .collection('apps')
            .doc(appId)
            .set({
          'createdBy': uid,
          'createdAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
          'appName': appName,
          'appId': appId,
          'packageName': appMeta?['packageName'] ?? '',
          'version': appMeta?['version'] ?? '1.0.0',
          'primaryColorHex': themeMeta?['primaryColor'] ?? '',
          'accentColorHex': themeMeta?['accentColor'] ?? '',
        }, SetOptions(merge: true));
      } catch (e) {
        debugPrint('[BuildTracker] Builder Firestore write failed: $e');
      }
    }

    // Capture preview/install metadata from the submitted JSON so the
    // dashboard can render the generated app's preview (icon, theme,
    // screen texts) without re-asking the build server.
    final appMap = buildJson['app'] as Map?;
    final themeMap = buildJson['theme'] as Map?;
    final info = BuildInfo(
      buildId: buildId,
      appName: appName,
      appId: appId,
      status: 'building',
      downloadUrl: data['downloadUrl'],
      packageName: appMap?['packageName'] as String?,
      version: appMap?['version'] as String?,
      primaryColorHex: themeMap?['primaryColor'] as String?,
      accentColorHex: themeMap?['accentColor'] as String?,
      backgroundHex: themeMap?['background'] as String?,
      iconBase64: appMap?['iconBase64'] as String?,
      previewData: <String, dynamic>{
        'screens': buildJson['screens'],
        'theme': buildJson['theme'],
      },
    );

    builds.value = [info, ...builds.value];
    await _saveBuilds();

    // Show initial build progress notification
    try {
      await PushNotificationService.instance.showBuildProgressNotification(
        buildId: buildId,
        appName: appName,
        status: 'Build submitted, waiting for server...',
      );
    } catch (_) {}

    _startPolling();
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 5), (_) => _pollAll());
    _pollAll();
  }

  /// Map server phase names to client status names.
  /// Server uses: queued, running, completed, failed, cancelled
  /// Client uses: preparing, building, completed, failed, cancelled
  String _normalizeStatus(String? serverStatus) {
    switch (serverStatus) {
      case 'queued': return 'preparing';
      case 'running': return 'building';
      case 'completed': return 'completed';
      case 'failed': return 'failed';
      case 'cancelled': return 'cancelled';
      case 'building':
      case 'preparing':
        return serverStatus!;
      default: return serverStatus ?? 'building';
    }
  }

  Future<void> _pollAll() async {
    final active = builds.value.where((b) => b.status == 'building' || b.status == 'preparing').toList();
    if (active.isEmpty) {
      _pollTimer?.cancel();
      return;
    }

    for (final build in active) {
      try {
        final response = await http.get(Uri.parse('$kBuildServerUrl/status/${build.buildId}'));
        if (response.statusCode == 404) {
          // The server no longer knows this build (it restarted/redeployed
          // and lost its in-memory state). Fail it in-app instead of
          // polling forever — previously this loop silently ignored 404s
          // and the build sat at "building" indefinitely.
          debugPrint('[BuildTracker] ${build.buildId} not found on server (404) — marking failed');
          build.status = 'failed';
          build.error =
              'Build not found on the build server — the server may have restarted. Please rebuild.';
          build.downloadUrl = null;
          await _saveBuilds();
          builds.value = List<BuildInfo>.from(builds.value);
          try {
            await PushNotificationService.instance.dismissBuildProgressNotification(build.buildId);
          } catch (_) {}
          continue;
        }
        if (response.statusCode == 200) {
          final data = jsonDecode(response.body);
          final normalized = _normalizeStatus(data['status'] as String?);

          if (normalized != build.status) {
            build.status = normalized;
            build.apkSize = data['apkSize'];
            build.downloadUrl = data['downloadUrl'] ?? '/download/${build.buildId}';
            build.error = data['error'];
          }

          if (normalized == 'completed' || normalized == 'failed' || normalized == 'cancelled') {
            await _saveBuilds();
            builds.value = List<BuildInfo>.from(builds.value);

            // Dismiss progress notification, show result notification
            try {
              await PushNotificationService.instance.dismissBuildProgressNotification(build.buildId);
            } catch (_) {}

            if (normalized == 'completed') {
              _showNotification(build);
            }
          } else {
            // Still building — show/update persistent progress notification
            try {
              final displayStatus = _statusToDisplayText(build.status);
              await PushNotificationService.instance.showBuildProgressNotification(
                buildId: build.buildId,
                appName: build.appName,
                status: displayStatus,
              );
            } catch (_) {}
          }
        }
      } catch (e) {
        debugPrint('[BuildTracker] poll failed for ${build.buildId}: $e');
      }
    }
  }

  String _statusToDisplayText(String status) {
    switch (status) {
      case 'preparing': return 'Preparing build environment...';
      case 'building': return 'Building APK...';
      case 'completed': return 'Build complete!';
      case 'failed': return 'Build failed';
      case 'cancelled': return 'Build cancelled';
      default: return 'Processing...';
    }
  }

  /// Re-poll all active builds immediately (called on app resume).
  /// Also re-verifies completed builds, whose APKs may have vanished
  /// while the app was backgrounded (server restart/redeploy).
  Future<void> refreshActiveBuilds() async {
    await _verifyCompletedBuilds();
    final active = builds.value.where((b) => b.status == 'building' || b.status == 'preparing').toList();
    if (active.isEmpty) return;
    _startPolling();
  }

  Future<void> _showNotification(BuildInfo build) async {
    try {
      await PushNotificationService.instance.showBuildNotification(
        appName: build.appName,
        buildId: build.buildId,
        completedAt: build.createdAt,
      );
    } catch (_) {}
  }

  Future<void> dismissBuild(int index) async {
    try {
      final list = List<BuildInfo>.from(builds.value);
      if (index >= 0 && index < list.length) {
        list.removeAt(index);
        builds.value = list;
        await _saveBuilds();
        debugPrint('[BuildTracker] Dismissed build at index $index');
      }
    } catch (e) {
      debugPrint('[BuildTracker] Dismiss failed: $e');
    }
  }

  Future<void> cancelBuild(String buildId) async {
    try {
      final response = await http.post(Uri.parse('$kBuildServerUrl/cancel/$buildId'));
      debugPrint('[BuildTracker] Cancel response: ${response.statusCode} ${response.body}');
      
      // Find and update the build regardless of server response
      final build = builds.value.cast<BuildInfo?>().firstWhere(
        (b) => b!.buildId == buildId,
        orElse: () => null,
      );
      
      if (build != null) {
        build.status = 'cancelled';
        build.error = 'Build cancelled by user';
        await _saveBuilds();
        builds.value = List<BuildInfo>.from(builds.value);

        // Dismiss progress notification
        try {
          await PushNotificationService.instance.dismissBuildProgressNotification(buildId);
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[BuildTracker] Cancel failed: $e');
    }
  }
}
