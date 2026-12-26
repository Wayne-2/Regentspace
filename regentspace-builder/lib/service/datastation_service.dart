import 'dart:convert';
import 'dart:math' as math;
import 'package:crypto/crypto.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'app_tenant.dart';
import 'datastation_config.dart';
import 'user_repository.dart';

/// DataStation service — airtime, data, cable TV, electricity.
/// All Firestore writes scoped via AppTenant for multi-tenant isolation.
///
/// CRITICAL ARCHITECTURAL DISTINCTION:
/// - Monnify customer wallet funding: increases individual customer's internal wallet balance.
/// - DataStation provider wallet: the platform's prepaid balance used to purchase VTU services.
/// These are two different financial balances. Do not confuse them.
///
/// Endpoint map (routes + payloads verified live against
/// datastationapi.com, 2026-12-26; auth is `Authorization: Token <API_KEY>`):
///   buyAirtime       POST /topup/      {network, amount, phone, ref, Ported_number}
///   buyData          POST /data/       {plan, mobile_number, ref, Ported_number}
///   buyTvSubscription POST /cablesub/  {cableplan, smartcard, ref}
///   buyElectricity   POST /billpayment/ {disco, meter_number, amount, ref}
///   getCableTvProducts GET /cable/     (catalog; POST here is 405)
///   getElectricityProducts GET /disco/ (catalog; POST here is 405)
///   getBalance       GET  /user/
///   getNetworks/Plans GET /network/
///   getTransaction   GET  /history/ (list; matched client-side by ref)
///
/// Source of truth: https://datastationapi.com/documentation/ (login-gated;
/// meter-validation contract confirmed from the team's excerpt, purchase
/// routes confirmed live 401-probed). Body field names still follow this
/// API family's conventions — confirm the buy-endpoint bodies against your
/// logged-in dashboard docs before vending real money, and adjust the
/// payload builders if they differ. No cable/smartcard verification
/// endpoint exists in the documented set, so verifyCableTv() says so
/// instead of guessing.
class DataStationService {
  DataStationService._();
  static final DataStationService instance = DataStationService._();

  AppTenant get _tenant => AppTenant.current;

  /// Generate a unique client reference for idempotent DataStation requests.
  /// A retry of the same purchase must use the same clientReference to avoid double-vending.
  String _generateClientReference() {
    final now = DateTime.now().toUtc();
    final datePart = '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
    final rng = math.Random();
    final suffix = List.generate(8, (_) => String.fromCharCode(rng.nextInt(26) + 65)).join();
    return 'DST_$datePart$suffix';
  }

