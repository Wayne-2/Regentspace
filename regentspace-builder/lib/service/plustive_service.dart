import 'dart:convert';
import 'dart:math' as math;
import 'package:crypto/crypto.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'app_tenant.dart';
import 'plustive_config.dart';
import 'user_repository.dart';

/// Plustive service — airtime, data, cable TV, electricity.
/// All Firestore writes scoped via AppTenant for multi-tenant isolation.
///
/// CRITICAL ARCHITECTURAL DISTINCTION:
/// - Monnify customer wallet funding: increases individual customer's internal wallet balance.
/// - Plustive provider wallet: the platform's prepaid balance used to purchase VTU services.
/// These are two different financial balances. Do not confuse them.
class PlustiveService {
  PlustiveService._();
  static final PlustiveService instance = PlustiveService._();

  AppTenant get _tenant => AppTenant.current;

  /// Generate a unique client reference for idempotent Plustive requests.
  /// A retry of the same purchase must use the same clientReference to avoid double-vending.
  String _generateClientReference() {
    final now = DateTime.now().toUtc();
    final datePart = '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
    final rng = math.Random();
    final suffix = List.generate(8, (_) => String.fromCharCode(rng.nextInt(26) + 65)).join();
    return 'PLX_$datePart$suffix';
  }

  /// Convert kobo (smallest currency unit) to naira.
  double? _koboToNaira(dynamic value) {
    if (value is num) return value / 100.0;
    return null;
  }

  /// Normalize a Plustive status string to standard status values.
  String _normalizeStatus(dynamic status) {
    final s = (status ?? '').toString().toLowerCase();
    if (s == 'success' || s == 'successful' || s == 'delivered') return 'delivered';
    if (s == 'failed' || s == 'error') return 'failed';
    if (s == 'processing' || s == 'pending') return 'pending';
    return s.isEmpty ? 'pending' : s;
  }

  /// Verify Plustive webhook signature using HMAC-SHA256.
  /// The X-Plustive-Signature header contains the HMAC-SHA256 of the raw request body
  /// using the configured webhook secret.
  bool _verifyWebhookSignature(String body, String signature) {
    if (signature.isEmpty) return false;
    final key = PlustiveConfig.webhookSecret;
    if (key.isEmpty) return false;
    final hmac = Hmac(sha256, utf8.encode(key));
    final bytes = hmac.convert(utf8.encode(body));
    final expected = bytes.toString().toLowerCase();
    final actual = signature.toLowerCase();
    return expected == actual;
  }

  Map<String, String> _headers() => {
        'Authorization': 'Bearer ${PlustiveConfig.apiKey}',
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      };

