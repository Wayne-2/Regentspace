import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'app_tenant.dart';

/// Plustive credentials — shared across all generated apps.
/// Firestore path: apps/regentspace-builder/{appId}/config/plustive
/// All Plustive API keys must remain on the server.
/// Never embed Plustive API keys in Flutter source code, APKs, generated JSON or public configuration.
class PlustiveConfig {
  PlustiveConfig._();

  static Map<String, dynamic>? _firestoreCache;

  static DocumentReference get _configDoc =>
      AppTenant.current.sharedConfig.doc('plustive');

  static String get baseUrl {
    final fs = _firestoreCache?['baseUrl'] as String?;
    if (fs != null && fs.isNotEmpty) return fs;
    const env = String.fromEnvironment('PLUSTIVE_BASE_URL');
    if (env.isNotEmpty) return env;
    return 'https://api.plustiveimpact.com/api/v1';
  }

  static String get apiKey {
    final fs = _firestoreCache?['apiKey'] as String?;
    if (fs != null && fs.isNotEmpty) return fs;
    const env = String.fromEnvironment('PLUSTIVE_API_KEY');
    if (env.isNotEmpty) return env;
    return '';
  }

  static String get webhookSecret {
    final fs = _firestoreCache?['webhookSecret'] as String?;
    if (fs != null && fs.isNotEmpty) return fs;
    const env = String.fromEnvironment('PLUSTIVE_WEBHOOK_SECRET');
    if (env.isNotEmpty) return env;
    return '';
  }

  static bool get isConfigured => apiKey.isNotEmpty;

  static Future<void> loadFromFirestore() async {
    try {
      final path = 'apps/${AppTenant.platformAppId}/config/plustive';
      if (kDebugMode) print('[PlustiveConfig] Loading from Firestore: $path');
      final snap = await _configDoc.get();
      if (snap.exists && snap.data() != null) {
        _firestoreCache = snap.data() as Map<String, dynamic>;
        if (kDebugMode) debugPrint('[PlustiveConfig] LOADED from $path');
      } else {
        if (kDebugMode) debugPrint('[PlustiveConfig] DOC NOT FOUND at $path');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[PlustiveConfig] Firestore load failed: $e');
    }
  }

  static Future<void> ensureConfigured() async {
    if (isConfigured) return;
    await loadFromFirestore();
  }

  static void assertConfigured() {
    if (!isConfigured) {
      debugPrint('[PlustiveConfig] NOT CONFIGURED — set Firestore apps/${AppTenant.platformAppId}/config/plustive or use --dart-define');
    }
  }
}
