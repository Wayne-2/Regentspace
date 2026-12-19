import 'dart:convert';

import 'package:intl/intl.dart';

/// Structured Monnify failure with everything the Monnify integration team
/// needs to debug it: HTTP status, Monnify `responseCode`/`responseMessage`,
/// the exact endpoint called, the sanitized request that was sent, and the
/// raw response body.
///
/// Secrets are never included: no API key, secret key, access token, or
/// Firebase ID token. Client-sent BVN/NIN values are replaced with a
/// presence marker.
class MonnifyException implements Exception {
  /// e.g. 'createReservedAccount'
  final String operation;

  /// Full URL actually called (direct Monnify URL, or the Railway proxy URL
  /// in proxy mode).
  final String endpoint;

  /// Human-readable Monnify endpoint behind the call (proxy mode).
  final String monnifyEndpoint;

  /// Transport-level HTTP status observed by the app (e.g. 502 when the
  /// Railway proxy wraps a thrown error, or Monnify's own status direct).
  final int? httpStatus;

  /// Monnify's own HTTP status when it can be determined (parsed out of the
  /// Railway `{"error":"Monnify 400: …"}` wrapper, or == [httpStatus]).
  final int? monnifyHttpStatus;

  final String? monnifyResponseCode;
  final String? monnifyResponseMessage;

  /// Raw response body as received (for proxy 502s: the wrapper JSON).
  final String rawBody;

  /// Sanitized request context (payload with BVN/NIN masked).
  final Map<String, dynamic> requestContext;

  /// Optional actionable hint (sandbox/live mismatch, contract code, …).
  final String? hint;

  final DateTime occurredAt;

  const MonnifyException._({
    required this.operation,
    required this.endpoint,
    required this.monnifyEndpoint,
    required this.httpStatus,
    required this.monnifyHttpStatus,
    required this.monnifyResponseCode,
    required this.monnifyResponseMessage,
    required this.rawBody,
    required this.requestContext,
    required this.hint,
    required this.occurredAt,
  });

  /// Parse an HTTP error response (direct Monnify JSON, plain text, or the
  /// Railway proxy's `{"error":"Monnify 400: {…}"}` wrapper).
  factory MonnifyException.fromHttp({
    required String operation,
    required String endpoint,
    required String monnifyEndpoint,
    required int statusCode,
    required String body,
    required Map<String, dynamic> requestContext,
    String? hint,
  }) {
    var monnifyStatus = statusCode;
    var working = body.trim();
    String? code;
    String? message;

    // Unwrap Railway proxy errors: {"error":"Monnify 400: {...}"}
    try {
      final decoded = jsonDecode(working);
      if (decoded is Map && decoded['error'] != null) {
        final detail = '${decoded['error']}';
        final match = RegExp(r'^Monnify (\d{3}):\s*(.*)$', dotAll: true).firstMatch(detail);
        if (match != null) {
          monnifyStatus = int.tryParse(match.group(1)!) ?? statusCode;
          working = match.group(2)!;
        }
        // Otherwise `error` is a structured error code from the backend —
        // keep the original JSON so the envelope parse below can read
        // message/missing/monnifyResponseCode from it.
      }
    } catch (_) {
      // Not JSON — fall through with the raw body as the message source.
    }

    // Parse Monnify's own error envelope — or the Railway backend's
    // structured errors ({error, message, missing, monnifyResponseCode…}).
    try {
      final decoded = jsonDecode(working);
      if (decoded is Map) {
        code = (decoded['responseCode'] ?? decoded['monnifyResponseCode'])?.toString();
        message = (decoded['responseMessage'] ??
                decoded['monnifyResponseMessage'] ??
                decoded['message'])
            ?.toString();
        final missing = decoded['missing'];
        if (missing is List && missing.isNotEmpty) {
          final joined = missing.join(', ');
          message = message == null
              ? 'Missing required field(s): $joined'
              : '$message (missing: $joined)';
        }
      }
    } catch (_) {
      // Plain-text body.
    }
    message ??= working.isEmpty ? 'Empty response body' : working;

    return MonnifyException._(
      operation: operation,
      endpoint: endpoint,
      monnifyEndpoint: monnifyEndpoint,
      httpStatus: statusCode,
      monnifyHttpStatus: monnifyStatus,
      monnifyResponseCode: code,
      monnifyResponseMessage: message,
      rawBody: body,
      requestContext: sanitizeMonnifyPayload(requestContext),
      hint: hint,
      occurredAt: DateTime.now(),
    );
  }