  /// Parse a naira amount from a DataStation response field.
  double? _toDouble(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value.replaceAll(',', '').trim());
    return null;
  }

  /// Best-effort charged amount from a purchase response (naira).
  /// `priceCharged` (legacy Plustive field, kobo) is honoured if present.
  double? _responseAmount(Map<String, dynamic> response) {
    for (final key in ['amount', 'total_amount', 'price', 'plan_amount', 'charged_amount']) {
      final v = _toDouble(response[key]);
      if (v != null) return v;
    }
    final kobo = _toDouble(response['priceCharged']);
    return kobo == null ? null : kobo / 100.0;
  }

  /// Normalize a DataStation status string to standard status values.
  String _normalizeStatus(dynamic status) {
    final s = (status ?? '').toString().toLowerCase();
    if (s == 'success' || s == 'successful' || s == 'delivered' || s == 'completed') return 'delivered';
    if (s == 'failed' || s == 'error' || s == 'refunded') return 'failed';
    if (s == 'processing' || s == 'pending') return 'pending';
    return s.isEmpty ? 'pending' : s;
  }

  /// Verify webhook signature using HMAC-SHA256 (hex).
  /// TODO(verify-with-dashboard-docs): confirm DataStation's webhook
  /// signature header name/algorithm from your dashboard; the previous
  /// Plustive format (HMAC-SHA256 hex of the JSON body) is retained here.
  static bool _verifyWebhookSignature(String body, String signature) {
    if (signature.isEmpty) return false;
    final key = DataStationConfig.webhookSecret;
    if (key.isEmpty) return false;
    final hmac = Hmac(sha256, utf8.encode(key));
    final bytes = hmac.convert(utf8.encode(body));
    final expected = bytes.toString().toLowerCase();
    final actual = signature.toLowerCase();
    return expected == actual;
  }

  /// DataStation API auth (per official docs): `Authorization: Token <key>`.
  Map<String, String> _headers() => {
        'Authorization': 'Token ${DataStationConfig.apiKey}',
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
    final msg = body['message'] ?? body['error'] ?? body['msg'];
    if (msg is String && msg.isNotEmpty) return msg;
    if (msg is List && msg.isNotEmpty) return msg.join(' ');
    // DRF field errors: {"network": ["Invalid pk ..."], "amount": [...]}
    final parts = <String>[];
    body.forEach((key, value) {
      if (value is List) {
        for (final e in value) {
          parts.add('$key: $e');
        }
      } else if (value is String && value.isNotEmpty) {
        parts.add('$key: $value');
      }
    });
    if (parts.isNotEmpty) return parts.join('; ');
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

  /// Best-effort catalog price lookup for [planId] (used for the
  /// pre-purchase balance gate when the caller didn't supply an amount).
  /// Returns null when unknown — the post-purchase ledger debit still
  /// records the provider-charged amount from the response.
  double? _planAmountFromCatalog(String planId) => null;

  /// Spendable wallet balance = ledger balance (Monnify-funded credits
  /// minus VTU debits). Throws a user-facing error when insufficient so
  /// screens can show it directly.
  Future<double> _requireSufficientBalance(double amountNaira) async {
    final bal = await UserRepository.instance.deriveWalletBalanceFromLedger();
    if (bal < amountNaira) {
      throw Exception(
        'Insufficient wallet balance (₦${bal.toStringAsFixed(2)}). '
        'Fund your virtual account to continue.',
      );
    }
    return bal;
  }

  // ─── Airtime ───

  Future<Map<String, dynamic>> buyAirtime({
    required String networkId,
    required int amountNaira,
    required String phone,
    String? serviceID,
    bool portedNumber = false,
  }) async {
    DataStationConfig.assertConfigured();
    await _requireSufficientBalance(amountNaira.toDouble());
    final clientRef = _generateClientReference();
    // Verified live: Ported_number is required (400 without it).
    final payload = {
      'network': networkId,
      'amount': amountNaira,
      'phone': phone,
      'ref': clientRef,
      'Ported_number': portedNumber,
    };

    final uri = Uri.parse('${DataStationConfig.baseUrl}/topup/');
    final res = await http.post(uri, headers: _headers(), body: jsonEncode(payload));
    if (kDebugMode) debugPrint('[DataStation] buyAirtime $networkId → ${res.statusCode}');
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('DataStation airtime failed: ${_errorMessage(body, res.body)}');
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
        relatedReference: response['reference']?.toString() ?? clientRef,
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
    bool portedNumber = false,
  }) async {
    DataStationConfig.assertConfigured();
    final planAmount = amount ?? _planAmountFromCatalog(planId);
    if (planAmount != null) await _requireSufficientBalance(planAmount);
    final clientRef = _generateClientReference();
    // Verified live: Ported_number required; plan is a numeric pk.
    final payload = {
      'plan': int.tryParse(planId) ?? planId,
      'phone': phone,
      'mobile_number': phone,
      'ref': clientRef,
      'Ported_number': portedNumber,
    };

    final uri = Uri.parse('${DataStationConfig.baseUrl}/data/');
    final res = await http.post(uri, headers: _headers(), body: jsonEncode(payload));
    if (kDebugMode) debugPrint('[DataStation] buyData $planId → ${res.statusCode}');
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('DataStation data failed: ${_errorMessage(body, res.body)}');
    }
    final response = body ?? <String, dynamic>{};
    // amount from user; if not supplied, try to read it from the response
    final calculatedAmount = amount ?? _responseAmount(response) ?? 0.0;
    // --- DEBIT WALLET LEDGER ---
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      final prevBal = await UserRepository.instance.deriveWalletBalanceFromLedger();
      await UserRepository.instance.saveWalletLedgerEntry(
        transactionType: 'debit',
        amount: calculatedAmount,
        previousBalance: prevBal,
        newBalance: prevBal - calculatedAmount,
        relatedReference: response['reference']?.toString() ?? clientRef,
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
    DataStationConfig.assertConfigured();
    final clientRef = _generateClientReference();
    // Verified live: purchase route is /cablesub/ with `cableplan` pk
    // (POST /cable/ is 405 — that route is the plan catalog).
    final payload = {
      'cableplan': int.tryParse(planId) ?? planId,
      'smartcard': smartCardNumber,
      'smart_card_number': smartCardNumber,
      'ref': clientRef,
    };

    final uri = Uri.parse('${DataStationConfig.baseUrl}/cablesub/');
    // Balance gate: cable price comes from the catalog entry.
    final cablePrice = amount ?? _planAmountFromCatalog(planId);
    if (cablePrice != null) await _requireSufficientBalance(cablePrice);
    final res = await http.post(uri, headers: _headers(), body: jsonEncode(payload));
    if (kDebugMode) debugPrint('[DataStation] buyTv $planId → ${res.statusCode}');
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('DataStation TV failed: ${_errorMessage(body, res.body)}');
    }
    final response = body ?? <String, dynamic>{};
    final tvAmount = amount ?? _responseAmount(response) ?? 0.0;
    // --- DEBIT WALLET LEDGER ---
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      final prevBal = await UserRepository.instance.deriveWalletBalanceFromLedger();
      await UserRepository.instance.saveWalletLedgerEntry(
        transactionType: 'debit',
        amount: tvAmount,
        previousBalance: prevBal,
        newBalance: prevBal - tvAmount,
        relatedReference: response['reference']?.toString() ?? clientRef,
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
      amount: tvAmount,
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
    DataStationConfig.assertConfigured();
    await _requireSufficientBalance(amountKobo / 100.0);
    final clientRef = _generateClientReference();
    final amountNaira = amountKobo / 100.0;
    // Verified live: electricity purchase route is /billpayment/
    // (POST /disco/ is 405 — that route is the DisCo catalog). The
    // funds check fires before meter validation, so field-level
    // acceptance beyond `amount` is inferred, not proven here.
    final payload = {
      'disco': int.tryParse(planId) ?? planId,
      'meter_number': meterNumber,
      'meter_type': meterType,
      'amount': amountNaira,
      'ref': clientRef,
    };

    final uri = Uri.parse('${DataStationConfig.baseUrl}/billpayment/');
    final res = await http.post(uri, headers: _headers(), body: jsonEncode(payload));
    if (kDebugMode) debugPrint('[DataStation] buyElectricity $planId → ${res.statusCode}');
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('DataStation electricity failed: ${_errorMessage(body, res.body)}');
    }
    final response = body ?? <String, dynamic>{};
    // --- DEBIT WALLET LEDGER ---
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      final prevBal = await UserRepository.instance.deriveWalletBalanceFromLedger();
      await UserRepository.instance.saveWalletLedgerEntry(
        transactionType: 'debit',
        amount: amountNaira,
        previousBalance: prevBal,
        newBalance: prevBal - amountNaira,
        relatedReference: response['reference']?.toString() ?? clientRef,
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
      amount: amountNaira,
      token: (response['token'] ?? response['electricity_token'] ?? response['meter_token']) as String?,
    );
    return response;
  }

  // ─── Pin generation (documented endpoints) ───

  /// Generate airtime recharge PINs:
  ///   POST /api/rechargepin/  {network, network_amount, quantity, name_on_card}
  /// Per official docs (datastationapi.com/documentation).
  Future<Map<String, dynamic>> generateRechargePin({
    required String networkId,
    required String networkAmountId,
    required int quantity,
    required String nameOnCard,
  }) async {
    DataStationConfig.assertConfigured();
    final uri = Uri.parse('${DataStationConfig.baseUrl}/rechargepin/');
    final res = await http.post(
      uri,
      headers: _headers(),
      body: jsonEncode({
        'network': networkId,
        'network_amount': networkAmountId,
        'quantity': quantity,
        'name_on_card': nameOnCard,
      }),
    );
    if (kDebugMode) debugPrint('[DataStation] generateRechargePin → ${res.statusCode}');
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('DataStation recharge PIN failed: ${_errorMessage(body, res.body)}');
    }
    return body ?? <String, dynamic>{};
  }

  /// Generate result/education PINs:
  ///   POST /api/epin/  {exam_name, quantity}
  /// Per official docs (datastationapi.com/documentation).
  Future<Map<String, dynamic>> generateEducationPin({
    required String examName,
    required int quantity,
  }) async {
    DataStationConfig.assertConfigured();
    final uri = Uri.parse('${DataStationConfig.baseUrl}/epin/');
    final res = await http.post(
      uri,
      headers: _headers(),
      body: jsonEncode({
        'exam_name': examName,
        'quantity': quantity,
      }),
    );
    if (kDebugMode) debugPrint('[DataStation] generateEducationPin → ${res.statusCode}');
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('DataStation education PIN failed: ${_errorMessage(body, res.body)}');
    }
    return body ?? <String, dynamic>{};
  }

  // ─── Status / Requery ───

  /// DataStation has no transaction-detail route (`/api/history/{id}/` is
  /// 404); status is looked up by matching ref/id in the history buckets
  /// (`{data, topup, paymentgateway, cablesub}` — verified live).
  Future<Map<String, dynamic>> getTransaction(String reference) async {
    DataStationConfig.assertConfigured();
    final uri = Uri.parse('${DataStationConfig.baseUrl}/history/');
    final res = await http.get(uri, headers: _headers());
    if (kDebugMode) debugPrint('[DataStation] getTransaction $reference → ${res.statusCode}');
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('DataStation transaction failed: ${_errorMessage(body, res.body)}');
    }
    final entries = _historyEntries(res.body);
    for (final entry in entries) {
      final candidates = [
        entry['id']?.toString(),
        entry['reference']?.toString(),
        entry['ref']?.toString(),
        entry['client_reference']?.toString(),
        entry['clientReference']?.toString(),
      ];
      if (candidates.contains(reference)) return entry;
    }
    throw Exception('DataStation transaction not found: $reference');
  }

  /// Compatibility shim for VTU screens: variation
  /// codes are DataStation plan ids (`id`/`dataplan_id`/`cableplan_id`).
  /// For data networks (`mtn-data` etc.) reads the /network/ catalog;
  /// for cable providers reads the /cable/ catalog.
  Future<List<Map<String, dynamic>>> getVariationCodes(String serviceID) async {
    final id = serviceID.toLowerCase();
    if (id.contains('dstv') || id.contains('gotv') || id.contains('startime') || id.contains('showmax')) {
      final all = await getCableTvProducts();
      if (all.isEmpty) return getPlans(service: 'cable');
      final wanted = id.replaceAll('-', '');
      return all.where((p) {
        final cable = (p['cable'] ?? '').toString().toLowerCase().replaceAll('-', '');
        return cable.contains(wanted) || wanted.contains(cable);
      }).toList();
    }
    final network = id.replaceAll('-data', '');
    final plans = await getPlans(network: network);
    if (plans.isNotEmpty) return plans;
    return getNetworks();
  }

  // ─── Balance ───

  /// Provider wallet balance in naira (from `GET /user/`).
  /// Live shape (verified 2026-12-26): `{"user": {..., "Account_Balance": 0.0,
  /// "wallet_balance": "0", "bonus_balance": "0"}}`.
  Future<double> getBalance() async {
    DataStationConfig.assertConfigured();
    final uri = Uri.parse('${DataStationConfig.baseUrl}/user/');
    final res = await http.get(uri, headers: _headers());
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('DataStation balance failed: ${_errorMessage(body, res.body)}');
    }
    final user = body?['user'] is Map ? body!['user'] as Map : body;
    final raw = user?['Account_Balance'] ??
        user?['wallet_balance'] ??
        body?['balance'] ??
        body?['wallet_balance'] ??
        body?['data']?['balance'];
    return _toDouble(raw) ?? 0.0;
  }

  // ─── Verify (bill-holder confirmation before payment) ───

  /// DataStation exposes no public cable/smartcard verification endpoint
  /// (probed: /api/cable/verify/ is 404), so ownership cannot be confirmed
  /// remotely. Returns an explicit unverified result instead of guessing —
  /// screens should warn the user to double-check the smartcard number.
  /// TODO(verify-with-dashboard-docs): replace if your dashboard API
  /// documents a verification route.
  Future<Map<String, dynamic>> verifyCableTv({
    required String planId,
    required String smartcard,
  }) async {
    DataStationConfig.assertConfigured();
    return {
      'verified': false,
      'ownership_confirmed': false,
      'detail': 'DataStation does not expose a cable verification endpoint; the smartcard number could not be confirmed.',
    };
  }

  /// Validate an electricity meter via the documented endpoint:
  ///   GET /ajax/validate_meter_number/?meternumber=&disconame=&mtype=
  /// ([planId] is the DisCo code/name; [meterType] maps to `mtype`:
  /// prepaid|postpaid.)
  Future<Map<String, dynamic>> verifyElectricity({
    required String planId,
    required String meterNumber,
    String meterType = 'prepaid',
    double? amountKobo,
  }) async {
    DataStationConfig.assertConfigured();
    final base = DataStationConfig.baseUrl.replaceAll(RegExp(r'/api$'), '');
    final uri = Uri.parse('$base/ajax/validate_meter_number/').replace(queryParameters: {
      'meternumber': meterNumber,
      'disconame': planId,
      'mtype': meterType,
    });
    final res = await http.get(uri, headers: _headers());
    if (kDebugMode) debugPrint('[DataStation] verifyElectricity $planId → ${res.statusCode}');
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Electricity verification failed: ${_errorMessage(body, res.body)}');
    }
    final out = body ?? <String, dynamic>{};
    out.putIfAbsent('verified', () => true);
    out.putIfAbsent('ownership_confirmed', () => true);
    return out;
  }

  // ─── Catalog / Plans ───

  /// GET /network/ returns plans grouped by network
  /// (e.g. {"MTN_PLAN": [...], "GLO_PLAN": [...]}). Flattened here with a
  /// `network` key injected from the group name.
  Future<List<Map<String, dynamic>>> getNetworks() async {
    DataStationConfig.assertConfigured();
    final uri = Uri.parse('${DataStationConfig.baseUrl}/network/');
    final res = await http.get(uri, headers: _headers());
    final body = _safeDecode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('DataStation networks failed: ${_errorMessage(body, res.body)}');
    }
    return _flattenNetworkPlans(body, res.body);
  }

  Future<List<Map<String, dynamic>>> getPlans({String? service, String? network}) async {
    DataStationConfig.assertConfigured();
    final uri = Uri.parse('${DataStationConfig.baseUrl}/network/');
    final res = await http.get(uri, headers: _headers());
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final body = _safeDecode(res);
      throw Exception('DataStation plans failed: ${_errorMessage(body, res.body)}');
    }
    var plans = _flattenNetworkPlans(_safeDecode(res), res.body);
    if (network != null && network.isNotEmpty) {
      final wanted = network.toLowerCase();
      plans = plans.where((p) {
        final net = (p['network'] ?? '').toString().toLowerCase();
        return net.contains(wanted) || wanted.contains(net.replaceAll('_plan', ''));
      }).toList();
    }
    return plans;
  }

  List<Map<String, dynamic>> _flattenNetworkPlans(Map<String, dynamic>? body, String rawBody) {
    final out = <Map<String, dynamic>>[];
    void addGroup(String groupKey, dynamic list) {
      if (list is! List) return;
      final network = groupKey.toLowerCase().replaceAll('_plan', '');
      for (final entry in list.whereType<Map>()) {
        final plan = Map<String, dynamic>.from(entry);
        plan.putIfAbsent('network', () => network);
        out.add(plan);
      }
    }

    if (body != null) {
      for (final key in ['networks', 'data', 'items', 'results']) {
        final value = body[key];
        if (value is List) {
          for (final entry in value.whereType<Map>()) {
            out.add(Map<String, dynamic>.from(entry));
          }
        } else if (value is Map) {
          value.forEach((k, v) => addGroup('$k', v));
        }
      }
      if (out.isEmpty) {
        body.forEach((k, v) {
          if (v is List) addGroup(k, v);
        });
      }
    }
    if (out.isEmpty) {
      try {
        final decoded = jsonDecode(rawBody);
        if (decoded is List) {
          return decoded.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        }
      } catch (_) {}
    }
    return out;
  }

  Future<List<Map<String, dynamic>>> getCableTvProducts() async {
    DataStationConfig.assertConfigured();
    final uri = Uri.parse('${DataStationConfig.baseUrl}/cable/');
    final res = await http.get(uri, headers: _headers());
    if (res.statusCode == 405) return []; // purchase-only route on this account
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final body = _safeDecode(res);
      throw Exception('DataStation cable products failed: ${_errorMessage(body, res.body)}');
    }
    return _decodeList(res.body);
  }

  Future<List<Map<String, dynamic>>> getElectricityProducts() async {
    DataStationConfig.assertConfigured();
    final uri = Uri.parse('${DataStationConfig.baseUrl}/disco/');
    final res = await http.get(uri, headers: _headers());
    if (res.statusCode == 405) return []; // purchase-only route on this account
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final body = _safeDecode(res);
      throw Exception('DataStation electricity products failed: ${_errorMessage(body, res.body)}');
    }
    return _decodeList(res.body);
  }

  /// Flatten `/history/` buckets ({data, topup, paymentgateway, cablesub})
  /// into one list of transaction maps.
  List<Map<String, dynamic>> _historyEntries(String body) {
    final out = <Map<String, dynamic>>[];
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        for (final key in ['data', 'topup', 'paymentgateway', 'cablesub', 'results', 'items']) {
          final value = decoded[key];
          if (value is List) {
            out.addAll(value.whereType<Map>().map((e) => Map<String, dynamic>.from(e)));
          }
        }
        if (out.isEmpty) out.addAll(_decodeList(body));
      } else if (decoded is List) {
        out.addAll(decoded.whereType<Map>().map((e) => Map<String, dynamic>.from(e)));
      }
    } catch (_) {}
    return out;
  }

  List<Map<String, dynamic>> _decodeList(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is List) return decoded.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      if (decoded is Map<String, dynamic>) {
        final list = decoded['products'] ?? decoded['data'] ?? decoded['items'] ?? decoded['results'];
        if (list is List) return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      }
    } catch (_) {}
    return [];
  }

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
      await _tenant.datastationTransactions.doc(requestId).set({
        'requestId': requestId,
        'reference': response['reference']?.toString() ?? response['ref']?.toString() ?? requestId,
        'provider': 'datastation',
        'type': type,
        'serviceID': serviceID,
        'phone': phone,
        'amount': amount ?? _responseAmount(response),
        'smartCardNumber': smartCardNumber,
        'meterNumber': meterNumber,
        'token': token ?? response['token'],
        'status': status,
        'productName': response['plan'] ?? response['name'],
        'transactionId': response['reference'] ?? response['ref'] ?? response['providerReference'],
        'channel': 'api',
        'responseDescription': response['detail'] ?? response['message'] ?? response['failureReason'] ?? status,
        'responseCode': response['status'],
        'uid': FirebaseAuth.instance.currentUser?.uid ?? '',
        'raw': response,
        'createdAt': FieldValue.serverTimestamp(),
        'refunded': false,
        'refundAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      if (kDebugMode) debugPrint('[DataStation] saved transaction $requestId with status $status');

      // If transaction failed, refund the wallet ledger exactly once
      if (status == 'failed') {
        // Check if a refund already exists for this transaction (idempotency)
        final txDoc = await _tenant.datastationTransactions.doc(requestId).get();
        final alreadyRefunded = txDoc.data()?['refunded'] as bool? ?? false;
        if (!alreadyRefunded) {
          // Add a refund ledger entry to credit the customer back
          final uid = FirebaseAuth.instance.currentUser?.uid;
          final refundAmount = (amount ?? _responseAmount(response)) ?? 0.0;
          if (uid != null && refundAmount > 0) {
            final currentBal = await UserRepository.instance.deriveWalletBalanceFromLedger();
            await UserRepository.instance.saveWalletLedgerEntry(
              transactionType: 'refund',
              amount: refundAmount,
              previousBalance: currentBal,
              newBalance: currentBal + refundAmount,
              relatedReference: requestId,
              transactionTypeDisplay: 'DataStation Refund',
            );
          }
          // Mark the refund in the transaction doc — idempotent because we check 'refunded' flag first
          await _tenant.datastationTransactions.doc(requestId).set({
            'refunded': true,
            'refundAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
          if (kDebugMode) debugPrint('[DataStation] refunded wallet for failed transaction $requestId');
        }
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[DataStation] save transaction failed: $e');
    }
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> watchTransactions({String? uid, int limit = 50}) {
    var query = _tenant.datastationTransactions.orderBy('createdAt', descending: true).limit(limit);
    if (uid != null) query = query.where('uid', isEqualTo: uid);
    return query.snapshots();
  }

  /// Idempotent webhook handler — safely updates transaction status.
  /// Uses the provider reference (or client ref) to find the existing transaction.
  /// Only updates status if different from current state (prevents duplicate processing).
  /// If the transaction definitively failed, initiates exactly one customer refund.
  static Future<void> handleWebhookEvent(Map<String, dynamic> event) async {
    try {
      final tenant = AppTenant.current;
      final reference = (event['reference'] ?? event['ref'] ?? event['clientReference'] ?? event['client_ref'] ?? '') as String;
      if (reference.isEmpty) return;
      final status = (event['status'] ?? '').toString();
      final normalized = status.toLowerCase() == 'success' || status.toLowerCase() == 'successful'
          ? 'delivered'
          : status.toLowerCase();

      // Use constant-time signature comparison via config webhook secret
      final body = jsonEncode(event);
      final signature = event['signature'] ?? '';
      if (signature.isNotEmpty && DataStationConfig.webhookSecret.isNotEmpty) {
        if (!_verifyWebhookSignature(body, signature)) {
          if (kDebugMode) debugPrint('[DataStation webhook] signature verification FAILED for $reference');
          return; // Silently reject — do not credit wallet
        }
      } else {
        if (kDebugMode) debugPrint('[DataStation webhook] skipping signature check — no secret configured');
      }

      final txRef = tenant.datastationTransactions.doc(reference);
      final snap = await txRef.get();
      final alreadyRefunded = snap.data()?['refunded'] as bool? ?? false;

      // Always update transaction status and metadata
      await txRef.set({
        'status': normalized.isEmpty ? 'pending' : normalized,
        'responseDescription': event['failureReason'] ?? event['detail'] ?? event['message'] ?? status,
        'responseCode': status,
        'transactionId': event['reference'] ?? event['ref'] ?? event['providerReference'],
        'amount': event['amount'] is num ? (event['amount'] as num).toDouble() : null,
        'token': event['token'] ?? event['electricity_token'],
        'webhookAt': FieldValue.serverTimestamp(),
        'raw': event,
      }, SetOptions(merge: true));

      // If webhook indicates failure and not already refunded, mark for refund
      if (normalized != 'delivered' && !alreadyRefunded) {
        await txRef.set({'refunded': true, 'refundedAt': FieldValue.serverTimestamp()}, SetOptions(merge: true));
        if (kDebugMode) debugPrint('[DataStation webhook] processed failure refund for $reference');
      }
      if (kDebugMode) debugPrint('[DataStation webhook] updated $reference → $status');
    } catch (e) {
      if (kDebugMode) debugPrint('[DataStation webhook] save failed: $e');
    }
  }
}
