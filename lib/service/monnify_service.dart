import 'dart:convert';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'monnify_config.dart';
import 'monnify_error.dart';

/// Monnify — single place for virtual accounts & disbursements.
/// Pattern: app → (MonnifyConfig.useDirect ? Monnify REST directly : Railway Functions HTTP) → Monnify API.
///
/// IMPORTANT: direct mode is disabled in release builds. In production the app
/// always calls the Railway proxy so API secrets never reach a device.
///
/// Railway Migration: When MONNIFY_USE_DIRECT=false, the "else" branch now calls
/// Railway Functions HTTP endpoints instead of Firebase Callable.
/// Set RAILWAY_FUNCTION_URL env var to: `https://<your-service>.up.railway.app`
void _log(Object? message) {
  if (kDebugMode) debugPrint('$message');
}

class MonnifyService {
  MonnifyService._();
  static final MonnifyService instance = MonnifyService._();

  String? _cachedToken;
  DateTime? _tokenExpiry;

  // ---------------------------------------------------------------------------
  // Auth — POST /api/v1/auth/login  Basic base64(apiKey:secretKey)
  // ---------------------------------------------------------------------------
  Future<String> _getAccessToken() async {
    if (_cachedToken != null && _tokenExpiry != null && DateTime.now().isBefore(_tokenExpiry!)) {
      return _cachedToken!;
    }
    MonnifyConfig.assertConfigured();
    if (!MonnifyConfig.isConfigured) {
      throw Exception('Monnify NOT configured — Firestore config/monnify missing or --dart-define MONNIFY_* not set. baseUrl=${MonnifyConfig.baseUrl} apiKey=${MonnifyConfig.apiKey.isEmpty ? "EMPTY" : "SET"} contract=${MonnifyConfig.contractCode.isEmpty ? "EMPTY" : "SET"}');
    }
    final basic = base64Encode(utf8.encode('${MonnifyConfig.apiKey}:${MonnifyConfig.secretKey}'));
    final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v1/auth/login');
    _log('[Monnify] POST $uri');
    final res = await http.post(uri, headers: {'Authorization': 'Basic $basic'});
    _log('[Monnify] auth status ${res.statusCode}');
    if (res.statusCode != 200) throw Exception('Monnify auth failed ${res.statusCode}: ${res.body}');
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    final token = (body['responseBody']?['accessToken'] ?? body['accessToken']) as String?;
    if (token == null || token.isEmpty) throw Exception('No accessToken in ${res.body}');
    _cachedToken = token;
    _tokenExpiry = DateTime.now().add(const Duration(minutes: 50)); // Monnify tokens ~1h
    return token;
  }

  Map<String, String> _bearerHeaders(String token) => {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      };

