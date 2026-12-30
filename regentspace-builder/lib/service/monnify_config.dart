import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'app_tenant.dart';

void _log(Object? message) {
  if (kDebugMode) debugPrint('$message');
}

/// Monnify credentials — shared across all generated apps.
/// Firestore path: apps/regentspace-builder/config/monnify
/// Recommended priority:
/// 1) Firestore apps/regentspace-builder/config/monnify (lets you rotate without app update)
/// 2) --dart-define MONNIFY_* (CI/sandbox)
/// 3) Fallback constants (sandbox placeholders — replace before prod).
///
/// Get these from https://app.monnify.com → Settings → API Keys & Contract Code.
/// Sandbox: https://sandbox.monnify.com  Live: https://api.monnify.com
///
/// Parity with the main RegentSpace app:
/// - Release builds NEVER call Monnify directly (secrets must not ship in
///   the APK) — they go through the Railway proxy (`useDirect` forced
///   false in release), which holds live keys + merchant BVN server-side.
/// - Direct mode remains available in debug for local sandbox testing.
/// - Config is only fetched from Firestore in non-release builds (the
///   doc holds live secrets; rules must deny client reads in prod).
class MonnifyConfig {
  MonnifyConfig._();

  static Map<String, dynamic>? _firestoreCache;

  static DocumentReference get _configDoc =>
      AppTenant.current.sharedConfig.doc('monnify');

  static String get baseUrl {
    final fs = _firestoreCache?['baseUrl'] as String?;
    if (fs != null && fs.isNotEmpty) return fs;
    const env = String.fromEnvironment('MONNIFY_BASE_URL');
    if (env.isNotEmpty) return env;
    return 'https://sandbox.monnify.com';
  }

  static String get apiKey {
    final fs = _firestoreCache?['apiKey'] as String?;
    if (fs != null && fs.isNotEmpty) return fs;
    const env = String.fromEnvironment('MONNIFY_API_KEY');
    if (env.isNotEmpty) return env;
    return '';
  }

  static String get secretKey {
    final fs = _firestoreCache?['secretKey'] as String?;
    if (fs != null && fs.isNotEmpty) return fs;
    const env = String.fromEnvironment('MONNIFY_SECRET_KEY');
    if (env.isNotEmpty) return env;
    return '';
  }

  static String get contractCode {
    final fs = _firestoreCache?['contractCode'] as String?;
    if (fs != null && fs.isNotEmpty) return fs;
    const env = String.fromEnvironment('MONNIFY_CONTRACT_CODE');
    if (env.isNotEmpty) return env;
    return '';
  }

  /// True only in debug builds when explicitly enabled. A shipped app must
  /// never call Monnify directly: the API secret would be extractable from
  /// the APK. Release builds always use the Railway proxy.
  static bool get useDirect {
    if (kReleaseMode) return false;
    final fs = _firestoreCache?['useDirect'];
    if (fs is bool) return fs;
    if (fs is String) return fs.toLowerCase() == 'true';
    const env = String.fromEnvironment('MONNIFY_USE_DIRECT');
    if (env.isNotEmpty) return env.toLowerCase() == 'true';
    return false;
  }

  static const String fnCreateReservedAccount = 'monnifyCreateReservedAccount';
  static const String fnDisburse = 'monnifyDisburse';
  static const String fnWebhook = 'monnifyWebhook';
  static const String fnInitTransaction = 'monnifyInitTransaction';
  static const String fnInitPayment = 'monnifyInitPayment';
  static const String fnGetBanks = 'monnifyGetBanks';

  static Future<void> loadFromFirestore() async {
    // Release builds go through the Railway proxy, which holds the
    // credentials server-side. Never fetch Monnify secrets onto the device.
    if (kReleaseMode) return;
    try {
      final path = 'apps/${AppTenant.platformAppId}/config/monnify';
      _log('[MonnifyConfig] Loading from Firestore path: $path');
      final snap = await _configDoc.get();
      if (snap.exists && snap.data() != null) {
        _firestoreCache = snap.data() as Map<String, dynamic>;
        _log('[MonnifyConfig] LOADED OK — baseUrl=$baseUrl, apiKey=${apiKey.isEmpty ? "EMPTY" : "SET"}, contractCode=${contractCode.isEmpty ? "EMPTY" : "SET"}, useDirect=$useDirect');
      } else {
        _log('[MonnifyConfig] DOC NOT FOUND at $path — create it in Firebase Console with fields: baseUrl, apiKey, secretKey, contractCode, useDirect');
      }
    } catch (e) {
      _log('[MonnifyConfig] LOAD FAILED: $e');
    }
  }

  static Future<void> ensureConfigured() async {
    if (isConfigured) return;
    await loadFromFirestore();
  }

  /// In proxy mode the server holds the credentials, so the app is always
  /// considered configured; a missing server config surfaces as a clear
  /// error from the Railway functions at call time.
  static bool get isConfigured =>
      useDirect
          ? apiKey.isNotEmpty && secretKey.isNotEmpty && contractCode.isNotEmpty && baseUrl.isNotEmpty
          : true;

  static String get debugStatus => 'MonnifyConfig[isConfigured=$isConfigured, baseUrl=$baseUrl, apiKey=${apiKey.isEmpty ? "EMPTY" : "SET"}, secretKey=${secretKey.isEmpty ? "EMPTY" : "SET"}, contractCode=${contractCode.isEmpty ? "EMPTY" : "SET"}]';

  static void assertConfigured() {
    if (!isConfigured) {
      _log('[MonnifyConfig] NOT CONFIGURED — $debugStatus');
    }
  }
}
