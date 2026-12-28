import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'app_notifications.dart';
import 'app_tenant.dart';
import 'monnify_config.dart';
import 'monnify_error.dart';
import 'user_repository.dart';

void _log(Object? message) {
  if (kDebugMode) debugPrint('$message');
}

/// Monnify + Firebase — single place for virtual accounts & disbursements.
/// All Firestore writes scoped via AppTenant for multi-tenant isolation.
///
/// Pattern (parity with the main RegentSpace app):
/// app → (MonnifyConfig.useDirect ? Monnify REST directly : Railway Functions
/// HTTP proxy, which holds the secrets + merchant BVN) → Monnify API.
/// Errors are structured [MonnifyException]s (see monnify_error.dart) with a
/// sanitized supportReport; never raw Exceptions with credential payloads.
class MonnifyService {
  MonnifyService._();
  static final MonnifyService instance = MonnifyService._();

  String? _cachedToken;
  DateTime? _tokenExpiry;

  AppTenant get _tenant => AppTenant.current;

  Future<String> _getAccessToken() async {
    if (_cachedToken != null && _tokenExpiry != null && DateTime.now().isBefore(_tokenExpiry!)) {
      return _cachedToken!;
    }
    MonnifyConfig.assertConfigured();
    if (!MonnifyConfig.isConfigured) {
      throw Exception('Monnify NOT configured — ${MonnifyConfig.debugStatus}');
    }
    final basic = base64Encode(utf8.encode('${MonnifyConfig.apiKey}:${MonnifyConfig.secretKey}'));
    final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v1/auth/login');
    _log('[Monnify] POST $uri');
    final res = await http.post(uri, headers: {'Authorization': 'Basic $basic'});
    _log('[Monnify] auth status ${res.statusCode}');
    if (res.statusCode != 200) throw Exception('Monnify auth failed ${res.statusCode}: ${res.body}');
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    final token = (body['responseBody']?['accessToken'] ?? body['accessToken']) as String?;
    if (token == null || token.isEmpty) throw Exception('No accessToken in response: ${res.body}');
    _cachedToken = token;
    _tokenExpiry = DateTime.now().add(const Duration(minutes: 50));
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

  String get _railwayBase => String.fromEnvironment(
        'RAILWAY_FUNCTION_URL',
        defaultValue: 'https://regentspace-functions-production.up.railway.app',
      );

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
    String? contractCode,
  }) async {
    final cc = (contractCode ?? MonnifyConfig.contractCode).trim();
    if (MonnifyConfig.useDirect && cc.isEmpty) {
      throw MonnifyException.local(
        operation: 'initTransaction',
        message: 'Monnify contractCode missing — same resolution as createReservedAccount',
        requestContext: {'contractCode': cc},
      );
    }
    final payload = <String, dynamic>{
      'amount': amount,
      'currencyCode': currencyCode,
      'contractCode': cc,
      'customerEmail': customerEmail,
      'customerName': customerName,
      'paymentMethods': paymentMethods,
      if (redirectUrl != null && redirectUrl.isNotEmpty) 'redirectUrl': redirectUrl,
    };
    Map<String, dynamic> monnifyRes;
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v1/merchant/transactions/init-transaction');
      final res = await http.post(uri, headers: _bearerHeaders(token), body: jsonEncode(payload));
      _log('[Monnify] initTransaction → ${res.statusCode} ${res.body}');
      if (res.statusCode != 200) {
        throw MonnifyException.fromHttp(
          operation: 'initTransaction',
          endpoint: uri.toString(),
          monnifyEndpoint: 'POST /api/v1/merchant/transactions/init-transaction',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: payload,
        );
      }
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      monnifyRes = (body['responseBody'] as Map?)?.cast<String, dynamic>() ?? body;
    } else {
      final uri = Uri.parse('$_railwayBase/monnifyInitTransaction');
      final res = await http.post(uri, headers: await _proxyHeaders(), body: jsonEncode(payload));
      _log('[Monnify] initTransaction → ${res.statusCode} ${res.body}');
      if (res.statusCode != 200) {
        throw MonnifyException.fromHttp(
          operation: 'initTransaction',
          endpoint: uri.toString(),
          monnifyEndpoint: 'POST /api/v1/merchant/transactions/init-transaction (via Railway proxy monnifyInitTransaction)',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: payload,
        );
      }
      final decoded = jsonDecode(res.body);
      final decodedMap = decoded is Map ? Map<String, dynamic>.from(decoded) : <String, dynamic>{};
      final body = decodedMap['responseBody'];
      monnifyRes = body is Map ? Map<String, dynamic>.from(body) : decodedMap;
    }
    return {
      'checkoutUrl': monnifyRes['checkoutUrl'] ?? '',
      'paymentReference': monnifyRes['paymentReference'] ?? '',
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
    String? contractCode,
  }) async {
    final cc = (contractCode ?? MonnifyConfig.contractCode).trim();
    if (MonnifyConfig.useDirect && cc.isEmpty) {
      throw MonnifyException.local(
        operation: 'initPayment',
        message: 'Monnify contractCode missing',
        requestContext: {'contractCode': cc},
      );
    }
    final payload = <String, dynamic>{
      'transactionReference': transactionReference,
      'amount': amount,
      'currencyCode': currencyCode,
      'customerEmail': customerEmail,
      'customerName': customerName,
    };
    Map<String, dynamic> monnifyRes;
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v1/merchant/bank-transfer/init-payment');
      final res = await http.post(uri, headers: _bearerHeaders(token), body: jsonEncode(payload));
      _log('[Monnify] initPayment → ${res.statusCode} ${res.body}');
      if (res.statusCode != 200) {
        throw MonnifyException.fromHttp(
          operation: 'initPayment',
          endpoint: uri.toString(),
          monnifyEndpoint: 'POST /api/v1/merchant/bank-transfer/init-payment',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: payload,
        );
      }
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      monnifyRes = (body['responseBody'] as Map?)?.cast<String, dynamic>() ?? body;
    } else {
      final uri = Uri.parse('$_railwayBase/monnifyInitPayment');
      final res = await http.post(uri, headers: await _proxyHeaders(), body: jsonEncode(payload));
      _log('[Monnify] initPayment → ${res.statusCode} ${res.body}');
      if (res.statusCode != 200) {
        throw MonnifyException.fromHttp(
          operation: 'initPayment',
          endpoint: uri.toString(),
          monnifyEndpoint: 'POST /api/v1/merchant/bank-transfer/init-payment (via Railway proxy monnifyInitPayment)',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: payload,
        );
      }
      final decoded = jsonDecode(res.body);
      final decodedMap = decoded is Map ? Map<String, dynamic>.from(decoded) : <String, dynamic>{};
      final body = decodedMap['responseBody'];
      monnifyRes = body is Map ? Map<String, dynamic>.from(body) : decodedMap;
    }
    return {
      'accountNumber': monnifyRes['accountNumber'] ?? '',
      'bankCode': monnifyRes['bankCode'] ?? '',
      'bankName': monnifyRes['bankName'] ?? '',
      'description': monnifyRes['description'] ?? '',
      'transactionReference': transactionReference,
      'amount': amount,
      'currencyCode': currencyCode,
      'customerEmail': customerEmail,
      'customerName': customerName,
      'raw': monnifyRes,
      'createdAt': DateTime.now(),
    };
  }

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
      if (res.statusCode != 200) {
        throw MonnifyException.fromHttp(
          operation: 'getBanks',
          endpoint: uri.toString(),
          monnifyEndpoint: 'GET /api/v1/bank-transfer/banks',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: const {},
        );
      }
      return _parseBankList(jsonDecode(res.body));
    } else {
      final uri = Uri.parse('$_railwayBase/monnifyGetBanks');
      final res = await http.get(uri, headers: await _proxyHeaders());
      _log('[Monnify] getBanks → ${res.statusCode} ${res.body.length > 500 ? '${res.body.substring(0, 500)}…' : res.body}');
      if (res.statusCode != 200) {
        throw MonnifyException.fromHttp(
          operation: 'getBanks',
          endpoint: uri.toString(),
          monnifyEndpoint: 'GET /api/v1/bank-transfer/banks (via Railway proxy monnifyGetBanks)',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: const {},
        );
      }
      return _parseBankList(jsonDecode(res.body));
    }
  }

  Future<Map<String, dynamic>> createReservedAccount({
    String? accountReference,
    String? accountName,
    String? customerEmail,
    String? customerName,
    String? bvn,
    String? nin,
    String currencyCode = 'NGN',
    String? contractCode,
    bool getAllAvailableBanks = true,
    List<String> preferredBanks = const [],
  }) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw Exception('Not authenticated');
    final uid = user.uid;

    if (!MonnifyConfig.isConfigured && (contractCode == null || contractCode.isEmpty)) {
      await MonnifyConfig.ensureConfigured();
    }

    // Name enquiry: `accountName` is what payers see in their bank app
    // (as MFY/<merchant>-<accountName>). Prefer the stored profile name;
    // only fall back to the email prefix when no real name exists.
    final profileSnap = await UserRepository.instance.getUser(uid);
    final profile = profileSnap.data() ?? {};
    final email = (customerEmail ?? profile['email'] ?? user.email ?? '').trim();
    final profileName = ((profile['username'] ?? profile['displayName'] ?? '') as String).trim();
    final name = (customerName ??
            (profileName.isNotEmpty ? profileName : null) ??
            user.displayName ??
            (email.contains('@') ? email.split('@').first : ''))
        .trim();
    final resolvedAccountName = (accountName ?? name).trim();
    if (email.isEmpty || resolvedAccountName.isEmpty) {
      throw MonnifyException.local(
        operation: 'createReservedAccount',
        message: 'Missing customer email/name — sign in and complete your profile, then retry.',
        requestContext: {'customerEmail': email, 'customerName': name, 'accountName': resolvedAccountName},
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
    final derivedRef = _derivedReference(uid);
    final ref = (accountReference ?? derivedRef).replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final cc = (contractCode ?? MonnifyConfig.contractCode).trim();
    if (cc.isEmpty && MonnifyConfig.useDirect) {
      throw MonnifyException.local(
        operation: 'createReservedAccount',
        message: 'Monnify contractCode missing — configure apps/regentspace-builder/config/monnify in Firestore or the Railway proxy envs.',
        requestContext: {'contractCode': cc},
      );
    }

    final payload = {
      'accountReference': ref,
      'accountName': resolvedAccountName,
      'currencyCode': currencyCode,
      'contractCode': cc,
      'customerEmail': email,
      'customerName': name,
      'getAllAvailableBanks': getAllAvailableBanks,
      if (bvn != null && bvn.isNotEmpty) 'bvn': bvn,
      if (nin != null && nin.isNotEmpty) 'nin': nin,
      if (!getAllAvailableBanks && preferredBanks.isNotEmpty) 'preferredBanks': preferredBanks,
    };

    Map<String, dynamic> monnifyRes;
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v2/bank-transfer/reserved-accounts');
      _log('[Monnify] POST $uri ref=${payload['accountReference']}');
      final res = await http.post(uri, headers: _bearerHeaders(token), body: jsonEncode(payload));
      _log('[Monnify] create status ${res.statusCode}');
      // Monnify rejected — customer already has a reserved account
      // (duplicate ref / R42 / 422 limit): fetch the real account back by
      // deterministic reference instead of fabricating an empty doc.
      final alreadyExists = res.statusCode == 422 ||
          (res.statusCode == 400 &&
              (res.body.toLowerCase().contains('cannot reserve more than') ||
                  res.body.contains('R42') ||
                  (res.body.toLowerCase().contains('accountreference') &&
                      res.body.toLowerCase().contains('exist'))));
      if (alreadyExists) {
        _log('[Monnify] customer already has a reserved account — fetching back by reference');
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
      if (monnifyRes['accountReference'] == null && decoded['requestSuccessful'] == false) {
        throw MonnifyException.fromHttp(
          operation: 'createReservedAccount',
          endpoint: uri.toString(),
          monnifyEndpoint: 'POST /api/v2/bank-transfer/reserved-accounts',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: payload,
        );
      }
    } else {
      // Railway proxy (parity with main app): credentials + merchant BVN
      // live server-side; structured errors are unwrapped by the parser.
      final uri = Uri.parse('$_railwayBase/monnifyCreateReservedAccount');
      final res = await http.post(uri, headers: await _proxyHeaders(), body: jsonEncode(payload));
      _log('[Monnify] create $ref → ${res.statusCode} ${res.body}');
      if (res.statusCode < 200 || res.statusCode >= 300) {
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
      final decoded = jsonDecode(res.body);
      final decodedMap = decoded is Map ? Map<String, dynamic>.from(decoded) : <String, dynamic>{};
      final body = decodedMap['responseBody'];
      monnifyRes = body is Map ? Map<String, dynamic>.from(body) : decodedMap;
    }

    return _saveAccount(monnifyRes, uid, ref: ref, email: email, name: name, resolvedAccountName: resolvedAccountName, currencyCode: currencyCode, cc: cc, bvn: bvn);
  }

  Future<Map<String, dynamic>> _saveAccount(
    Map<String, dynamic> monnifyRes,
    String uid, {
    required String ref,
    required String email,
    required String name,
    required String resolvedAccountName,
    required String currencyCode,
    required String cc,
    String? bvn,
  }) async {
    final accounts = (monnifyRes['accounts'] as List?) ?? [];
    final primary = accounts.isNotEmpty ? (accounts.first as Map).cast<String, dynamic>() : <String, dynamic>{};

    final doc = {
      'accountReference': monnifyRes['accountReference'] ?? ref,
      'accountName': monnifyRes['accountName'] ?? resolvedAccountName,
      'customerEmail': email,
      'customerName': name,
      'currencyCode': currencyCode,
      'contractCode': cc,
      'collectionChannel': monnifyRes['collectionChannel'] ?? 'RESERVED_ACCOUNT',
      'reservationReference': monnifyRes['reservationReference'] ?? '',
      'status': monnifyRes['status'] ?? 'ACTIVE',
      'accounts': accounts,
      'primaryAccountNumber': primary['accountNumber'] ?? '',
      'primaryBankCode': primary['bankCode'] ?? '',
      'primaryBankName': primary['bankName'] ?? '',
      'bvn': bvn ?? '',
      'uid': uid,
      'provider': 'monnify',
      'raw': monnifyRes,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
      if (monnifyRes['totalReceived'] is num) 'totalReceived': monnifyRes['totalReceived'],
      if (monnifyRes['totalWithdrawn'] is num) 'totalWithdrawn': monnifyRes['totalWithdrawn'],
    };

    final accountRef = doc['accountReference'] as String;
    Future<void> writeOnce() async {
      final batch = _tenant.db.batch();
      batch.set(_tenant.monnifyAccounts(uid).doc(accountRef), doc, SetOptions(merge: true));
      batch.set(_tenant.monnifyReservedAccounts.doc(accountRef), doc, SetOptions(merge: true));
      batch.set(_tenant.userDoc(uid), {
        'hasVirtualAccount': true,
        'primaryVirtualAccount': {
          'accountNumber': doc['primaryAccountNumber'],
          'bankName': doc['primaryBankName'],
          'bankCode': doc['primaryBankCode'],
          'accountReference': accountRef,
          'accountName': doc['accountName'],
        },
        'virtualAccountCount': FieldValue.increment(1),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      await batch.commit();
    }

    try {
      await writeOnce();
    } catch (e) {
      debugPrint('[Monnify] persist failed for $accountRef: $e — retrying once');
      try {
        await writeOnce();
      } catch (e2) {
        // Non-fatal: account exists at Monnify under $accountRef; next
        // create auto-recovers by deterministic reference and re-persists.
        debugPrint('[Monnify] persist retry failed for $accountRef: $e2');
      }
    }

    // Notify exactly once when the account first becomes active in the app.
    try {
      final existing = await _tenant.monnifyReservedAccounts.doc(accountRef).get();
      final firstSeen = existing.data()?['notifiedAt'] == null;
      if (firstSeen && doc['createdAt'] != null) {
        await AppNotifications.virtualAccountCreated(
          bankName: (doc['primaryBankName'] as String?)?.trim().isNotEmpty == true
              ? doc['primaryBankName'] as String
              : 'Monnify',
          accountNumber: (doc['primaryAccountNumber'] ?? '').toString(),
        );
        await _tenant.monnifyReservedAccounts.doc(accountRef).set({
          'notifiedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      }
    } catch (_) {}

    if (kDebugMode) debugPrint('[Monnify] saved $accountRef for $uid');
    return doc;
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
      final uri = Uri.parse('$_railwayBase/monnifyUpdateReservedAccountName');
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

    // Re-fetch authoritative details, then persist so every local copy
    // shows the fixed name.
    try {
      return await recoverReservedAccountByReference(ref);
    } catch (_) {
      return monnifyRes;
    }
  }

  /// Self-heal a truncated enquiry name: if the persisted accountName
  /// looks truncated, rename it to the user's profile name.
  Future<Map<String, dynamic>?> ensureDisplayName() async {
    final existing = await _findExistingAccount();
    if (existing == null) return null;
    final current = (existing['accountName'] ?? '').toString().trim();
    if (!isTruncatedAccountName(current)) return existing;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return existing;
    String profileName = '';
    try {
      final snap = await _tenant.userDoc(uid).get();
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

  /// Deterministic per-user accountReference. Same user → same reference
  /// across retries/reinstalls, which makes automatic retrieval possible:
  /// Monnify has no list-by-email endpoint, only GET by reference.
  static String _derivedReference(String uid) =>
      'REGENT_${uid.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}';

  /// Retrieve an already-created reserved account from Monnify by its
  /// accountReference and persist it locally (recovery path).
  Future<Map<String, dynamic>> recoverReservedAccountByReference(String reference) async {
    final ref = reference.trim();
    if (ref.isEmpty) {
      throw MonnifyException.local(
        operation: 'recoverReservedAccountByReference',
        message: 'Account reference is empty.',
        requestContext: {'accountReference': ref},
      );
    }
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw Exception('Not authenticated');
    final uid = user.uid;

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
      final uri = Uri.parse('$_railwayBase/monnifyGetReservedAccount');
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

    final profileSnap = await UserRepository.instance.getUser(uid);
    final profile = profileSnap.data() ?? {};
    final email = (monnifyRes['customerEmail'] as String?) ?? (profile['email'] as String?) ?? user.email ?? '';
    final name = (monnifyRes['customerName'] as String?) ?? (profile['username'] as String?) ?? user.displayName ?? email.split('@').first;
    return _saveAccount(
      monnifyRes,
      uid,
      ref: ref,
      email: email.toString(),
      name: name.toString(),
      resolvedAccountName: (monnifyRes['accountName'] ?? name).toString(),
      currencyCode: (monnifyRes['currencyCode'] ?? 'NGN').toString(),
      cc: (monnifyRes['contractCode'] ?? '').toString(),
      bvn: monnifyRes['bvn'] as String?,
    );
  }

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
      final userSnap = await _tenant.userDoc(uid).get();
      final primary = userSnap.data()?['primaryVirtualAccount'] as Map<String, dynamic>?;
      final ref = (primary?['accountReference'] as String?)?.trim() ?? '';
      if (ref.isNotEmpty) {
        final snap = await _tenant.monnifyAccounts(uid).doc(ref).get();
        final data = snap.data();
        if (data != null) return Map<String, dynamic>.from(data);
        final mirror = await _tenant.monnifyReservedAccounts.doc(ref).get();
        final mirrorData = mirror.data();
        if (mirrorData != null) return Map<String, dynamic>.from(mirrorData);
        return {
          'accountReference': ref,
          'primaryAccountNumber': primary?['accountNumber'] ?? '',
          'primaryBankCode': primary?['bankCode'] ?? '',
          'primaryBankName': primary?['bankName'] ?? '',
          'accountName': primary?['accountName'] ?? '',
          'accounts': const [],
          'status': 'ACTIVE',
          'provider': 'monnify',
        };
      }
      final anySnap = await _tenant.monnifyAccounts(uid).limit(1).get();
      if (anySnap.docs.isNotEmpty) {
        return Map<String, dynamic>.from(anySnap.docs.first.data());
      }
      // Firestore miss → automatic fetch-recovery by deterministic ref.
      final recovered = await _tryRecoverDerived();
      if (recovered != null) return recovered;
    } catch (e) {
      _log('[Monnify] existing-account check failed (proceeding to create): $e');
    }
    return null;
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> watchUserAccounts(String uid) =>
      _tenant.monnifyAccounts(uid).orderBy('createdAt', descending: true).snapshots();

  Future<QuerySnapshot<Map<String, dynamic>>> getUserAccountsOnce(String uid) =>
      _tenant.monnifyAccounts(uid).orderBy('createdAt', descending: true).get();

  /// Net available balance (totalReceived − totalWithdrawn) from the
  /// Firestore mirror, fetched from the server.
  Future<double> getReservedAccountBalance(String accountReference) async {
    if (accountReference.trim().isEmpty) return 0;
    try {
      final snap = await _tenant.monnifyReservedAccounts
          .doc(accountReference.trim())
          .get(const GetOptions(source: Source.server));
      final data = snap.data();
      if (data == null) return 0.0;
      final received = (data['totalReceived'] as num?)?.toDouble() ?? 0;
      final withdrawn = (data['totalWithdrawn'] as num?)?.toDouble() ?? 0;
      final net = received - withdrawn;
      return net < 0 ? 0.0 : net;
    } catch (_) {
      return 0.0;
    }
  }

  Future<List<Map<String, dynamic>>> getVirtualAccountTransactions(String accountReference, {int page = 0, int size = 10}) async {
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v1/bank-transfer/reserved-accounts/transactions?accountReference=$accountReference&page=$page&size=$size');
      final res = await http.get(uri, headers: _bearerHeaders(token));
      if (res.statusCode != 200) {
        throw MonnifyException.fromHttp(
          operation: 'getVirtualAccountTransactions',
          endpoint: uri.toString(),
          monnifyEndpoint: 'GET /api/v1/bank-transfer/reserved-accounts/transactions',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: {'accountReference': accountReference, 'page': page, 'size': size},
        );
      }
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final content = (body['responseBody']?['content'] as List?) ?? [];
      return content.cast<Map<String, dynamic>>();
    } else {
      final snap = await _tenant.monnifyTransactions.where('accountReference', isEqualTo: accountReference).orderBy('paidOn', descending: true).limit(size).get();
      return snap.docs.map((d) => d.data()).toList();
    }
  }

  Future<Map<String, dynamic>> singleTransfer({
    required double amount,
    required String destinationBankCode,
    required String destinationAccountNumber,
    required String destinationAccountName,
    String currency = 'NGN',
    String? narration,
    String? reference,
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
      'sourceAccountNumber': '',
    };
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v2/disbursements/single');
      final res = await http.post(uri, headers: _bearerHeaders(token), body: jsonEncode(payload));
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw MonnifyException.fromHttp(
          operation: 'singleTransfer',
          endpoint: uri.toString(),
          monnifyEndpoint: 'POST /api/v2/disbursements/single',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: payload,
        );
      }
      return (body['responseBody'] as Map?)?.cast<String, dynamic>() ?? body;
    } else {
      // Railway proxy (parity with main app).
      final uri = Uri.parse('$_railwayBase/monnifyDisburse');
      final res = await http.post(uri, headers: await _proxyHeaders(), body: jsonEncode(payload));
      _log('[Monnify] disburse → ${res.statusCode} ${res.body}');
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw MonnifyException.fromHttp(
          operation: 'singleTransfer',
          endpoint: uri.toString(),
          monnifyEndpoint: 'POST /api/v2/disbursements/single (via Railway proxy monnifyDisburse)',
          statusCode: res.statusCode,
          body: res.body,
          requestContext: payload,
        );
      }
      final decoded = jsonDecode(res.body);
      final decodedMap = decoded is Map ? Map<String, dynamic>.from(decoded) : <String, dynamic>{};
      final body = decodedMap['responseBody'];
      return body is Map ? Map<String, dynamic>.from(body) : decodedMap;
    }
  }

  static Future<void> handleWebhookEvent(Map<String, dynamic> event) async {
    try {
      final tenant = AppTenant.current;
      final data = event['eventData'] as Map<String, dynamic>? ?? event;
      final ref = (data['accountReference'] ?? data['destinationAccountInformation']?['accountReference'] ?? '') as String;
      final txRef = (data['transactionReference'] ?? data['paymentReference'] ?? DateTime.now().millisecondsSinceEpoch.toString()) as String;
      final amt = (data['amountPaid'] as num?)?.toDouble() ?? 0;
      // Idempotency: a replayed webhook must not double-credit.
      final txDoc = tenant.monnifyTransactions.doc(txRef);
      final alreadyRecorded = (await txDoc.get()).exists;
      await txDoc.set({
        'accountReference': ref,
        'transactionReference': txRef,
        'amountPaid': data['amountPaid'],
        'totalPayable': data['totalPayable'],
        'paidOn': data['paidOn'] ?? FieldValue.serverTimestamp(),
        'paymentStatus': data['paymentStatus'] ?? 'PAID',
        'raw': event,
        'createdAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      if (ref.isNotEmpty && !alreadyRecorded) {
        await tenant.monnifyReservedAccounts.doc(ref).set({
          'totalReceived': FieldValue.increment(amt),
          'lastPaymentAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
        // Credit the owner's spendable wallet ledger — this is what
        // DataStation VTU purchases debit against. Without this, Monnify
        // funding never becomes spendable balance.
        try {
          final mirror = await tenant.monnifyReservedAccounts.doc(ref).get();
          final ownerUid = (mirror.data()?['uid'] as String?)?.trim() ?? '';
          if (ownerUid.isNotEmpty && amt > 0) {
            await UserRepository.instance.creditWalletFromMonnify(
              uid: ownerUid,
              amountNaira: amt,
              transactionReference: txRef,
            );
          }
        } catch (e) {
          if (kDebugMode) debugPrint('[Monnify webhook] wallet credit failed: $e');
        }
      } else if (alreadyRecorded) {
        if (kDebugMode) debugPrint('[Monnify webhook] duplicate $txRef ignored');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[Monnify webhook] save failed: $e');
    }
  }
}