  /// Headers for an authenticated Railway proxy call. The proxy verifies the
  /// Firebase ID token before it uses any Monnify credentials.
  Future<Map<String, String>> _proxyHeaders() async {
    String? token;
    try {
      token = await FirebaseAuth.instance.currentUser?.getIdToken();
    } catch (_) {
      token = null;
    }
    return {
      'Content-Type': 'application/json',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  // ---------------------------------------------------------------------------
  // Init Transaction — POST /api/v1/merchant/transactions/init-transaction
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> initTransaction({
    required double amount,
    required String customerEmail,
    required String customerName,
    String currencyCode = 'NGN',
    List<String> paymentMethods = const ['BANK_TRANSFER', 'CARD', 'USSD'],
    String? redirectUrl,
    String? contractCode, // overrides config
  }) async {
    final cc = (contractCode ?? MonnifyConfig.contractCode).trim();
    if (MonnifyConfig.useDirect) {
      MonnifyConfig.assertConfigured();
      if (!MonnifyConfig.isConfigured) {
        throw Exception('Monnify NOT configured — Firestore config/monnify missing or --dart-define MONNIFY_* not set. baseUrl=${MonnifyConfig.baseUrl} apiKey=${MonnifyConfig.apiKey.isEmpty ? "EMPTY" : "SET"} contract=${MonnifyConfig.contractCode.isEmpty ? "EMPTY" : "SET"}');
      }
      if (cc.isEmpty) {
        throw Exception('Monnify contractCode missing — same resolution as createReservedAccount');
      }
    }

    final payload = {
      'amount': amount,
      'currencyCode': currencyCode,
      'contractCode': cc,
      'customerEmail': customerEmail,
      'customerName': customerName,
      'redirectUrl': ?redirectUrl,
      'paymentMethods': paymentMethods,
    };

    _log('[Monnify] initTransaction payload $payload');
    Map<String, dynamic> monnifyRes;
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v1/merchant/transactions/init-transaction');
      _log('[Monnify] POST $uri payload=${jsonEncode(payload)}');
      final res = await http.post(uri, headers: _bearerHeaders(token), body: jsonEncode(payload));
      _log('[Monnify] initTransaction → ${res.statusCode} ${res.body}');
      if (res.statusCode != 200) throw Exception('Monnify initTransaction failed ${res.statusCode}: ${res.body}');
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      monnifyRes = (body['responseBody'] as Map?)?.cast<String, dynamic>() ?? body;
    } else {
      // --- RAILWAY MIGRATION SECTION START ---
      // Replace FirebaseFunctions.instance.httpsCallable(MonnifyConfig.fnInitTransaction)
      // with an HTTP POST to your Railway Functions endpoint.
      final railwayBase = String.fromEnvironment('RAILWAY_FUNCTION_URL', defaultValue: 'https://regentspace-functions-production.up.railway.app');
      final uri = Uri.parse('$railwayBase/monnifyInitTransaction');
      final res = await http.post(uri, headers: await _proxyHeaders(), body: jsonEncode(payload));
      _log('[Monnify] initTransaction → ${res.statusCode} ${res.body}');
      if (res.statusCode != 200) throw Exception('Monnify initTransaction failed ${res.statusCode}: ${res.body}');
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      monnifyRes = (body['responseBody'] as Map<String, dynamic>?) ?? body;
      // --- RAILWAY MIGRATION SECTION END ---
    }

    // Normalize response
    final checkoutUrl = monnifyRes['checkoutUrl'] ?? '';
    final paymentReference = monnifyRes['paymentReference'] ?? '';

    return {
      'checkoutUrl': checkoutUrl,
      'paymentReference': paymentReference,
      'amount': amount,
      'currencyCode': currencyCode,
      'customerEmail': customerEmail,
      'customerName': customerName,
      'paymentMethods': paymentMethods,
      'raw': monnifyRes,
      'createdAt': DateTime.now(),
    };
  }

  // INIT PAYMENT — POST /api/v1/merchant/bank-transfer/init-payment
  Future<Map<String, dynamic>> initPayment({
    required String transactionReference,
    required double amount,
    String currencyCode = 'NGN',
    required String customerEmail,
    required String customerName,
    String? contractCode, // overrides config
  }) async {
    final cc = (contractCode ?? MonnifyConfig.contractCode).trim();
    if (MonnifyConfig.useDirect) {
      if (!MonnifyConfig.isConfigured && (contractCode == null || contractCode.isEmpty)) {
        await MonnifyConfig.ensureConfigured();
      }
      if (cc.isEmpty) {
        throw Exception('Monnify contractCode missing');
      }
    }

    final payload = {
      'transactionReference': transactionReference,
      'amount': amount,
      'currencyCode': currencyCode,
      'customerEmail': customerEmail,
      'customerName': customerName,
    };

    _log('[Monnify] initPayment payload $payload');
    Map<String, dynamic> monnifyRes;
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v1/merchant/bank-transfer/init-payment');
      _log('[Monnify] POST $uri payload=${jsonEncode(payload)}');
      final res = await http.post(uri, headers: _bearerHeaders(token), body: jsonEncode(payload));
      _log('[Monnify] initPayment → ${res.statusCode} ${res.body}');
      if (res.statusCode != 200) throw Exception('Monnify initPayment failed ${res.statusCode}: ${res.body}');
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      monnifyRes = (body['responseBody'] as Map?)?.cast<String, dynamic>() ?? body;
    } else {
      // --- RAILWAY MIGRATION SECTION START ---
      // Replace FirebaseFunctions.instance.httpsCallable(MonnifyConfig.fnInitPayment)
      final railwayBase = String.fromEnvironment('RAILWAY_FUNCTION_URL', defaultValue: 'https://regentspace-functions-production.up.railway.app');
      final uri = Uri.parse('$railwayBase/monnifyInitPayment');
      final res = await http.post(uri, headers: await _proxyHeaders(), body: jsonEncode(payload));
      _log('[Monnify] initPayment → ${res.statusCode} ${res.body}');
      if (res.statusCode != 200) throw Exception('Monnify initPayment failed ${res.statusCode}: ${res.body}');
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      monnifyRes = (body['responseBody'] as Map<String, dynamic>?) ?? body;
      // --- RAILWAY MIGRATION SECTION END ---
    }

    // Normalize response — expect {accountNumber, bankCode, bankName, ...}
    final accountNumber = monnifyRes['accountNumber'] ?? '';
    final bankCode = monnifyRes['bankCode'] ?? '';
    final bankName = monnifyRes['bankName'] ?? '';
    final description = monnifyRes['description'] ?? '';

    _log('[Monnify] initPayment → accountNumber=$accountNumber bank=$bankName-$bankCode');

    return {
      'accountNumber': accountNumber,
      'bankCode': bankCode,
      'bankName': bankName,
      'description': description,
      'transactionReference': transactionReference,
      'amount': amount,
      'currencyCode': currencyCode,
      'customerEmail': customerEmail,
      'customerName': customerName,
      'raw': monnifyRes,
      'createdAt': DateTime.now(),
    };
  }

