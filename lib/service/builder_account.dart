import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

/// Per-account identity for the `regentspace-builder` project.
///
/// The regentspace app and the generated apps live in two different Firebase
/// projects, so a uid from the regentspace project can never be validated
/// against a token from the builder project. To let the builder project's rules
/// scope data to the regentspace account that owns it, the platform signs into
/// the builder project with a dedicated account per regentspace account:
///
///   `owner-<random hex>@platform.regentspace.app`
///
/// Both the address and the password are random and are kept in the regentspace
/// project's own user document (`users/{uid}.builderAccount`), which only that
/// account can read. Every device of the account therefore signs in as the same
/// builder account, so the builder uid — which the rules key ownership on, since
/// it is random and unforgeable — stays stable.
class BuilderAccount {
  BuilderAccount._();

  static const String ownerDomain = 'platform.regentspace.app';
  static const String credentialField = 'builderAccount';

  static final Random _random = Random.secure();

  /// A fresh builder-project address for a platform account.
  static String _newOwnerEmail() => 'owner-${_randomHex(16)}@$ownerDomain';

  static String _randomHex(int bytes) {
    const chars = '0123456789abcdef';
    return List.generate(bytes * 2, (_) => chars[_random.nextInt(chars.length)]).join();
  }

  static String _generatePassword() {
    const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    return List.generate(32, (_) => chars[_random.nextInt(chars.length)]).join();
  }

  /// True when [email] is a platform owner address.
  ///
  /// Must match the pattern the builder project's rules use, so the client and
  /// the rules agree on what counts as a platform account.
  static bool isOwnerEmail(String? email) {
    if (email == null) return false;
    final at = email.indexOf('@');
    if (at <= 0) return false;
    final local = email.substring(0, at);
    final domain = email.substring(at + 1);
    if (domain != ownerDomain) return false;
    if (!local.startsWith('owner-')) return false;
    final hex = local.substring('owner-'.length);
    if (hex.isEmpty) return false;
    return RegExp(r'^[0-9a-f]+$').hasMatch(hex);
  }

  /// The builder-project uid of the signed-in platform account.
  ///
  /// This is the value the builder project's rules compare against the
  /// `ownerUid` stored on app documents, so it must be the uid of the platform
  /// owner account rather than any other builder-project user.
  static String? ownerUid(FirebaseApp app) {
    try {
      final user = FirebaseAuth.instanceFor(app: app).currentUser;
      if (user == null || !isOwnerEmail(user.email)) return null;
      return user.uid;
    } catch (_) {
      return null;
    }
  }

  /// Makes sure a builder-project account exists for [regentspaceUid] and signs
  /// the [app] auth instance in as that account.
  static Future<void> ensureSignedIn({
    required FirebaseApp app,
    required String regentspaceUid,
  }) async {
    final auth = FirebaseAuth.instanceFor(app: app);
    final profileDoc = FirebaseFirestore.instance.collection('users').doc(regentspaceUid);

    // Already signed in as a platform account?
    final current = auth.currentUser;
    if (current != null && isOwnerEmail(current.email)) return;

    // Reuse the stored credential when we have one.
    String? email;
    String? password;
    try {
      final snap = await profileDoc.get();
      final stored = snap.data()?[credentialField] as Map<String, dynamic>?;
      email = stored?['email'] as String?;
      password = stored?['password'] as String?;
    } catch (e) {
      debugPrint('[BuilderAccount] credential read failed: $e');
    }

    if (email != null && password != null && email.isNotEmpty && password.isNotEmpty) {
      try {
        await auth.signInWithEmailAndPassword(email: email, password: password);
        return;
      } on FirebaseAuthException catch (e) {
        if (e.code != 'user-not-found' && e.code != 'invalid-credential') rethrow;
        debugPrint('[BuilderAccount] stored credential unusable (${e.code}), recreating');
      }
    }

    // Create the builder account, then persist the credential so the next
    // device signs in as the same identity.
    final newEmail = _newOwnerEmail();
    final newPassword = _generatePassword();
    await auth.createUserWithEmailAndPassword(email: newEmail, password: newPassword);

    await profileDoc.set({
      credentialField: {
        'email': newEmail,
        'password': newPassword,
        'createdAt': FieldValue.serverTimestamp(),
      },
    }, SetOptions(merge: true));
  }
}