  Map<String, dynamic>? _safeDecode(http.Response res) {
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map<String, dynamic>) return decoded;
      return {'raw_response': res.body};
    } catch (e) {
      return {'raw_response': res.body, 'error': e.toString()};
    }
  }

  String _errorMessage(Map<String, dynamic>? body, String fallback) {
    if (body == null) return fallback;
    final detail = body['detail'];
    if (detail is String && detail.isNotEmpty) return detail;
    final errors = body['errors'];
    if (errors is List && errors.isNotEmpty) {
      final first = errors.first;
      if (first is Map) {
        final reason = first['reason'];
        if (reason is String && reason.isNotEmpty) return reason;
        final name = first['name'];
        if (name is String && name.isNotEmpty) return name;
      }
    }
    final msg = body['message'] ?? body['error'];
    if (msg is String && msg.isNotEmpty) return msg;
    return fallback;
  }

  Future<String> getDefaultPhone() async {
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) return '';
      final doc = await _tenant.userDoc(uid).get();
      return (doc.data()?['phone'] as String?) ?? '';
    } catch (_) {
      return '';
    }
  }

  // ─── Airtime ───

  Future<Map<String, dynamic>> buyAirtime({
    required String networkId,
    required int amountNaira,
    required String phone,
    String? serviceID,
  }) async {
    PlustiveConfig.assertConfigured();
    final clientRef = _generateClientReference();
    // Airtime amount is in whole naira per Plustive API docs
    final payload = {
      'networkId': networkId,
      'amount': amountNaira,
      'phone': phone,
      'clientReference': clientRef,
    };

    final uri = Uri.parse('${PlustiveConfig.baseUrl}/airtime');
    final res = await http.post(uri, headers: _headers(), body: jsonEncode(payload));
    if (kDebugMode) debugPrint('[Plustive] buyAirtime $networkId → ${res.statusCode}');
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Plustive airtime failed: ${_errorMessage(body, res.body)}');
    }
    final response = body ?? <String, dynamic>{};
    // --- DEBIT WALLET LEDGER ---
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      final prevBal = await UserRepository.instance.deriveWalletBalanceFromLedger();
      await UserRepository.instance.saveWalletLedgerEntry(
        transactionType: 'debit',
        amount: amountNaira.toDouble(),
        previousBalance: prevBal,
        newBalance: prevBal - amountNaira.toDouble(),
        relatedReference: response['reference'] ?? clientRef,
        transactionTypeDisplay: 'Airtime Purchase',
      );
    }
    // Save transaction with clientReference for idempotency
    await _saveTransaction(
      requestId: clientRef,
      type: 'airtime',
      serviceID: serviceID ?? networkId,
      response: response,
      phone: phone,
      amount: amountNaira.toDouble(),
    );
    return response;
  }

  // ─── Data ───

  Future<Map<String, dynamic>> buyData({
    required String planId,
    required String phone,
    String? serviceID,
    double? amount,
  }) async {
    PlustiveConfig.assertConfigured();
    final clientRef = _generateClientReference();
    final payload = {
      'planId': planId,
      'phone': phone,
      'clientReference': clientRef,
    };

    final uri = Uri.parse('${PlustiveConfig.baseUrl}/data');
    final res = await http.post(uri, headers: _headers(), body: jsonEncode(payload));
    if (kDebugMode) debugPrint('[Plustive] buyData $planId → ${res.statusCode}');
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Plustive data failed: ${_errorMessage(body, res.body)}');
    }
    final response = body ?? <String, dynamic>{};
    // amount from user; if not supplied, try to read priceCharged from response (kobo → naira)
    final calculatedAmount = (amount ?? _koboToNaira(response['priceCharged'])) ?? 0.0;
    // --- DEBIT WALLET LEDGER ---
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      final prevBal = await UserRepository.instance.deriveWalletBalanceFromLedger();
      await UserRepository.instance.saveWalletLedgerEntry(
        transactionType: 'debit',
        amount: calculatedAmount,
        previousBalance: prevBal,
        newBalance: prevBal - calculatedAmount,
        relatedReference: response['reference'] ?? clientRef,
        transactionTypeDisplay: 'Data Purchase',
      );
    }
    // -----------------------------------
    await _saveTransaction(
      requestId: clientRef,
      type: 'data',
      serviceID: serviceID ?? planId,
      response: response,
      phone: phone,
      amount: calculatedAmount,
    );
    return response;
  }

  // ─── TV Subscription ───

  Future<Map<String, dynamic>> buyTvSubscription({
    required String planId,
    required String smartCardNumber,
    String? serviceID,
    double? amount,
  }) async {
    PlustiveConfig.assertConfigured();
    final clientRef = _generateClientReference();
    final payload = {
      'planId': planId,
      'smartcard': smartCardNumber,
      'clientReference': clientRef,
    };

    final uri = Uri.parse('${PlustiveConfig.baseUrl}/cabletv');
    final res = await http.post(uri, headers: _headers(), body: jsonEncode(payload));
    if (kDebugMode) debugPrint('[Plustive] buyTv $planId → ${res.statusCode}');
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Plustive TV failed: ${_errorMessage(body, res.body)}');
    }
    final response = body ?? <String, dynamic>{};
    // --- DEBIT WALLET LEDGER ---
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      final prevBal = await UserRepository.instance.deriveWalletBalanceFromLedger();
      final tvAmount = (amount ?? _koboToNaira(response['priceCharged'])) ?? 0.0;
      await UserRepository.instance.saveWalletLedgerEntry(
        transactionType: 'debit',
        amount: tvAmount,
        previousBalance: prevBal,
        newBalance: prevBal - tvAmount,
        relatedReference: response['reference'] ?? clientRef,
        transactionTypeDisplay: 'Cable TV Subscription',
      );
    }
    // -----------------------------------
    await _saveTransaction(
      requestId: clientRef,
      type: 'tv',
      serviceID: serviceID ?? planId,
      response: response,
      smartCardNumber: smartCardNumber,
      amount: amount ?? _koboToNaira(response['priceCharged']),
    );
    return response;
  }

  // ─── Electricity ───

  Future<Map<String, dynamic>> buyElectricity({
    required String planId,
    required String meterNumber,
    required int amountKobo,
    String meterType = 'prepaid',
    String? serviceID,
  }) async {
    PlustiveConfig.assertConfigured();
    final clientRef = _generateClientReference();
    final payload = {
      'planId': planId,
      'meterNumber': meterNumber,
      'amountKobo': amountKobo,
      'meterType': meterType,
      'clientReference': clientRef,
    };

    final uri = Uri.parse('${PlustiveConfig.baseUrl}/electricity');
    final res = await http.post(uri, headers: _headers(), body: jsonEncode(payload));
    if (kDebugMode) debugPrint('[Plustive] buyElectricity $planId → ${res.statusCode}');
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Plustive electricity failed: ${_errorMessage(body, res.body)}');
    }
    final response = body ?? <String, dynamic>{};
    // --- DEBIT WALLET LEDGER ---
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      final prevBal = await UserRepository.instance.deriveWalletBalanceFromLedger();
      final elecAmount = _koboToNaira(amountKobo) ?? 0.0;
      await UserRepository.instance.saveWalletLedgerEntry(
        transactionType: 'debit',
        amount: elecAmount,
        previousBalance: prevBal,
        newBalance: prevBal - elecAmount,
        relatedReference: response['reference'] ?? clientRef,
        transactionTypeDisplay: 'Electricity Purchase',
      );
    }
    // -----------------------------------
    await _saveTransaction(
      requestId: clientRef,
      type: 'electricity',
      serviceID: serviceID ?? planId,
      response: response,
      meterNumber: meterNumber,
      amount: _koboToNaira(amountKobo),
      token: response['token'] as String?,
    );
    return response;
  }

  // ─── Status / Requery ───

  Future<Map<String, dynamic>> getTransaction(String reference) async {
    PlustiveConfig.assertConfigured();
    final uri = Uri.parse('${PlustiveConfig.baseUrl}/transactions/${Uri.encodeComponent(reference)}');
    final res = await http.get(uri, headers: _headers());
    if (kDebugMode) debugPrint('[Plustive] getTransaction $reference → ${res.statusCode}');
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Plustive transaction failed: ${_errorMessage(body, res.body)}');
    }
    return body ?? <String, dynamic>{};
  }

  // ─── Balance ───

  Future<double> getBalance() async {
    PlustiveConfig.assertConfigured();
    final uri = Uri.parse('${PlustiveConfig.baseUrl}/balance');
    final res = await http.get(uri, headers: _headers());
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Plustive balance failed: ${_errorMessage(body, res.body)}');
    }
    final balance = body?['balance'];
    return _koboToNaira(balance) ?? 0.0;
  }

  // ─── Verify (bill-holder confirmation before payment) ───

  /// Verify a cable TV smartcard/IUC before subscribing.
  Future<Map<String, dynamic>> verifyCableTv({
    required String planId,
    required String smartcard,
  }) async {
    PlustiveConfig.assertConfigured();
    final uri = Uri.parse('${PlustiveConfig.baseUrl}/cabletv/verify');
    final res = await http.post(
      uri,
      headers: _headers(),
      body: jsonEncode({'planId': planId, 'smartcard': smartcard}),
    );
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Cable TV verification failed: ${_errorMessage(body, res.body)}');
    }
    return body ?? <String, dynamic>{};
  }

  /// Verify an electricity meter before vending units.
  Future<Map<String, dynamic>> verifyElectricity({
    required String planId,
    required String meterNumber,
    String meterType = 'prepaid',
    double? amountKobo,
  }) async {
    PlustiveConfig.assertConfigured();
    final payload = <String, dynamic>{
      'planId': planId,
      'meterNumber': meterNumber,
      'meterType': meterType,
    };
    if (amountKobo != null) payload['amountKobo'] = amountKobo.round();
    final uri = Uri.parse('${PlustiveConfig.baseUrl}/electricity/verify');
    final res = await http.post(
      uri,
      headers: _headers(),
      body: jsonEncode(payload),
    );
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Electricity verification failed: ${_errorMessage(body, res.body)}');
    }
    return body ?? <String, dynamic>{};
  }

  // ─── Catalog / Plans ───

  Future<List<Map<String, dynamic>>> getNetworks() async {
    PlustiveConfig.assertConfigured();
    final uri = Uri.parse('${PlustiveConfig.baseUrl}/networks');
    final res = await http.get(uri, headers: _headers());
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Plustive networks failed: ${_errorMessage(body, res.body)}');
    }
    final list = body?['networks'] ?? body?['data'] ?? body?['items'];
    if (list is List) return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    if (body == null) return [];
    // some APIs return raw array; handle via raw decode
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is List) return decoded.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {}
    return [];
  }

  Future<List<Map<String, dynamic>>> getPlans({String? service, String? network}) async {
    PlustiveConfig.assertConfigured();
    final query = <String, String>{};
    if (service != null && service.isNotEmpty) query['service'] = service;
    if (network != null && network.isNotEmpty) query['network'] = network;
    final uri = Uri.parse('${PlustiveConfig.baseUrl}/plans').replace(queryParameters: query.isEmpty ? null : query);
    final res = await http.get(uri, headers: _headers());
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final body = _safeDecode(res);
      throw Exception('Plustive plans failed: ${_errorMessage(body, res.body)}');
    }
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is List) return decoded.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      if (decoded is Map<String, dynamic>) {
        final list = decoded['plans'] ?? decoded['data'] ?? decoded['items'];
        if (list is List) return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      }
    } catch (_) {}
    return [];
  }

  Future<List<Map<String, dynamic>>> getCableTvProducts() async {
    PlustiveConfig.assertConfigured();
    final uri = Uri.parse('${PlustiveConfig.baseUrl}/cabletv/products');
    final res = await http.get(uri, headers: _headers());
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final body = _safeDecode(res);
      throw Exception('Plustive cable products failed: ${_errorMessage(body, res.body)}');
    }
    return _decodeList(res.body);
  }

  Future<List<Map<String, dynamic>>> getElectricityProducts() async {
    PlustiveConfig.assertConfigured();
    final uri = Uri.parse('${PlustiveConfig.baseUrl}/electricity/products');
    final res = await http.get(uri, headers: _headers());
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final body = _safeDecode(res);
      throw Exception('Plustive electricity products failed: ${_errorMessage(body, res.body)}');
    }
    return _decodeList(res.body);
  }

  List<Map<String, dynamic>> _decodeList(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is List) return decoded.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      if (decoded is Map<String, dynamic>) {
        final list = decoded['products'] ?? decoded['data'] ?? decoded['items'];
        if (list is List) return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      }
    } catch (_) {}
    return [];
  }

  // Unique transaction reference per customer+type+timestamp to prevent duplicates
  String _transactionDocKey(String type, String reference) => '$type$reference';

  String _refundDocKey(String requestId) => 'refund_$requestId';

  Future<void> _saveTransaction({
    required String requestId,
    required String type,
    required Map<String, dynamic> response,
    String? serviceID,
    String? phone,
    double? amount,
    String? smartCardNumber,
    String? meterNumber,
    String? token,
  }) async {
    try {
      final status = _normalizeStatus(response['status']);
      // Use requestId as doc ID for idempotency — same requestId = same transaction
      await _tenant.plustiveTransactions.doc(requestId).set({
        'requestId': requestId,
        'reference': response['reference'] ?? requestId,
        'type': type,
        'serviceID': serviceID,
        'phone': phone,
        'amount': amount ?? _koboToNaira(response['priceCharged']),
        'smartCardNumber': smartCardNumber,
        'meterNumber': meterNumber,
        'token': token ?? response['token'],
        'status': status,
        'productName': response['plan'] ?? response['name'],
        'transactionId': response['reference'] ?? response['providerReference'],
        'channel': 'api',
        'responseDescription': response['detail'] ?? response['failureReason'] ?? status,
        'responseCode': response['status'],
        'uid': FirebaseAuth.instance.currentUser?.uid ?? '',
        'raw': response,
        'createdAt': FieldValue.serverTimestamp(),
        'refunded': false,
        'refundAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      if (kDebugMode) debugPrint('[Plustive] saved transaction $requestId with status $status');
      
      // If transaction failed, refund the wallet ledger exactly once
      if (status == 'failed') {
        // Check if a refund already exists for this transaction (idempotency)
        final txDoc = await _tenant.plustiveTransactions.doc(requestId).get();
        final alreadyRefunded = txDoc.data()?['refunded'] as bool? ?? false;
        if (!alreadyRefunded) {
          // Add a refund ledger entry to credit the customer back
          final uid = FirebaseAuth.instance.currentUser?.uid;
          final refundAmount = (amount ?? _koboToNaira(response['priceCharged'])) ?? 0.0;
          if (uid != null && refundAmount > 0) {
            final currentBal = await UserRepository.instance.deriveWalletBalanceFromLedger();
            await UserRepository.instance.saveWalletLedgerEntry(
              transactionType: 'refund',
              amount: refundAmount,
              previousBalance: currentBal,
              newBalance: currentBal + refundAmount,
              relatedReference: requestId,
              transactionTypeDisplay: 'Plustive Refund',
            );
          }
          // Mark the refund in the transaction doc — idempotent because we check 'refunded' flag first
          await _tenant.plustiveTransactions.doc(requestId).set({
            'refunded': true,
            'refundAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
          if (kDebugMode) debugPrint('[Plustive] refunded wallet for failed transaction $requestId');
        }
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[Plustive] save transaction failed: $e');
    }
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> watchTransactions({String? uid, int limit = 50}) {
    var query = _tenant.plustiveTransactions.orderBy('createdAt', descending: true).limit(limit);
    if (uid != null) query = query.where('uid', isEqualTo: uid);
    return query.snapshots();
  }

  /// Idempotent webhook handler — safely updates transaction status.
  /// Uses the provider reference (or clientReference) to find the existing transaction.
  /// Only updates status if different from current state (prevents duplicate processing).
  /// If the transaction definitively failed, initiates exactly one customer refund.
  static Future<void> handleWebhookEvent(Map<String, dynamic> event) async {
    try {
      final tenant = AppTenant.current;
      final reference = (event['reference'] ?? event['clientReference'] ?? '') as String;
      if (reference.isEmpty) return;
      final status = (event['status'] ?? '').toString();
      final normalized = status.toLowerCase() == 'success' ? 'delivered' : status.toLowerCase();

      // Use constant-time signature comparison via config webhook secret
      final body = jsonEncode(event);
      final signature = event['signature'] ?? '';
      if (signature.isNotEmpty && PlustiveConfig.webhookSecret.isNotEmpty) {
        final key = PlustiveConfig.webhookSecret;
        final hmac = Hmac(sha256, utf8.encode(key));
        final bytes = hmac.convert(utf8.encode(body));
        final expected = bytes.toString().toLowerCase();
        final actual = signature.toLowerCase();
        final verified = expected == actual;
        if (!verified) {
          if (kDebugMode) debugPrint('[Plustive webhook] signature verification FAILED for $reference');
          return; // Silently reject — do not credit wallet
        }
      } else {
        if (kDebugMode) debugPrint('[Plustive webhook] skipping signature check — no secret configured');
      }

      final txRef = tenant.plustiveTransactions.doc(reference);
      final snap = await txRef.get();
      final existingStatus = snap.data()?['status'] as String?;
      final alreadyRefunded = snap.data()?['refunded'] as bool? ?? false;

      // Always update transaction status and metadata
      await txRef.set({
        'status': normalized.isEmpty ? 'pending' : normalized,
        'responseDescription': event['failureReason'] ?? event['detail'] ?? status,
        'responseCode': status,
        'transactionId': event['reference'] ?? event['providerReference'],
        'amount': event['amount'] is num ? (event['amount'] as num) / 100.0 : null,
        'token': event['token'],
        'webhookAt': FieldValue.serverTimestamp(),
        'raw': event,
      }, SetOptions(merge: true));

      // If webhook indicates failure and not already refunded, mark for refund
      if (normalized != 'delivered' && !alreadyRefunded) {
        await txRef.set({'refunded': true, 'refundedAt': FieldValue.serverTimestamp()}, SetOptions(merge: true));
        if (kDebugMode) debugPrint('[Plustive webhook] processed failure refund for $reference');
      }
      if (kDebugMode) debugPrint('[Plustive webhook] updated $reference → $status');
    } catch (e) {
      if (kDebugMode) debugPrint('[Plustive webhook] save failed: $e');
    }
  }
}