  // CREATE RESERVED ACCOUNT — POST /api/v2/bank-transfer/reserved-accounts
  Future<Map<String, dynamic>> createReservedAccount({
    String? accountReference, // auto = REGENT_{uid}_{ts} if null
    String? accountName, // auto = username from Firestore if null
    String? customerEmail,
    String? customerName,
    String? bvn,
    String? nin,
    String currencyCode = 'NGN',
    String? contractCode, // overrides config
    bool getAllAvailableBanks = true,
    List<String> preferredBanks = const [],
    bool incomeSplitConfig = false,
  }) async {
    final cc = (contractCode ?? MonnifyConfig.contractCode).trim();
    if (MonnifyConfig.useDirect) {
      if (!MonnifyConfig.isConfigured && (contractCode == null || contractCode.isEmpty)) {
        await MonnifyConfig.ensureConfigured();
      }
      if (cc.isEmpty) {
        throw MonnifyException.local(
          operation: 'createReservedAccount',
          message: 'Monnify contractCode missing — doc config/monnify not found or empty. Ensure --dart-define MONNIFY_* are set or configure via Railway env vars.',
          requestContext: {'contractCode': cc},
        );
      }
    }

    // Monnify rejects blank accountName/customerEmail/customerName (400
    // "must not be blank"). Callers such as the manual create button in
    // finance.dart pass none of them, so fall back to the signed-in user —
    // the behaviour the parameter docs always promised.
    final currentUser = FirebaseAuth.instance.currentUser;
    final resolvedEmail = (customerEmail ?? '').trim().isNotEmpty
        ? customerEmail!.trim()
        : (currentUser?.email ?? '').trim();
    final emailPrefix = resolvedEmail.contains('@') ? resolvedEmail.split('@').first : '';
    final resolvedName = (customerName ?? '').trim().isNotEmpty
        ? customerName!.trim()
        : ((currentUser?.displayName ?? '').trim().isNotEmpty ? currentUser!.displayName!.trim() : emailPrefix);
    final resolvedAccountName = (accountName ?? '').trim().isNotEmpty ? accountName!.trim() : resolvedName;
    if (resolvedEmail.isEmpty || resolvedName.isEmpty || resolvedAccountName.isEmpty) {
      throw MonnifyException.local(
        operation: 'createReservedAccount',
        message: 'Missing customer email/name — sign in and complete your profile, then retry.',
        requestContext: {
          'customerEmail': resolvedEmail,
          'customerName': resolvedName,
          'accountName': resolvedAccountName,
        },
      );
    }

    final ref = (accountReference ?? 'REGENT_${DateTime.now().millisecondsSinceEpoch}').replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final payload = {
      'accountReference': ref,
      'accountName': resolvedAccountName,
      'currencyCode': currencyCode,
      'contractCode': cc,
      'customerEmail': resolvedEmail,
      'customerName': resolvedName,
      'getAllAvailableBanks': getAllAvailableBanks,
      if (bvn != null && bvn.isNotEmpty) 'bvn': bvn,
      if (nin != null && nin.isNotEmpty) 'nin': nin,
      if (!getAllAvailableBanks && preferredBanks.isNotEmpty) 'preferredBanks': preferredBanks,
    };

    _log('[Monnify] create payload $payload');
    Map<String, dynamic> monnifyRes;
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v2/bank-transfer/reserved-accounts');
      _log('[Monnify] POST $uri payload=${jsonEncode(payload)}');
      final res = await http.post(uri, headers: _bearerHeaders(token), body: jsonEncode(payload));
      _log('[Monnify] create $ref → ${res.statusCode} ${res.body}');
      if (res.statusCode == 400 && res.body.toLowerCase().contains('accountreference') && res.body.toLowerCase().contains('exist')) {
        _log('[Monnify] duplicate ref $ref — retrying with new timestamped ref');
        final retryRef = 'REGENT_${DateTime.now().millisecondsSinceEpoch}_R';
        final retryPayload = {...payload, 'accountReference': retryRef};
        _log('[Monnify] retry with $retryRef payload=${jsonEncode(retryPayload)}');
        final retryRes = await http.post(uri, headers: _bearerHeaders(token), body: jsonEncode(retryPayload));
        _log('[Monnify] retry $retryRef → ${retryRes.statusCode} ${retryRes.body}');
        if (retryRes.statusCode >= 200 && retryRes.statusCode < 300) {
          final retryDecoded = jsonDecode(retryRes.body) as Map<String, dynamic>;
          final retryBody = (retryDecoded['responseBody'] as Map?)?.cast<String, dynamic>() ?? retryDecoded;
          monnifyRes = retryBody;
          final accountsRetry = (monnifyRes['accounts'] as List?) ?? [];
          final primaryRetry = accountsRetry.isNotEmpty ? (accountsRetry.first as Map).cast<String, dynamic>() : <String, dynamic>{};
          return {
            'accountReference': monnifyRes['accountReference'] ?? retryRef,
            'accountName': monnifyRes['accountName'] ?? resolvedAccountName,
            'customerEmail': resolvedEmail,
            'customerName': resolvedName,
            'currencyCode': currencyCode,
            'contractCode': cc,
            'collectionChannel': monnifyRes['collectionChannel'] ?? 'RESERVED_ACCOUNT',
            'reservationReference': monnifyRes['reservationReference'] ?? '',
            'status': monnifyRes['status'] ?? 'ACTIVE',
            'accounts': accountsRetry,
            'primaryAccountNumber': primaryRetry['accountNumber'] ?? '',
            'primaryBankCode': primaryRetry['bankCode'] ?? '',
            'primaryBankName': primaryRetry['bankName'] ?? '',
            'bvn': bvn ?? '',
            'provider': 'monnify',
            'raw': monnifyRes,
            'createdAt': DateTime.now().toIso8601String(),
            'updatedAt': DateTime.now().toIso8601String(),
          };
        }
        throw MonnifyException.fromHttp(
          operation: 'createReservedAccount (retry)',
          endpoint: uri.toString(),
          monnifyEndpoint: 'POST /api/v2/bank-transfer/reserved-accounts',
          statusCode: retryRes.statusCode,
          body: retryRes.body,
          requestContext: retryPayload,
        );
      }
      if (res.statusCode == 422 && res.body.toLowerCase().contains('cannot reserve more than')) {
        _log('[Monnify] customer "$resolvedEmail already has reserved account — returning existing info from response');
        final decoded = jsonDecode(res.body) as Map<String, dynamic>;
        monnifyRes = (decoded['responseBody'] as Map?)?.cast<String, dynamic>() ?? decoded;
        return {
          'accountReference': monnifyRes['accountReference'] ?? ref,
          'accountName': monnifyRes['accountName'] ?? resolvedAccountName,
          'customerEmail': resolvedEmail,
          'customerName': resolvedName,
          'currencyCode': currencyCode,
          'contractCode': cc,
          'collectionChannel': monnifyRes['collectionChannel'] ?? 'RESERVED_ACCOUNT',
          'reservationReference': monnifyRes['reservationReference'] ?? '',
          'status': monnifyRes['status'] ?? 'ACTIVE',
          'accounts': (monnifyRes['accounts'] as List?) ?? [],
          'primaryAccountNumber': monnifyRes['primaryAccountNumber'] ?? '',
          'primaryBankCode': monnifyRes['primaryBankCode'] ?? '',
          'primaryBankName': monnifyRes['primaryBankName'] ?? '',
          'bvn': bvn ?? '',
          'provider': 'monnify',
          'raw': monnifyRes,
          'createdAt': DateTime.now().toIso8601String(),
          'updatedAt': DateTime.now().toIso8601String(),
        };
      }
      final decoded = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode < 200 || res.statusCode >= 300) {
        String? hint;
        if (res.statusCode == 401) hint = 'Sandbox keys only work with https://sandbox.monnify.com, live keys only with https://api.monnify.com. Check baseUrl matches where the apiKey/secretKey were copied from. Trim spaces.';
        if (res.statusCode == 400 && res.body.toLowerCase().contains('contract')) hint = 'contractCode may be invalid/empty. Copy it exactly from Monnify Dashboard → Settings → Contract Code, no spaces, from the same environment (sandbox/live) as baseUrl.';
        throw MonnifyException.fromHttp(
          operation: 'createReservedAccount',
          endpoint: uri.toString(),
          monnifyEndpoint: 'POST /api/v2/bank-transfer/reserved-accounts',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: payload,
          hint: hint,
        );
      }
      monnifyRes = (decoded['responseBody'] as Map?)?.cast<String, dynamic>() ?? decoded;
    } else {
      // --- RAILWAY MIGRATION SECTION START ---
      // Replace FirebaseFunctions.instance.httpsCallable(MonnifyConfig.fnCreateReservedAccount)
      final railwayBase = String.fromEnvironment('RAILWAY_FUNCTION_URL', defaultValue: 'https://regentspace-functions-production.up.railway.app');
      final uri = Uri.parse('$railwayBase/monnifyCreateReservedAccount');
      final res = await http.post(uri, headers: await _proxyHeaders(), body: jsonEncode(payload));
      _log('[Monnify] create $ref → ${res.statusCode} ${res.body}');
      if (res.statusCode < 200 || res.statusCode >= 300) {
        // Railway wraps any error thrown by the proxy function as HTTP 502
        // with body {"error":"Monnify 400: ..."}. MonnifyException.fromHttp
        // unwraps that so the real Monnify status/code/message (and a
        // copyable support report) reach the UI instead of an opaque 502.
        throw MonnifyException.fromHttp(
          operation: 'createReservedAccount',
          endpoint: uri.toString(),
          monnifyEndpoint: 'POST /api/v2/bank-transfer/reserved-accounts (via Railway proxy monnifyCreateReservedAccount)',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: payload,
        );
      }
      monnifyRes = jsonDecode(res.body)['responseBody'] as Map? ?? jsonDecode(res.body);
    }
    // --- RAILWAY MIGRATION SECTION END ---

    // Normalize — Monnify may return accounts: [{bankCode,bankName,accountNumber,...}]
    final accounts = (monnifyRes['accounts'] as List?) ?? [];
    final primaryAccount = accounts.isNotEmpty ? (accounts.first as Map).cast<String, dynamic>() : <String, dynamic>{};

    return {
      'accountReference': monnifyRes['accountReference'] ?? ref,
      'accountName': monnifyRes['accountName'] ?? resolvedAccountName,
      'customerEmail': resolvedEmail,
      'customerName': resolvedName,
      'currencyCode': currencyCode,
      'contractCode': cc,
      'collectionChannel': monnifyRes['collectionChannel'] ?? 'RESERVED_ACCOUNT',
      'reservationReference': monnifyRes['reservationReference'] ?? '',
      'status': monnifyRes['status'] ?? 'ACTIVE',
      'accounts': accounts, // all bank options
      'primaryAccountNumber': primaryAccount['accountNumber'] ?? '',
      'primaryBankCode': primaryAccount['bankCode'] ?? '',
      'primaryBankName': primaryAccount['bankName'] ?? '',
      'bvn': bvn ?? '',
      'provider': 'monnify',
      'raw': monnifyRes,
      'createdAt': DateTime.now().toIso8601String(),
      'updatedAt': DateTime.now().toIso8601String(),
    };
  }

  // LIST USER'S RESERVED ACCOUNTS — app manages its own cache / persistence.
  // Returns empty stream if no accounts found — app can add its own persistence.
  Stream<dynamic> watchUserAccounts(String uid) => const Stream.empty();

  Future<dynamic> getUserAccountsOnce(String uid) async => [];

  Future<double> getReservedAccountBalance(String accountReference) async {
    // Firestore-backed balance tracking removed — app must manage its own persistence.
    throw UnimplementedError('getReservedAccountBalance: app must manage its own balance persistence. '
    'See: migrate Firebase Firestore usage to app-layer persistence.');
  }

  // ---------------------------------------------------------------------------
  // GET AVAILABLE BANKS FROM MONNIFY
  // ---------------------------------------------------------------------------
  /// Monnify banks payloads arrive in several shapes depending on the path:
  /// direct API → `{"responseBody":{"content":[...]}}`, Railway proxy →
  /// bare `[...]` (the proxy returns `responseBody` unwrapped). Accept all
  /// of them instead of casting the body to a Map (which threw on the
  /// proxy's bare-array response).
  List<Map<String, dynamic>> _parseBankList(dynamic decoded) {
    dynamic list;
    if (decoded is List) {
      list = decoded;
    } else if (decoded is Map) {
      final responseBody = decoded['responseBody'];
      if (responseBody is List) {
        list = responseBody;
      } else if (responseBody is Map) {
        list = responseBody['content'];
      }
      list ??= decoded['content'];
    }
    if (list is! List) return [];
    return list.whereType<Map>().map((entry) => entry.cast<String, dynamic>()).toList();
  }

  Future<List<Map<String, dynamic>>> getBanks() async {
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v1/bank-transfer/banks');
      final res = await http.get(uri, headers: _bearerHeaders(token));
      if (res.statusCode != 200) throw Exception('Monnify getBanks ${res.statusCode}: ${res.body}');
      return _parseBankList(jsonDecode(res.body));
    } else {
      // --- RAILWAY MIGRATION SECTION START ---
      // Replace FirebaseFunctions.instance.httpsCallable(MonnifyConfig.fnGetBanks)
      final railwayBase = String.fromEnvironment('RAILWAY_FUNCTION_URL', defaultValue: 'https://regentspace-functions-production.up.railway.app');
      final uri = Uri.parse('$railwayBase/monnifyGetBanks');
      final res = await http.get(uri, headers: await _proxyHeaders());
      _log('[Monnify] getBanks → ${res.statusCode} ${res.body.length > 500 ? '${res.body.substring(0, 500)}…' : res.body}');
      if (res.statusCode != 200) throw Exception('Monnify getBanks failed ${res.statusCode}: ${res.body}');
      return _parseBankList(jsonDecode(res.body));
      // --- RAILWAY MIGRATION SECTION END ---
    }
  }

  // Other Monnify bindings — keep Firebase as cache

  // DISBURSEMENT — POST /api/v2/disbursements/single  (requires Monnify disbursement wallet funding)
  Future<Map<String, dynamic>> singleTransfer({
    required double amount,
    required String destinationBankCode,
    required String destinationAccountNumber,
    required String destinationAccountName,
    String currency = 'NGN',
    String? narration,
    String? reference, // auto if null
  }) async {
    final ref = reference ?? 'REGENT_DISB_${DateTime.now().millisecondsSinceEpoch}';
    final payload = {
      'amount': amount,
      'reference': ref,
      'narration': narration ?? 'Regentspace disbursement',
      'destinationBankCode': destinationBankCode,
      'destinationAccountNumber': destinationAccountNumber,
      'destinationAccountName': destinationAccountName,
      'currency': currency,
      'sourceAccountNumber': '', // uses Monnify wallet configured for contract
    };
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v2/disbursements/single');
      final res = await http.post(uri, headers: _bearerHeaders(token), body: jsonEncode(payload));
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode < 200 || res.statusCode >= 300) throw Exception('Disburse failed: ${res.body}');
      return (body['responseBody'] as Map?)?.cast<String, dynamic>() ?? body;
    } else {
      // --- RAILWAY MIGRATION SECTION START ///
      final railwayBase = String.fromEnvironment('RAILWAY_FUNCTION_URL', defaultValue: 'https://regentspace-functions-production.up.railway.app');
      final uri = Uri.parse('$railwayBase/monnifyDisburse');
      final res = await http.post(uri, headers: await _proxyHeaders(), body: jsonEncode(payload));
      _log('[Monnify] disburse → ${res.statusCode} ${res.body}');
      if (res.statusCode < 200 || res.statusCode >= 300) throw Exception('Monnify disburse failed ${res.statusCode}: ${res.body}');
      return jsonDecode(res.body)['responseBody'] as Map? ?? jsonDecode(res.body);
      // --- RAILWAY MIGRATION SECTION END ///
    }
  }

  // Webhook helper — call from Railway Functions after signature verification.
  // App must provide its own persistence. Firestore dependency removed.
  static Future<void> handleWebhookEvent(Map<String, dynamic> event) async {
    throw UnimplementedError('handleWebhookEvent: app must provide its own webhook persistence. '
    'See: migrate Firebase Firestore usage to app-layer persistence.');
  }
}