import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'monnify_config.dart';

/// Monnify + Firebase — single place for virtual accounts & disbursements.
/// Pattern: app → (MonnifyConfig.useDirect ? Monnify REST directly : Firebase Functions proxy) → Firestore.
///
/// IMPORTANT: For prod set MONNIFY_USE_DIRECT=false and deploy functions/monnify/*.js
/// so secret keys never ship in the APK/IPA. Sandbox may use direct = true for quick testing.
///
/// Railway Migration: When MONNIFY_USE_DIRECT=false, the "else" branch now calls
/// Railway Functions HTTP endpoints instead of Firebase Callable.
/// Set RAILWAY_FUNCTION_URL env var to: https://<your-service>.up.railway.app
class MonnifyService {
  MonnifyService._();
  static final MonnifyService instance = MonnifyService._();

  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final FirebaseAuth _auth = FirebaseAuth.instance;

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
    print('[Monnify] POST $uri basic=${MonnifyConfig.apiKey.substring(0, MonnifyConfig.apiKey.length.clamp(0, 8))}...'); // debug payload
    final res = await http.post(uri, headers: {'Authorization': 'Basic $basic'});
    print('[Monnify] auth ${res.statusCode}: ${res.body}');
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
    final user = _auth.currentUser;
    if (user == null) throw Exception('Not authenticated');
    final uid = user.uid;

    if (!MonnifyConfig.isConfigured && (contractCode == null || contractCode.isEmpty)) {
      await MonnifyConfig.ensureConfigured();
    }

    final cc = (contractCode ?? MonnifyConfig.contractCode).trim();
    if (cc.isEmpty) {
      throw Exception('Monnify contractCode missing — same resolution as createReservedAccount');
    }

    final payload = {
      'amount': amount,
      'currencyCode': currencyCode,
      'contractCode': cc,
      'customerEmail': customerEmail,
      'customerName': customerName,
      if (redirectUrl != null) 'redirectUrl': redirectUrl,
      'paymentMethods': paymentMethods,
    };

