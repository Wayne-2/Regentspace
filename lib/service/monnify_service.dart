import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'app_notifications.dart';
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
    //
    // Name enquiry: the name a payer sees in their bank app when entering
    // this account number is the `accountName` sent at creation. Prefer
    // the user's stored profile name (username/displayName in Firestore)
    // over the auth displayName, and only fall back to the email prefix
    // when no real name exists — otherwise payers see "MONNIFY/…" or a
    // meaningless prefix instead of the person's name.
    final currentUser = FirebaseAuth.instance.currentUser;
    final resolvedEmail = (customerEmail ?? '').trim().isNotEmpty
        ? customerEmail!.trim()
        : (currentUser?.email ?? '').trim();
    final emailPrefix = resolvedEmail.contains('@') ? resolvedEmail.split('@').first : '';
    String profileName = '';
    if ((customerName ?? '').trim().isEmpty && currentUser != null) {
      try {
        final snap = await FirebaseFirestore.instance.collection('users').doc(currentUser.uid).get();
        final data = snap.data() ?? {};
        profileName = ((data['username'] ?? data['displayName'] ?? '') as String).trim();
      } catch (_) {}
    }
    final resolvedName = (customerName ?? '').trim().isNotEmpty
        ? customerName!.trim()
        : (profileName.isNotEmpty
            ? profileName
            : ((currentUser?.displayName ?? '').trim().isNotEmpty ? currentUser!.displayName!.trim() : emailPrefix));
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

    // Idempotency: never create a second account when one already exists
    // for this user (Monnify allows only one active reserved account per
    // customer email). Returns the persisted doc in the same shape.
    final existingAccount = await _findExistingAccount();
    if (existingAccount != null) {
      _log('[Monnify] existing reserved account found — skipping creation: ${existingAccount['accountReference']}');
      return existingAccount;
    }

    // Deterministic per-user reference: retries/reinstalls reuse the same
    // reference, so an account that exists at Monnify but not yet in
    // Firestore can be fetched back automatically (GET by reference) —
    // no manual "recover by ID" step for the user.
    final derivedRef = _derivedReference(currentUser?.uid ?? '');
    final ref = (accountReference ?? derivedRef).replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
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
          final result = {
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
          await _persistReservedAccount(result);
          return result;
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
        _log('[Monnify] customer "$resolvedEmail" already has a reserved account — fetching it back by deterministic reference');
        final recovered = await _tryRecoverDerived();
        if (recovered != null) return recovered;
        throw MonnifyException.fromHttp(
          operation: 'createReservedAccount',
          endpoint: uri.toString(),
          monnifyEndpoint: 'POST /api/v2/bank-transfer/reserved-accounts',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: payload,
        );
      }
      final decoded = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode < 200 || res.statusCode >= 300) {
        String? hint;
        if (res.statusCode == 401) hint = 'Sandbox keys only work with https://sandbox.monnify.com, live keys only with https://api.monnify.com. Check baseUrl matches where the apiKey/secretKey were copied from. Trim spaces.';
        if (res.statusCode == 400 && res.body.toLowerCase().contains('contract')) hint = 'contractCode may be invalid/empty. Copy it exactly from Monnify Dashboard → Settings → Contract Code, no spaces, from the same environment (sandbox/live) as baseUrl.';
        if (res.statusCode == 422) {
          final recovered = await _tryRecoverDerived();
          if (recovered != null) return recovered;
        }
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
        if (res.statusCode == 409 ||
            res.statusCode == 422 ||
            res.body.contains('cannot reserve more than')) {
          final recovered = await _tryRecoverDerived();
          if (recovered != null) return recovered;
        }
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

    final result = {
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
    await _persistReservedAccount(result);
    return result;
  }

  /// Retrieve an already-created reserved account from Monnify by its
  /// accountReference and persist it locally (recovery path for accounts
  /// created before local persistence existed, or after a reinstall).
  /// The reference is shown in the Monnify dashboard per customer.
  Future<Map<String, dynamic>> recoverReservedAccountByReference(String reference) async {
    final ref = reference.trim();
    if (ref.isEmpty) {
      throw MonnifyException.local(
        operation: 'recoverReservedAccountByReference',
        message: 'Account reference is empty.',
        requestContext: {'accountReference': ref},
      );
    }
    Map<String, dynamic> monnifyRes;
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v2/bank-transfer/reserved-accounts/${Uri.encodeComponent(ref)}');
      final res = await http.get(uri, headers: _bearerHeaders(token));
      _log('[Monnify] recover $ref → ${res.statusCode} ${res.body}');
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw MonnifyException.fromHttp(
          operation: 'recoverReservedAccountByReference',
          endpoint: uri.toString(),
          monnifyEndpoint: 'GET /api/v2/bank-transfer/reserved-accounts/{accountReference}',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: {'accountReference': ref},
        );
      }
      final decoded = jsonDecode(res.body) as Map<String, dynamic>;
      monnifyRes = (decoded['responseBody'] as Map?)?.cast<String, dynamic>() ?? decoded;
    } else {
      final railwayBase = String.fromEnvironment('RAILWAY_FUNCTION_URL', defaultValue: 'https://regentspace-functions-production.up.railway.app');
      final uri = Uri.parse('$railwayBase/monnifyGetReservedAccount');
      final res = await http.post(uri, headers: await _proxyHeaders(), body: jsonEncode({'reference': ref}));
      _log('[Monnify] recover $ref → ${res.statusCode} ${res.body}');
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw MonnifyException.fromHttp(
          operation: 'recoverReservedAccountByReference',
          endpoint: uri.toString(),
          monnifyEndpoint: 'GET /api/v2/bank-transfer/reserved-accounts/{accountReference} (via Railway proxy monnifyGetReservedAccount)',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: {'accountReference': ref},
        );
      }
      final decoded = jsonDecode(res.body);
      final decodedMap = decoded is Map ? Map<String, dynamic>.from(decoded) : <String, dynamic>{};
      final body = decodedMap['responseBody'];
      monnifyRes = body is Map ? Map<String, dynamic>.from(body) : decodedMap;
    }

    final accounts = (monnifyRes['accounts'] as List?) ?? [];
    final primary = accounts.isNotEmpty && accounts.first is Map
        ? (accounts.first as Map).cast<String, dynamic>()
        : <String, dynamic>{};
    final result = <String, dynamic>{
      'accountReference': monnifyRes['accountReference'] ?? ref,
      'accountName': monnifyRes['accountName'] ?? '',
      'customerEmail': monnifyRes['customerEmail'] ?? '',
      'customerName': monnifyRes['customerName'] ?? '',
      'currencyCode': monnifyRes['currencyCode'] ?? 'NGN',
      'contractCode': monnifyRes['contractCode'] ?? '',
      'collectionChannel': monnifyRes['collectionChannel'] ?? 'RESERVED_ACCOUNT',
      'reservationReference': monnifyRes['reservationReference'] ?? '',
      'status': monnifyRes['status'] ?? 'ACTIVE',
      'accounts': accounts,
      'primaryAccountNumber': monnifyRes['primaryAccountNumber'] ?? primary['accountNumber'] ?? '',
      'primaryBankCode': monnifyRes['primaryBankCode'] ?? primary['bankCode'] ?? '',
      'primaryBankName': monnifyRes['primaryBankName'] ?? primary['bankName'] ?? '',
      'bvn': monnifyRes['bvn'] ?? '',
      'provider': 'monnify',
      'raw': monnifyRes,
    };
    await _persistReservedAccount(result);
    return result;
  }

  /// True when [name] looks like a truncated/default enquiry name
  /// (short initials-like values such as "INN") rather than a real name.
  static bool isTruncatedAccountName(String? name) {
    final n = (name ?? '').trim();
    if (n.isEmpty) return true;
    if (n.length <= 4 && !n.contains(' ')) return true;
    return false;
  }

  /// Fix the name-enquiry display name for an existing reserved account
  /// via Monnify's KYC-info update endpoint, then re-persist locally.
  /// Displayed to payers as `MFY/<accountName>` in their bank apps.
  Future<Map<String, dynamic>> updateAccountName(
    String reference,
    String newAccountName,
  ) async {
    final ref = reference.trim();
    final name = newAccountName.trim();
    if (ref.isEmpty || name.isEmpty) {
      throw MonnifyException.local(
        operation: 'updateAccountName',
        message: 'Account reference and name are required.',
        requestContext: {'accountReference': ref, 'accountName': name},
      );
    }
    Map<String, dynamic> monnifyRes;
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v1/bank-transfer/reserved-accounts/${Uri.encodeComponent(ref)}/kyc-info');
      final res = await http.put(
        uri,
        headers: _bearerHeaders(token),
        body: jsonEncode({'accountName': name}),
      );
      _log('[Monnify] rename $ref → ${res.statusCode} ${res.body}');
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw MonnifyException.fromHttp(
          operation: 'updateAccountName',
          endpoint: uri.toString(),
          monnifyEndpoint: 'PUT /api/v1/bank-transfer/reserved-accounts/{accountReference}/kyc-info',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: {'accountReference': ref, 'accountName': name},
        );
      }
      final decoded = jsonDecode(res.body) as Map<String, dynamic>;
      monnifyRes = (decoded['responseBody'] as Map?)?.cast<String, dynamic>() ?? decoded;
    } else {
      final railwayBase = String.fromEnvironment('RAILWAY_FUNCTION_URL', defaultValue: 'https://regentspace-functions-production.up.railway.app');
      final uri = Uri.parse('$railwayBase/monnifyUpdateReservedAccountName');
      final res = await http.post(
        uri,
        headers: await _proxyHeaders(),
        body: jsonEncode({'reference': ref, 'accountName': name}),
      );
      _log('[Monnify] rename $ref → ${res.statusCode} ${res.body}');
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw MonnifyException.fromHttp(
          operation: 'updateAccountName',
          endpoint: uri.toString(),
          monnifyEndpoint: 'PUT /api/v1/bank-transfer/reserved-accounts/{accountReference}/kyc-info (via Railway proxy monnifyUpdateReservedAccountName)',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: {'accountReference': ref, 'accountName': name},
        );
      }
      final decoded = jsonDecode(res.body);
      final decodedMap = decoded is Map ? Map<String, dynamic>.from(decoded) : <String, dynamic>{};
      final body = decodedMap['responseBody'];
      monnifyRes = body is Map ? Map<String, dynamic>.from(body) : decodedMap;
    }

    // Re-fetch authoritative details (KYC response may echo only partial
    // fields), then persist so every local copy shows the fixed name.
    Map<String, dynamic> full;
    try {
      full = await recoverReservedAccountByReference(ref);
    } catch (_) {
      full = {
        ...monnifyRes,
        'accountReference': monnifyRes['accountReference'] ?? ref,
        'accountName': monnifyRes['accountName'] ?? name,
        'accounts': monnifyRes['accounts'] ?? const [],
      };
      await _persistReservedAccount(full);
    }
    return full;
  }

  /// Self-heal a truncated enquiry name: if the persisted accountName
  /// looks truncated, rename it to the user's profile name. Returns the
  /// (possibly updated) account, or null when nothing to do / fails.
  Future<Map<String, dynamic>?> ensureDisplayName() async {
    final existing = await _findExistingAccount();
    if (existing == null) return null;
    final current = (existing['accountName'] ?? '').toString().trim();
    if (!isTruncatedAccountName(current)) return existing;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return existing;
    String profileName = '';
    try {
      final snap = await FirebaseFirestore.instance.collection('users').doc(uid).get();
      final data = snap.data() ?? {};
      profileName = ((data['username'] ?? data['displayName'] ?? '') as String).trim();
    } catch (_) {}
    final user = FirebaseAuth.instance.currentUser;
    final desired = profileName.isNotEmpty
        ? profileName
        : ((user?.displayName ?? '').trim().isNotEmpty ? user!.displayName!.trim() : '');
    if (desired.isEmpty || desired == current) return existing;
    final ref = (existing['accountReference'] ?? '').toString().trim();
    if (ref.isEmpty) return existing;
    try {
      return await updateAccountName(ref, desired);
    } catch (e) {
      debugPrint('[Monnify] ensureDisplayName failed:\n${monnifySupportReportFor(e)}');
      return existing;
    }
  }

  // ─── Persistence ────────────────────────────────────────────────────────
  // Readers (dashboard/finance/balance/withdraw) all consume:
  //   users/{uid}.primaryVirtualAccount {accountReference, accountNumber, bankName, accountName}
  //   monnify_reserved_accounts/{ref}     {totalReceived, totalWithdrawn, uid, …}
  //   users/{uid}/monnifyAccounts/{ref}   full account doc
  // These were never written after the Railway migration stripped local
  // persistence — accounts existed at Monnify but the app stayed on
  // "Setting up…". _persistReservedAccount restores the writes.

  CollectionReference<Map<String, dynamic>> _userAccountsCol(String uid) =>
      FirebaseFirestore.instance.collection('users').doc(uid).collection('monnifyAccounts');

  /// Deterministic per-user accountReference. Same user → same reference
  /// across retries/reinstalls, which makes automatic retrieval possible:
  /// Monnify has no list-by-email endpoint, only GET by reference.
  static String _derivedReference(String uid) =>
      'REGENT_${uid.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}';

  /// Best-effort fetch of this user's account from Monnify by deterministic
  /// reference (persists on success). Null when not found/unreachable.
  Future<Map<String, dynamic>?> _tryRecoverDerived() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null || uid.isEmpty) return null;
    try {
      return await recoverReservedAccountByReference(_derivedReference(uid));
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> _findExistingAccount() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return null;
    try {
      final userSnap = await FirebaseFirestore.instance.collection('users').doc(uid).get();
      final primary = userSnap.data()?['primaryVirtualAccount'] as Map<String, dynamic>?;
      final ref = (primary?['accountReference'] as String?)?.trim() ?? '';
      if (ref.isNotEmpty) {
        final snap = await _userAccountsCol(uid).doc(ref).get();
        final data = snap.data();
        if (data != null) return Map<String, dynamic>.from(data);
        // Primary pointer exists but subcollection doc missing (legacy
        // partial state): synthesize the return shape from the pointer +
        // mirror doc if present.
        final mirror = await FirebaseFirestore.instance.collection('monnify_reserved_accounts').doc(ref).get();
        final mirrorData = mirror.data();
        if (mirrorData != null) return Map<String, dynamic>.from(mirrorData);
        return {
          'accountReference': ref,
          'accountNumber': primary?['accountNumber'] ?? '',
          'primaryAccountNumber': primary?['accountNumber'] ?? '',
          'bankCode': primary?['bankCode'] ?? '',
          'primaryBankCode': primary?['bankCode'] ?? '',
          'bankName': primary?['bankName'] ?? '',
          'primaryBankName': primary?['bankName'] ?? '',
          'accountName': primary?['accountName'] ?? '',
          'accounts': const [],
          'status': 'ACTIVE',
          'provider': 'monnify',
        };
      }
      final anySnap = await _userAccountsCol(uid).limit(1).get();
      if (anySnap.docs.isNotEmpty) {
        return Map<String, dynamic>.from(anySnap.docs.first.data());
      }
      // Firestore has nothing (account created before persistence existed,
      // or after a reinstall): fetch it from Monnify by the deterministic
      // per-user reference and persist it — fully automatic recovery.
      try {
        final recovered = await recoverReservedAccountByReference(_derivedReference(uid));
        return recovered;
      } catch (_) {
        // Not created at Monnify yet (or unreachable) — caller proceeds
        // to create it with the same deterministic reference.
      }
    } catch (e) {
      _log('[Monnify] existing-account check failed (proceeding to create): $e');
    }
    return null;
  }

  Future<void> _persistReservedAccount(Map<String, dynamic> doc) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final ref = (doc['accountReference'] as String?)?.trim() ?? '';
    if (uid == null || uid.isEmpty || ref.isEmpty) return;
    Future<void> writeOnce() async {
      final db = FirebaseFirestore.instance;
      final mirrorRef = db.collection('monnify_reserved_accounts').doc(ref);
      final existingMirror = await mirrorRef.get();
      final isNew = !existingMirror.exists;

      final accounts = (doc['accounts'] as List?) ?? [];
      final primaryAcct = accounts.isNotEmpty && accounts.first is Map
          ? (accounts.first as Map).cast<String, dynamic>()
          : <String, dynamic>{};
      final accountNumber = (doc['primaryAccountNumber'] ?? primaryAcct['accountNumber'] ?? '').toString();
      final bankCode = (doc['primaryBankCode'] ?? primaryAcct['bankCode'] ?? '').toString();
      final bankName = (doc['primaryBankName'] ?? primaryAcct['bankName'] ?? '').toString();

      final stored = <String, dynamic>{
        'accountReference': ref,
        'accountName': doc['accountName'] ?? '',
        'customerEmail': doc['customerEmail'] ?? '',
        'customerName': doc['customerName'] ?? '',
        'currencyCode': doc['currencyCode'] ?? 'NGN',
        'contractCode': doc['contractCode'] ?? '',
        'collectionChannel': doc['collectionChannel'] ?? 'RESERVED_ACCOUNT',
        'reservationReference': doc['reservationReference'] ?? '',
        'status': doc['status'] ?? 'ACTIVE',
        'accounts': accounts,
        'primaryAccountNumber': accountNumber,
        'primaryBankCode': bankCode,
        'primaryBankName': bankName,
        'bvn': doc['bvn'] ?? '',
        'provider': 'monnify',
        'uid': uid,
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (isNew) {
        stored['totalReceived'] = 0;
        stored['totalWithdrawn'] = 0;
        stored['createdAt'] = FieldValue.serverTimestamp();
      }

      final batch = db.batch();
      batch.set(_userAccountsCol(uid).doc(ref), stored, SetOptions(merge: true));
      batch.set(mirrorRef, stored, SetOptions(merge: true));
      batch.set(db.collection('users').doc(uid), {
        'primaryVirtualAccount': {
          'accountReference': ref,
          'accountNumber': accountNumber,
          'bankCode': bankCode,
          'bankName': bankName,
          'accountName': doc['accountName'] ?? '',
          if (isNew) 'balance': 0,
        },
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      await batch.commit();
      _log('[Monnify] persisted reserved account $ref for $uid (new=$isNew)');
      // Notify exactly once when an account first becomes active
      // in the app — single choke point covering manual create, deferred
      // post-verification create, Google signup, and auto-recovery.
      if (isNew) {
        try {
          await AppNotifications.virtualAccountCreated(
            bankName: bankName.isNotEmpty ? bankName : 'Monnify',
            accountNumber: accountNumber,
          );
        } catch (_) {}
      }
    }

    try {
      await writeOnce();
    } catch (e) {
      debugPrint('[Monnify] persist failed for $ref: $e — retrying once');
      try {
        await writeOnce();
      } catch (e2) {
        // Non-fatal: the account exists at Monnify under $ref and the
        // caller still gets success; the next create attempt
        // auto-recovers it by deterministic reference (see
        // _findExistingAccount) and re-persists. Never fail a successful
        // Monnify creation on local persistence.
        debugPrint('[Monnify] persist retry failed for $ref: $e2');
      }
    }
  }

  // LIST USER'S RESERVED ACCOUNTS — persisted by _persistReservedAccount.
  Stream<dynamic> watchUserAccounts(String uid) => _userAccountsCol(uid)
      .snapshots()
      .map((snap) => snap.docs.map((d) => d.data()).toList());

  Future<dynamic> getUserAccountsOnce(String uid) async {
    try {
      final snap = await _userAccountsCol(uid).limit(5).get();
      return snap.docs.map((d) => d.data()).toList();
    } catch (_) {
      return [];
    }
  }

  /// Net available balance (totalReceived − totalWithdrawn) from the
  /// Firestore mirror, fetched from the server. The mirror is updated by
  /// the Monnify webhook (Railway proxy persists transactions), so this is
  /// the same source the dashboard/finance streams render — calling it
  /// after a forced server fetch is what makes pull-to-refresh current.
  Future<double> getReservedAccountBalance(String accountReference) async {
    if (accountReference.trim().isEmpty) return 0;
    final snap = await FirebaseFirestore.instance
        .collection('monnify_reserved_accounts')
        .doc(accountReference.trim())
        .get(const GetOptions(source: Source.server));
    final data = snap.data();
    if (data == null) return 0;
    final received = (data['totalReceived'] as num?)?.toDouble() ?? 0;
    final withdrawn = (data['totalWithdrawn'] as num?)?.toDouble() ?? 0;
    final net = received - withdrawn;
    return net < 0 ? 0 : net;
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
  // Production webhooks land on the Railway proxy (which persists +
  // credits wallets server-side); this client-side fallback mirrors that
  // behavior for direct-mode/testing: idempotent transaction record,
  // mirror increment, and spendable-wallet credit when the owner is known.
  static Future<void> handleWebhookEvent(Map<String, dynamic> event) async {
    try {
      final data = (event['eventData'] as Map?)?.cast<String, dynamic>() ?? event;
      final ref = (data['accountReference'] ??
              (data['destinationAccountInformation'] as Map?)?['accountReference'] ??
              '')
          .toString();
      final txRef = (data['transactionReference'] ??
              data['paymentReference'] ??
              DateTime.now().millisecondsSinceEpoch.toString())
          .toString();
      final amt = (data['amountPaid'] as num?)?.toDouble() ?? 0;
      final db = FirebaseFirestore.instance;
      final txDoc = db.collection('monnify_transactions').doc(txRef);
      final already = (await txDoc.get()).exists;
      await txDoc.set({
        'accountReference': ref,
        'transactionReference': txRef,
        'amountPaid': amt,
        'totalPayable': data['totalPayable'],
        'paidOn': data['paidOn'] ?? FieldValue.serverTimestamp(),
        'paymentStatus': data['paymentStatus'] ?? 'PAID',
        'raw': event,
        'createdAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      if (ref.isNotEmpty && !already && amt > 0) {
        await db.collection('monnify_reserved_accounts').doc(ref).set({
          'totalReceived': FieldValue.increment(amt),
          'lastPaymentAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
        final mirror = await db.collection('monnify_reserved_accounts').doc(ref).get();
        final ownerUid = (mirror.data()?['uid'] as String?)?.trim() ?? '';
        if (ownerUid.isNotEmpty) {
          await _creditWalletLedger(ownerUid, amt, txRef);
        }
      } else if (already) {
        debugPrint('[Monnify webhook] duplicate $txRef ignored');
      }
    } catch (e) {
      debugPrint('[Monnify webhook] save failed: $e');
    }
  }

  /// Append an idempotent wallet-funding credit to users/{uid}.ledger.
  static Future<void> _creditWalletLedger(String uid, double amountNaira, String txRef) async {
    if (uid.isEmpty || amountNaira <= 0) return;
    final db = FirebaseFirestore.instance;
    final doc = db.collection('users').doc(uid);
    final snap = await doc.get();
    final ledger = (snap.data()?['ledger'] as List?) ?? [];
    double balance = 0;
    var already = false;
    for (final e in ledger) {
      if (e is! Map) continue;
      final type = (e['transactionType'] ?? '').toString().toLowerCase();
      final amt = (e['amount'] as num?)?.toDouble() ?? 0;
      if (type == 'credit' || type == 'refund') balance += amt;
      if (type == 'debit') balance -= amt;
      if (type == 'credit' && e['relatedReference']?.toString() == txRef) already = true;
    }
    if (already) return;
    await doc.set({
      'ledger': FieldValue.arrayUnion([
        {
          'transactionType': 'credit',
          'amount': amountNaira,
          'previousBalance': balance,
          'newBalance': balance + amountNaira,
          'relatedReference': txRef,
          'transactionTypeDisplay': 'Wallet Funding',
          'recordedAt': FieldValue.serverTimestamp(),
        },
      ]),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }
}