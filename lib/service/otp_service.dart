import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;

/// Client for the Cloudflare OTP Worker (see `cloudflare/otp-worker/`).
///
/// Build with `--dart-define=OTP_WORKER_URL=https://…workers.dev` to enable
/// email-OTP verification + password reset. When the define is absent the
/// app transparently falls back to the classic Firebase email links.
class OtpException implements Exception {
  final String message;
  const OtpException(this.message);

  @override
  String toString() => message;
}

class OtpService {
  OtpService._();
  static final OtpService instance = OtpService._();

  static const String _baseUrl = String.fromEnvironment('OTP_WORKER_URL');

  static bool get isConfigured => _baseUrl.isNotEmpty;

  static const _timeout = Duration(seconds: 20);

  Uri _uri(String path) => Uri.parse('${_baseUrl.replaceAll(RegExp(r'/$'), '')}$path');

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) async {
    final http.Response res;
    try {
      res = await http
          .post(
            _uri(path),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(_timeout);
    } catch (_) {
      throw const OtpException('Could not reach the verification server. Check your connection and try again.');
    }
    Map<String, dynamic> data = {};
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map) data = decoded.cast<String, dynamic>();
    } catch (_) {}
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw OtpException(_friendlyError(data, res.statusCode));
    }
    return data;
  }

  String _friendlyError(Map<String, dynamic> data, int status) {
    switch (data['error'] as String?) {
      case 'cooldown':
        final retry = data['retryAfterSeconds'];
        return 'Please wait ${retry ?? 30}s before requesting another code.';
      case 'invalid_code':
        final left = data['attemptsLeft'];
        return left is int && left > 0
            ? 'That code is incorrect. $left attempt${left == 1 ? '' : 's'} left.'
            : 'That code is incorrect. Please request a new code.';
      case 'expired':
      case 'expired_or_not_requested':
        return 'That code has expired. Please request a new code.';
      case 'too_many_attempts':
        return 'Too many incorrect attempts. Please request a new code.';
      case 'invalid_or_expired_token':
        return 'That reset session has expired. Please start again.';
      case 'invalid_email':
        return 'That email address looks invalid. Please check and try again.';
      case 'invalid_request':
        return 'Please check the details and try again.';
      case 'unauthenticated':
        return 'Please sign in again.';
      case 'insufficient_balance':
        final msg = data['message'] as String?;
        return msg ?? 'Your wallet balance must be over ₦1,000 to request a Play Store upload.';
      case 'missing_fields':
        return (data['message'] as String?) ?? 'Please complete all required fields.';
      case 'email_failed':
        return 'Your request was saved but the confirmation email failed. Please try again.';
      default:
        final msg = data['message'] as String?;
        return (msg != null && msg.isNotEmpty) ? msg : 'Something went wrong (server $status). Please try again.';
    }
  }

  /// Email a fresh 6-digit code. [purpose] is `'verify'` (signup) or
  /// `'reset'` (forgot password).
  Future<void> sendOtp({required String email, required String purpose}) async {
    await _post('/otp/send', {'email': email.trim(), 'purpose': purpose});
  }

  /// Verify a code. For `purpose: 'verify'` passing [uid] marks the user
  /// verified server-side. For `'reset'` returns a short-lived reset token
  /// to pass to [resetPassword].
  Future<String?> verifyOtp({
    required String email,
    required String purpose,
    required String code,
    String? uid,
  }) async {
    final data = await _post('/otp/verify', {
      'email': email.trim(),
      'purpose': purpose,
      'code': code.trim(),
      if (uid != null && uid.isNotEmpty) 'uid': uid,
    });
    return data['resetToken'] as String?;
  }

  /// Submit a Play Store upload request. The Worker verifies the Firebase
  /// ID token, enforces wallet balance > ₦1,000 server-side (ledger-derived),
  /// records the request in Firestore, and forwards app + account details
  /// via Resend to regentspaceapi@gmail.com.
  Future<Map<String, dynamic>> requestPlayStoreUpload({
    required String appName,
    required String appId,
    required String packageName,
    required String buildId,
    required String downloadUrl,
    required String contactEmail,
    required String releaseNotes,
    required bool hasDeveloperAccount,
    String version = '1.0.0',
  }) async {
    if (!isConfigured) {
      throw const OtpException('Upload requests are unavailable right now. Please try again later.');
    }
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw const OtpException('Please sign in again.');
    final idToken = await user.getIdToken();
    if (idToken == null || idToken.isEmpty) {
      throw const OtpException('Please sign in again.');
    }
    final http.Response res;
    try {
      res = await http
          .post(
            _uri('/playstore/request'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $idToken',
            },
            body: jsonEncode({
              'appName': appName,
              'appId': appId,
              'packageName': packageName,
              'buildId': buildId,
              'downloadUrl': downloadUrl,
              'contactEmail': contactEmail.trim(),
              'releaseNotes': releaseNotes,
              'hasDeveloperAccount': hasDeveloperAccount,
              'version': version,
            }),
          )
          .timeout(_timeout);
    } catch (_) {
      throw const OtpException('Could not reach the server. Check your connection and try again.');
    }
    Map<String, dynamic> data = {};
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map) data = decoded.cast<String, dynamic>();
    } catch (_) {}
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw OtpException(_friendlyError(data, res.statusCode));
    }
    return data;
  }

  /// Set a new password using a reset token from [verifyOtp] (purpose reset).
  Future<void> resetPassword({
    required String email,
    required String resetToken,
    required String newPassword,
  }) async {
    await _post('/otp/reset-password', {
      'email': email.trim(),
      'resetToken': resetToken,
      'newPassword': newPassword,
    });
  }
}