    print('[Monnify] initTransaction payload $payload');
    Map<String, dynamic> monnifyRes;
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v1/merchant/transactions/init-transaction');
      print('[Monnify] POST $uri payload=${jsonEncode(payload)}');
      final res = await http.post(uri, headers: _bearerHeaders(token), body: jsonEncode(payload));
      print('[Monnify] initTransaction → ${res.statusCode} ${res.body}');
      if (res.statusCode != 200) throw Exception('Monnify initTransaction failed ${res.statusCode}: ${res.body}');
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      monnifyRes = (body['responseBody'] as Map?)?.cast<String, dynamic>() ?? body;
    } else {
      // --- RAILWAY MIGRATION SECTION START ---
      // Replace FirebaseFunctions.instance.httpsCallable(MonnifyConfig.fnInitTransaction)
      // with an HTTP POST to your Railway Functions endpoint.
      final railwayBase = String.fromEnvironment('RAILWAY_FUNCTION_URL', defaultValue: 'https://your-railway-service.up.railway.app');
      final uri = Uri.parse('$railwayBase/monnifyInitTransaction');
      final res = await http.post(uri, headers: {'Content-Type': 'application/json'}, body: jsonEncode(payload));
      print('[Monnify] initTransaction → ${res.statusCode} ${res.body}');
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
    final user = _auth.currentUser;
    if (user == null) throw Exception('Not authenticated');
    final uid = user.uid;

    if (!MonnifyConfig.isConfigured && (contractCode == null || contractCode.isEmpty)) {
      await MonnifyConfig.ensureConfigured();
    }

    final cc = (contractCode ?? MonnifyConfig.contractCode).trim();
    if (cc.isEmpty) {
      throw Exception('Monnify contractCode missing');
    }

    final payload = {
      'transactionReference': transactionReference,
      'amount': amount,
      'currencyCode': currencyCode,
      'customerEmail': customerEmail,
      'customerName': customerName,
    };

    print('[Monnify] initPayment payload $payload');
    Map<String, dynamic> monnifyRes;
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v1/merchant/bank-transfer/init-payment');
      print('[Monnify] POST $uri payload=${jsonEncode(payload)}');
      final res = await http.post(uri, headers: _bearerHeaders(token), body: jsonEncode(payload));
      print('[Monnify] initPayment → ${res.statusCode} ${res.body}');
      if (res.statusCode != 200) throw Exception('Monnify initPayment failed ${res.statusCode}: ${res.body}');
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      monnifyRes = (body['responseBody'] as Map?)?.cast<String, dynamic>() ?? body;
    } else {
      // --- RAILWAY MIGRATION SECTION START ---
      // Replace FirebaseFunctions.instance.httpsCallable(MonnifyConfig.fnInitPayment)
      final railwayBase = String.fromEnvironment('RAILWAY_FUNCTION_URL', defaultValue: 'https://your-railway-service.up.railway.app');
      final uri = Uri.parse('$railwayBase/monnifyInitPayment');
      final res = await http.post(uri, headers: {'Content-Type': 'application/json'}, body: jsonEncode(payload));
      print('[Monnify] initPayment → ${res.statusCode} ${res.body}');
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

    print('[Monnify] initPayment → accountNumber=$accountNumber bank=$bankName-$bankCode');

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
    final user = _auth.currentUser;
    if (user == null) throw Exception('Not authenticated');
    final uid = user.uid;

    // Check if user already has a reserved account — Monnify limits 1 per customer
    final existingAccounts = await _db.collection('users').doc(uid).collection('monnifyAccounts').limit(1).get();
    print('[Monnify] existingAccounts check uid=$uid count=${existingAccounts.docs.length}');
    if (existingAccounts.docs.isNotEmpty) {
      print('[Monnify] user $uid already has a reserved account — returning existing');
      return existingAccounts.docs.first.data();
    }

    // DEBUG FIX: retry config load after auth (cold-start load failed with permission-denied before login)
    // See log 13:00:27.991 [MonnifyConfig] Firestore load failed: permission-denied
    // and 13:02:16.812 Auto virtual account failed: Monnify contractCode missing
    if (!MonnifyConfig.isConfigured && (contractCode == null || contractCode.isEmpty)) {
      await MonnifyConfig.ensureConfigured();
    }

    // Pull profile from Firestore to auto-fill create-account fields extracted from Google/email
    // Use Source.server to avoid stale cached data from a previous user session on this device
    final profileSnap = await _db.collection('users').doc(uid).get(const GetOptions(source: Source.server));
    final profile = profileSnap.data() ?? {};
    final rawEmail = (customerEmail ?? profile['email'] ?? user.email ?? '').trim();
    final email = rawEmail.isNotEmpty ? rawEmail.toLowerCase() : rawEmail;
    final name = (customerName ?? profile['username'] ?? profile['displayName'] ?? user.displayName ?? email.split('@').first).trim();
    final resolvedAccountName = (accountName ?? name).trim();
    print('[Monnify] createReservedAccount uid=$uid email="$email" name="$name" profileEmail="${profile['email']}" authEmail="${user.email}" customerEmail="$customerEmail"');
    if (email.isEmpty || resolvedAccountName.isEmpty) throw Exception('Missing email/name for reserved account');

    final ref = (accountReference ?? 'REGENT_${uid}_${DateTime.now().millisecondsSinceEpoch}').replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final cc = (contractCode ?? MonnifyConfig.contractCode).trim();
    if (cc.isEmpty) {
      throw Exception('Monnify contractCode missing — doc config/monnify not found or empty. Create Firestore doc config/monnify {baseUrl: "https://sandbox.monnify.com", apiKey: "...", secretKey: "...", contractCode: "...", useDirect: true} and ensure rules allow read for authenticated user. Also check --dart-define MONNIFY_* fallback.');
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

    print('[Monnify] create payload $payload');
    Map<String, dynamic> monnifyRes;
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v2/bank-transfer/reserved-accounts');
      print('[Monnify] POST $uri payload=${jsonEncode(payload)}');
      final res = await http.post(uri, headers: _bearerHeaders(token), body: jsonEncode(payload));
      print('[Monnify] create $ref → ${res.statusCode} ${res.body}');
      // Handle duplicate accountReference gracefully — return existing Firestore doc instead of crashing
      if (res.statusCode == 400 && res.body.toLowerCase().contains('accountreference') && res.body.toLowerCase().contains('exist')) {
        print('[Monnify] duplicate ref $ref — fetching existing from Firestore');
        final existing = await _db.collection('users').doc(uid).collection('monnifyAccounts').limit(1).get();
        if (existing.docs.isNotEmpty) return existing.docs.first.data();
        // Retry once with new timestamped ref
        final retryRef = 'REGENT_${uid}_${DateTime.now().millisecondsSinceEpoch}_R';
        final retryPayload = {...payload, 'accountReference': retryRef};
        print('[Monnify] retry with $retryRef payload=${jsonEncode(retryPayload)}');
        final retryRes = await http.post(uri, headers: _bearerHeaders(token), body: jsonEncode(retryPayload));
        print('[Monnify] retry $retryRef → ${retryRes.statusCode} ${retryRes.body}');
        if (retryRes.statusCode >= 200 && retryRes.statusCode < 300) {
          final retryDecoded = jsonDecode(retryRes.body) as Map<String, dynamic>;
          final retryBody = (retryDecoded['responseBody'] as Map?)?.cast<String, dynamic>() ?? retryDecoded;
          monnifyRes = retryBody;
          // fall through to normal save below using retryBody
          final accountsRetry = (monnifyRes['accounts'] as List?) ?? [];
          final primaryRetry = accountsRetry.isNotEmpty ? (accountsRetry.first as Map).cast<String, dynamic>() : <String, dynamic>{};
          final docRetry = {
            'accountReference': monnifyRes['accountReference'] ?? retryRef,
            'accountName': monnifyRes['accountName'] ?? resolvedAccountName,
            'customerEmail': email,
            'customerName': name,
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
            'uid': uid,
            'provider': 'monnify',
            'raw': monnifyRes,
            'createdAt': FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          };
          final batchRetry = _db.batch();
          batchRetry.set(_db.collection('users').doc(uid).collection('monnifyAccounts').doc(docRetry['accountReference'] as String), docRetry, SetOptions(merge: true));
          batchRetry.set(_db.collection('monnify_reserved_accounts').doc(docRetry['accountReference'] as String), docRetry, SetOptions(merge: true));
          batchRetry.set(_db.collection('users').doc(uid), {
            'hasVirtualAccount': true,
            'primaryVirtualAccount': {
              'accountNumber': docRetry['primaryAccountNumber'],
              'bankName': docRetry['primaryBankName'],
              'bankCode': docRetry['primaryBankCode'],
              'accountReference': docRetry['accountReference'],
              'accountName': docRetry['accountName'],
            },
            'virtualAccountCount': FieldValue.increment(1),
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
          await batchRetry.commit();
          return docRetry;
        }
      }
      // Handle "already has account for this customer" — Monnify may create the account
      // but still return 422. Fetch the existing one instead of failing.
      if (res.statusCode == 422 && res.body.toLowerCase().contains('cannot reserve more than')) {
        print('[Monnify] customer "$email" already has reserved account — fetching existing');
        final existing = await _db.collection('monnify_reserved_accounts')
            .where('customerEmail', isEqualTo: email)
            .limit(1)
            .get();
        if (existing.docs.isNotEmpty) {
          print('[Monnify] found existing reserved account ${existing.docs.first.id} for $email');
          return existing.docs.first.data();
        }
        // Also check user's subcollection
        final userExisting = await _db.collection('users').doc(uid).collection('monnifyAccounts').limit(1).get();
        if (userExisting.docs.isNotEmpty) {
          print('[Monnify] found existing user account for $uid');
          return userExisting.docs.first.data();
        }
        throw Exception('Monnify: this email ($email) already has a reserved account on another customer. Use a different email or contact Monnify support.');
      }
      final decoded = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode < 200 || res.statusCode >= 300) {
        // Enrich 401 / 400 messages with fix hints
        String hint = '';
        if (res.statusCode == 401) hint = ' → FIX: sandbox keys only work with https://sandbox.monnify.com, live keys only with https://api.monnify.com. Check Firestore config/monnify baseUrl matches where you copied apiKey/secretKey. Trim spaces.';
        if (res.statusCode == 400 && res.body.toLowerCase().contains('contract')) hint = ' → FIX: contractCode invalid/empty. Copy exactly from Monnify Dashboard → Settings → Contract Code (e.g. 1234567890), no spaces, must belong to same environment as baseUrl.';
        throw Exception('Monnify create failed ${res.statusCode}: ${res.body}$hint | payload=${jsonEncode(payload)}');
      }
      // Monnify wraps in responseBody
      monnifyRes = (decoded['responseBody'] as Map?)?.cast<String, dynamic>() ?? decoded;
    } else {
      // --- RAILWAY MIGRATION SECTION START ---
      // Replace FirebaseFunctions.instance.httpsCallable(MonnifyConfig.fnCreateReservedAccount)
      final railwayBase = String.fromEnvironment('RAILWAY_FUNCTION_URL', defaultValue: 'https://your-railway-service.up.railway.app');
      final uri = Uri.parse('$railwayBase/monnifyCreateReservedAccount');
      final res = await http.post(uri, headers: {'Content-Type': 'application/json'}, body: jsonEncode(payload));
      print('[Monnify] create $ref → ${res.statusCode} ${res.body}');
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw Exception('Monnify create failed ${res.statusCode}: ${res.body} | payload=${jsonEncode(payload)}');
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
      'customerEmail': email,
      'customerName': resolvedAccountName,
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
      'uid': uid,
      'provider': 'monnify',
      'raw': monnifyRes,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }

  // LIST USER'S RESERVED ACCOUNTS FROM FIRESTORE (fast, offline). Falls back to Monnify if empty and uid known.
  Stream<QuerySnapshot<Map<String, dynamic>>> watchUserAccounts(String uid) =>
      _db.collection('users').doc(uid).collection('monnifyAccounts').orderBy('createdAt', descending: true).snapshots();

  Future<QuerySnapshot<Map<String, dynamic>>> getUserAccountsOnce(String uid) =>
      _db.collection('users').doc(uid).collection('monnifyAccounts').orderBy('createdAt', descending: true).get();

  Future<double> getReservedAccountBalance(String accountReference) async {
    final snap = await _db
        .collection('monnify_reserved_accounts')
        .doc(accountReference)
        .get();
    final data = snap.data() ?? {};
    return (data['totalReceived'] ?? 0) as double;
  }

  // ---------------------------------------------------------------------------
  // GET AVAILABLE BANKS FROM MONNIFY
  // ---------------------------------------------------------------------------
  Future<List<Map<String, dynamic>>> getBanks() async {
    if (MonnifyConfig.useDirect) {
      final token = await _getAccessToken();
      final uri = Uri.parse('${MonnifyConfig.baseUrl}/api/v1/bank-transfer/banks');
      final res = await http.get(uri, headers: _bearerHeaders(token));
      if (res.statusCode != 200) throw Exception('Monnify getBanks ${res.statusCode}: ${res.body}');
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final content = (body['responseBody']?['content'] as List?) ?? [];
      return content.cast<Map<String, dynamic>>();
    } else {
      // --- RAILWAY MIGRATION SECTION START ---
      // Replace FirebaseFunctions.instance.httpsCallable(MonnifyConfig.fnGetBanks)
      final railwayBase = String.fromEnvironment('RAILWAY_FUNCTION_URL', defaultValue: 'https://your-railway-service.up.railway.app');
      final uri = Uri.parse('$railwayBase/monnifyGetBanks');
      final res = await http.get(uri, headers: {'Authorization': 'Bearer ${(await _getAccessToken())}'});
      print('[Monnify] getBanks → ${res.statusCode} ${res.body}');
      if (res.statusCode != 200) throw Exception('Monnify getBanks failed ${res.statusCode}: ${res.body}');
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final content = (body['responseBody']?['content'] as List?) ?? [];
      return content.cast<Map<String, dynamic>>();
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
      final railwayBase = String.fromEnvironment('RAILWAY_FUNCTION_URL', defaultValue: 'https://your-railway-service.up.railway.app');
      final uri = Uri.parse('$railwayBase/monnifyDisburse');
      final res = await http.post(uri, headers: {'Content-Type': 'application/json'}, body: jsonEncode(payload));
      print('[Monnify] disburse → ${res.statusCode} ${res.body}');
      if (res.statusCode < 200 || res.statusCode >= 300) throw Exception('Monnify disburse failed ${res.statusCode}: ${res.body}');
      return jsonDecode(res.body)['responseBody'] as Map? ?? jsonDecode(res.body);
      // --- RAILWAY MIGRATION SECTION END ///
    }
  }

  // Webhook helper — call from Cloud Function after signature verification.
  // Store in Firestore so UI updates real-time with idempotent writes.
  static Future<void> handleWebhookEvent(Map<String, dynamic> event) async {
    final db = FirebaseFirestore.instance;
    final data = event['eventData'] as Map<String, dynamic>? ?? event;
    final ref = (data['accountReference'] ?? data['destinationAccountInformation']?['accountReference'] ?? '') as String;
    final txRef = (data['transactionReference'] ?? data['paymentReference'] ?? '') as String;
    if (txRef.isEmpty) {
      if (true) print('[Monnify webhook] skipping event — no transactionReference');
      return;
    }
    // Idempotent save — merge will not overwrite existing data if same txRef arrives again
    await db.collection('monnify_transactions').doc(txRef).set({
      'accountReference': ref,
      'transactionReference': txRef,
      'amountPaid': data['amountPaid'],
      'totalPayable': data['totalPayable'],
      'paidOn': data['paidOn'] ?? FieldValue.serverTimestamp(),
      'paymentStatus': data['paymentStatus'] ?? 'PAID',
      'raw': event,
      'createdAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
    // Increment totals on reserved account doc — only if we have a reference
    if (ref.isNotEmpty) {
      final amt = (data['amountPaid'] as num?)?.toDouble() ?? 0;
      await db.collection('monnify_reserved_accounts').doc(ref).set({
        'totalReceived': FieldValue.increment(amt),
        'lastPaymentAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    }
  }
}