  /// A failure detected on-device before any HTTP call (missing contract
  /// code, missing email/name, …).
  factory MonnifyException.local({
    required String operation,
    required String message,
    Map<String, dynamic> requestContext = const {},
    String endpoint = '— (request not sent)',
    String monnifyEndpoint = 'POST /api/v2/bank-transfer/reserved-accounts',
  }) {
    return MonnifyException._(
      operation: operation,
      endpoint: endpoint,
      monnifyEndpoint: monnifyEndpoint,
      httpStatus: null,
      monnifyHttpStatus: null,
      monnifyResponseCode: null,
      monnifyResponseMessage: message,
      rawBody: '',
      requestContext: sanitizeMonnifyPayload(requestContext),
      hint: null,
      occurredAt: DateTime.now(),
    );
  }

  /// Short title for snackbars/logs.
  String get shortTitle {
    final parts = <String>[];
    if (monnifyHttpStatus != null) parts.add('HTTP $monnifyHttpStatus');
    if (monnifyResponseCode != null) parts.add('code ${monnifyResponseCode!}');
    final message = monnifyResponseMessage ?? 'Unknown error';
    return parts.isEmpty ? message : '${parts.join(' · ')}: $message';
  }

  /// Copy-paste report for the Monnify integration/support team.
  String get supportReport {
    final time = DateFormat('yyyy-MM-dd HH:mm:ss').format(occurredAt);
    final lines = <String>[
      'MONNIFY ERROR REPORT — please forward this whole block to the Monnify integration team',
      '--------------------------------------------------------------------------------',
      'Time (device local): $time',
      'Operation: $operation',
      'Monnify endpoint: $monnifyEndpoint',
      'Endpoint called: $endpoint',
      if (httpStatus != null) 'Transport HTTP status: $httpStatus',
      if (monnifyHttpStatus != null && monnifyHttpStatus != httpStatus)
        'Monnify HTTP status: $monnifyHttpStatus (transport was proxied/wrapped)',
      if (monnifyHttpStatus != null) 'Monnify HTTP status: $monnifyHttpStatus',
      if (monnifyResponseCode != null) 'Monnify responseCode: $monnifyResponseCode',
      'Monnify responseMessage: ${monnifyResponseMessage ?? '(none)'}',
      if (hint != null && hint!.isNotEmpty) 'App hint: $hint',
      '',
      'Request sent (secrets/BVN/NIN removed):',
      _prettyJson(requestContext),
      '',
      'Raw response body:',
      rawBody.isEmpty ? '(no response body — failure happened before the request was sent)' : rawBody.trim(),
      '--------------------------------------------------------------------------------',
      'End of report',
    ];
    return lines.join('\n');
  }

  static String _prettyJson(Map<String, dynamic> value) {
    try {
      return const JsonEncoder.withIndent('  ').convert(value);
    } catch (_) {
      return '$value';
    }
  }

  @override
  String toString() => 'MonnifyException($operation): $shortTitle';
}

/// Copy [payload] replacing credential-grade values so the result is safe
/// to show/log/share with Monnify support:
/// - BVN/NIN values → presence markers (the digits themselves never leave
///   the device in a report)
/// - any Authorization/token-looking keys → dropped
Map<String, dynamic> sanitizeMonnifyPayload(Map<String, dynamic> payload) {
  final result = <String, dynamic>{};
  for (final entry in payload.entries) {
    final key = entry.key.toLowerCase();
    final value = entry.value;
    if (key.contains('authorization') || key.contains('token') || key.contains('secret')) {
      continue;
    }
    if (key == 'bvn' || key == 'nin') {
      final present = value is String && value.isNotEmpty;
      result[entry.key] = present ? '<sent by client — value hidden>' : '<empty>';
      continue;
    }
    result[entry.key] = value;
  }
  if (!result.containsKey('bvn')) {
    result['bvn'] = '<not sent by client — server may attach merchant BVN if configured>';
  }
  if (!result.containsKey('nin')) {
    result['nin'] = '<not sent by client>';
  }
  return result;
}

/// Full support report for any thrown object (falls back to a plain dump
/// for non-[MonnifyException] errors).
String monnifySupportReportFor(Object error) {
  if (error is MonnifyException) return error.supportReport;
  return [
    'MONNIFY ERROR REPORT — please forward this whole block to the Monnify integration team',
    '--------------------------------------------------------------------------------',
    'Time (device local): ${DateTime.now().toIso8601String()}',
    'Unexpected (non-Monnify) error:',
    '$error',
    '--------------------------------------------------------------------------------',
    'End of report',
  ].join('\n');
}
