import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';

/// Maps an auth/exception object to a short, friendly, non-technical message
/// safe to show end users. Never leaks stack traces, codes, or raw server text.
String friendlyAuthMessage(Object error) {
  if (error is FirebaseAuthException) {
    switch (error.code) {
      case 'invalid-email':
        return 'That email address looks invalid. Please check and try again.';
      case 'user-disabled':
        return 'This account has been disabled. Please contact support.';
      case 'user-not-found':
      case 'wrong-password':
      case 'invalid-credential':
        return 'Incorrect email or password. Please try again.';
      case 'email-already-in-use':
        return 'An account with this email already exists. Try logging in instead.';
      case 'weak-password':
        return 'Your password is too weak. Please use at least 6 characters.';
      case 'too-many-requests':
        return 'Too many attempts. Please wait a moment and try again.';
      case 'network-request-failed':
        return 'No internet connection. Check your network and try again.';
      case 'account-exists-with-different-credential':
        return 'This email is registered with a different sign-in method. Please use that method.';
      case 'provider-already-linked':
      case 'credential-already-in-use':
        return 'This account is already linked. Please try signing in instead.';
      case 'requires-recent-login':
        return 'For your security, please log in again to continue.';
      case 'operation-not-allowed':
        return 'This sign-in method is currently unavailable. Please try another way.';
      case 'cancelled':
        return 'Sign-in was cancelled.';
      default:
        return 'Something went wrong. Please try again.';
    }
  }
  return 'Something went wrong. Please try again.';
}

/// Simple wrapper around FirebaseAuth for the app.
class AuthService {
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final GoogleSignIn _googleSignIn = GoogleSignIn();

  Stream<User?> get authStateChanges => _auth.authStateChanges();
  User? get currentUser => _auth.currentUser;

  Future<UserCredential> signUp({
    required String email,
    required String password,
  }) =>
      _auth.createUserWithEmailAndPassword(email: email, password: password);

  Future<UserCredential> signIn({
    required String email,
    required String password,
  }) =>
      _auth.signInWithEmailAndPassword(email: email, password: password);

  /// Google Sign-In for project 964930079549 (regentsspace)
  /// Web uses same OAuth client as Firebase; Android needs SHA-1 registered.
  Future<UserCredential> signInWithGoogle() async {
    // Disconnect first to force account picker (instead of auto-restoring last account)
    // Ignores error when no existing session (first-time or after signOut)
    try { await _googleSignIn.disconnect(); } catch (_) {}
    // Trigger native / web popup
    final GoogleSignInAccount? googleUser = await _googleSignIn.signIn();
    if (googleUser == null) {
      throw FirebaseAuthException(code: 'cancelled', message: 'Sign in cancelled');
    }
    final GoogleSignInAuthentication googleAuth = await googleUser.authentication;
    final credential = GoogleAuthProvider.credential(
      accessToken: googleAuth.accessToken,
      idToken: googleAuth.idToken,
    );
    return await _auth.signInWithCredential(credential);
  }

  Future<void> signOutGoogle() async {
    await _googleSignIn.signOut();
    await _auth.signOut();
  }

  Future<void> signOut() => _auth.signOut();

  Future<void> sendPasswordReset(String email) =>
      _auth.sendPasswordResetEmail(email: email);

  /// Send verification email to currently signed-in user
  Future<void> sendEmailVerification() async {
    final user = _auth.currentUser;
    if (user == null) throw FirebaseAuthException(code: 'no-current-user', message: 'No signed-in user');
    if (user.emailVerified) return;
    await user.sendEmailVerification();
  }

  /// Whether [user] may enter the app (verification gate).
  ///
  /// - Google users: always verified (Google asserts the email).
  /// - Firebase link verification (`emailVerified`): verified.
  /// - OTP verification: the Cloudflare Worker sets
  ///   `users/{uid}.emailVerifiedOtp` in Firestore: verified.
  ///
  /// Returns false only on a *definitive* unverified result. If the
  /// Firestore check itself fails (offline/timeout) it fails open
  /// (returns true) so a network blip never bricks a legitimate user —
  /// the check re-runs at the next cold start/login, and unverified
  /// users reached this way still see the dashboard verification banner.
  Future<bool> isVerifiedForAccess(User user) async {
    if (user.providerData.any((p) => p.providerId == 'google.com')) return true;
    if (user.emailVerified) return true;
    if (user.email == null) return true;
    try {
      final snap = await FirebaseFirestore.instance
          .doc('users/${user.uid}')
          .get()
          .timeout(const Duration(seconds: 6));
      return snap.data()?['emailVerifiedOtp'] == true;
    } catch (_) {
      return true;
    }
  }

  /// Reload current user to get fresh emailVerified state
  Future<bool> reloadAndCheckVerified() async {
    final user = _auth.currentUser;
    if (user == null) return false;
    await user.reload();
    return FirebaseAuth.instance.currentUser?.emailVerified ?? false;
  }
}
