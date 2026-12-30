import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'app_tenant.dart';

/// DataStation credentials — shared across all generated apps.
/// Firestore path: apps/regentspace-builder/{appId}/config/datastation
/// All DataStation API keys must remain on the server.
/// Never embed DataStation API keys in Flutter source code, APKs, generated JSON or public configuration.
///
/// API notes (per https://datastationapi.com/documentation/):
/// - Base URL: https://datastationapi.com/api
/// - Auth: `Authorization: Token <API_KEY>` (DRF token auth; get your
///   token from the DataStation dashboard — never embed it in source).
/// - Purchase routes: /topup/ /data/ /cable/ /disco/ /network/ /user/ /history/
/// - Meter validation: GET /ajax/validate_meter_number/
///   ?meternumber=&disconame=&mtype= (docs excerpt provided by the team).
class DataStationConfig {
  DataStationConfig._();

  static Map<String, dynamic>? _firestoreCache;

  static DocumentReference get _configDoc =>
      AppTenant.current.sharedConfig.doc('datastation');

  static String get baseUrl {
    final fs = _firestoreCache?['baseUrl'] as String?;
    if (fs != null && fs.isNotEmpty) return fs;
    const env = String.fromEnvironment('DATASTATION_BASE_URL');
    if (env.isNotEmpty) return env;
    return 'https://datastationapi.com/api';
  }

  static String get apiKey {
    final fs = _firestoreCache?['apiKey'] as String?;
    if (fs != null && fs.isNotEmpty) return fs;
    const env = String.fromEnvironment('DATASTATION_API_KEY');
    if (env.isNotEmpty) return env;
    return '';
  }

  static String get webhookSecret {
    final fs = _firestoreCache?['webhookSecret'] as String?;
    if (fs != null && fs.isNotEmpty) return fs;
    const env = String.fromEnvironment('DATASTATION_WEBHOOK_SECRET');
    if (env.isNotEmpty) return env;
    return '';
  }

  static bool get isConfigured => apiKey.isNotEmpty;

  static Future<void> loadFromFirestore() async {
    try {
      final path = 'apps/${AppTenant.platformAppId}/config/datastation';
      if (kDebugMode) print('[DataStationConfig] Loading from Firestore: $path');
      final snap = await _configDoc.get();
      if (snap.exists && snap.data() != null) {
        _firestoreCache = snap.data() as Map<String, dynamic>;
        if (kDebugMode) debugPrint('[DataStationConfig] LOADED from $path');
      } else {
        if (kDebugMode) debugPrint('[DataStationConfig] DOC NOT FOUND at $path');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[DataStationConfig] Firestore load failed: $e');
    }
  }

  static Future<void> ensureConfigured() async {
    if (isConfigured) return;
    await loadFromFirestore();
  }

  static void assertConfigured() {
    if (!isConfigured) {
      debugPrint('[DataStationConfig] NOT CONFIGURED — set Firestore apps/${AppTenant.platformAppId}/config/datastation or use --dart-define');
    }
  }
}
