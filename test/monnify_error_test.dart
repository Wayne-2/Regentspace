import 'package:flutter_test/flutter_test.dart';
import 'package:regentspace/service/monnify_error.dart';

void main() {
  group('MonnifyException.fromHttp', () {
    test('parses direct Monnify 400 envelope', () {
      final e = MonnifyException.fromHttp(
        operation: 'createReservedAccount',
        endpoint: 'https://sandbox.monnify.com/api/v2/bank-transfer/reserved-accounts',
        monnifyEndpoint: 'POST /api/v2/bank-transfer/reserved-accounts',
        statusCode: 400,
        body: '{"requestSuccessful":false,"responseMessage":"cannot be empty","responseCode":"99"}',
        requestContext: const {'accountName': 'Test'},
      );
      expect(e.monnifyHttpStatus, 400);
      expect(e.monnifyResponseCode, '99');
      expect(e.monnifyResponseMessage, 'cannot be empty');
      expect(e.shortTitle, contains('HTTP 400'));
      expect(e.shortTitle, contains('code 99'));
    });

    test('unwraps Railway 502 wrapper and recovers Monnify status', () {
      final e = MonnifyException.fromHttp(
        operation: 'createReservedAccount',
        endpoint: 'https://regentspace-functions-production.up.railway.app/monnifyCreateReservedAccount',
        monnifyEndpoint: 'POST /api/v2/bank-transfer/reserved-accounts (via proxy)',
        statusCode: 502,
        body: '{"error":"Monnify 422: {\\"requestSuccessful\\":false,\\"responseMessage\\":\\"BVN or NIN is required.\\",\\"responseCode\\":\\"99\\"}"}',
        requestContext: const {'accountName': 'Test'},
      );
      expect(e.httpStatus, 502);
      expect(e.monnifyHttpStatus, 422);
      expect(e.monnifyResponseMessage, 'BVN or NIN is required.');
    });

    test('parses structured backend missing_fields error', () {
      final e = MonnifyException.fromHttp(
        operation: 'createReservedAccount',
        endpoint: 'https://proxy.example/monnifyCreateReservedAccount',
        monnifyEndpoint: 'POST /api/v2/bank-transfer/reserved-accounts',
        statusCode: 400,
        body: '{"error":"missing_fields","message":"Missing required field(s): accountName","missing":["accountName"]}',
        requestContext: const {},
      );
      expect(e.monnifyResponseMessage, contains('accountName'));
      expect(e.supportReport, contains('Missing required field'));
    });

    test('parses structured account_exists 409', () {
      final e = MonnifyException.fromHttp(
        operation: 'createReservedAccount',
        endpoint: 'https://proxy.example/monnifyCreateReservedAccount',
        monnifyEndpoint: 'POST /api/v2/bank-transfer/reserved-accounts',
        statusCode: 409,
        body: '{"error":"account_exists","message":"Customer already has a reserved account","monnifyStatus":422,"monnifyResponseCode":"99","monnifyResponseMessage":"cannot reserve more"}',
        requestContext: const {},
      );
      expect(e.httpStatus, 409);
      expect(e.monnifyResponseCode, '99');
      expect(e.monnifyResponseMessage, 'cannot reserve more');
    });
  });

  group('sanitizeMonnifyPayload / support report', () {
    test('masks BVN and drops secrets', () {
      final e = MonnifyException.fromHttp(
        operation: 'createReservedAccount',
        endpoint: 'https://sandbox.monnify.com/api/v2/bank-transfer/reserved-accounts',
        monnifyEndpoint: 'POST /api/v2/bank-transfer/reserved-accounts',
        statusCode: 400,
        body: '{"requestSuccessful":false,"responseMessage":"x","responseCode":"99"}',
        requestContext: const {
          'accountName': 'Test User',
          'bvn': '12345678901',
          'secretKey': 'SHOULD_NOT_APPEAR',
          'Authorization': 'Bearer SHOULD_NOT_APPEAR_EITHER',
          'contractCode': '7059707855',
        },
      );
      final report = e.supportReport;
      expect(report, isNot(contains('12345678901')));
      expect(report, isNot(contains('SHOULD_NOT_APPEAR')));
      expect(report, contains('Test User'));
      expect(report, contains('7059707855'));
    });

    test('local exception report notes request not sent', () {
      final e = MonnifyException.local(
        operation: 'createReservedAccount',
        message: 'Missing customer email/name',
        requestContext: const {'customerEmail': ''},
      );
      expect(e.supportReport, contains('createReservedAccount'));
      expect(e.supportReport, contains('no response body'));
    });
  });
}
