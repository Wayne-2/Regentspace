import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regentspace/service/auth_service.dart';

void main() {
  group('friendlyAuthMessage', () {
    test('does not reveal whether an account exists', () {
      final notFound = friendlyAuthMessage(
        FirebaseAuthException(code: 'user-not-found'),
      );
      final wrongPassword = friendlyAuthMessage(
        FirebaseAuthException(code: 'wrong-password'),
      );
      final invalidCredential = friendlyAuthMessage(
        FirebaseAuthException(code: 'invalid-credential'),
      );

      expect(notFound, wrongPassword);
      expect(wrongPassword, invalidCredential);
      expect(notFound, contains('Incorrect email or password'));
    });

    test('maps recent-login and network failures', () {
      expect(
        friendlyAuthMessage(FirebaseAuthException(code: 'requires-recent-login')),
        contains('log in again'),
      );
      expect(
        friendlyAuthMessage(FirebaseAuthException(code: 'network-request-failed')),
        contains('No internet connection'),
      );
    });

    test('falls back safely for unknown errors', () {
      expect(
        friendlyAuthMessage(StateError('boom')),
        'Something went wrong. Please try again.',
      );
    });
  });
}
