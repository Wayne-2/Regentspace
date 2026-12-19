import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import '../navigator.dart';
import '../service/auth_service.dart';
import '../service/otp_service.dart';
import '../service/monnify_service.dart';
import '../service/monnify_error.dart';
import '../service/app_notifications.dart';
import 'login.dart';
import '../service/user_repository.dart';

/// Full verification screen — shows emailVerified status and lets the
/// user resend the link or refresh.
/// For password sign-ups: emailVerified is false until they click the link.
/// For Google sign-ups: this screen shows already-verified badge.
class Verificationpage extends StatefulWidget {
  final String email;
  final bool showPhonePrompt;
  const Verificationpage({super.key, required this.email, this.showPhonePrompt = false});

  @override
  State<Verificationpage> createState() => _VerificationpageState();
}

class _VerificationpageState extends State<Verificationpage> {
  bool _isVerified = FirebaseAuth.instance.currentUser?.emailVerified ?? false;
  bool _sending = false;
  bool _checking = false;
  Timer? _pollTimer;

  // OTP mode (Cloudflare Worker configured): user enters the emailed
  // 6-digit code instead of tapping a Firebase link. The Worker marks
  // users/{uid}.emailVerifiedOtp, which _checkOtpFlag()/the dashboard read.
  bool _otpMode = false;
  final TextEditingController _codeController = TextEditingController();
  bool _verifying = false;
  int _cooldown = 0;
  Timer? _cooldownTimer;

  // Phone collection for Google users (phone not in Google API)
  final TextEditingController _phoneController = TextEditingController();
  bool _phoneSaving = false;
  bool _phoneNeeded = false;

  @override
  void initState() {
    super.initState();
    _isVerified = FirebaseAuth.instance.currentUser?.emailVerified ?? false;
    _otpMode = OtpService.isConfigured;
    if (widget.showPhonePrompt) {
      _phoneNeeded = true; // caller already knows phone missing
    } else {
      _checkPhoneNeeded();
    }
    if (_otpMode && !_isVerified) {
      _checkOtpFlag();
    } else if (!_otpMode) {
      // Legacy link flow: auto-poll so the user doesn't have to tap manually.
      // (In OTP mode verification is confirmed synchronously by the code
      // entry below — polling Firebase emailVerified would never flip.)
      _pollTimer = Timer.periodic(const Duration(seconds: 3), (_) => _silentReload());
    }
  }

  Future<void> _checkOtpFlag() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    try {
      final snap = await UserRepository.instance.getUser(uid);
      if (snap.data()?['emailVerifiedOtp'] == true && mounted) {
        setState(() => _isVerified = true);
      }
    } catch (_) {}
  }

  Future<void> _checkPhoneNeeded() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final needs = await UserRepository.instance.needsPhone(uid);
    if (!mounted) return;
    setState(() => _phoneNeeded = needs);
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _cooldownTimer?.cancel();
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _silentReload() async {
    if (_isVerified || !mounted) return;
    try {
      await FirebaseAuth.instance.currentUser?.reload();
      final v = FirebaseAuth.instance.currentUser?.emailVerified ?? false;
      if (v && mounted) {
        setState(() => _isVerified = true);
        // Update Firestore mirror
        try {
          final u = FirebaseAuth.instance.currentUser;
          if (u != null) await UserRepository.instance.touchLogin(u);
        } catch (_) {}
        await _ensureVirtualAccount();
        _pollTimer?.cancel();
      }
    } catch (_) {}
  }

  Future<void> _checkNow() async {
    setState(() => _checking = true);
    try {
      final v = await AuthService().reloadAndCheckVerified();
      if (!mounted) return;
      setState(() {
        _isVerified = v;
        _checking = false;
      });
      if (v) {
        try {
          final u = FirebaseAuth.instance.currentUser;
          if (u != null) await UserRepository.instance.touchLogin(u);
        } catch (_) {}
        await _ensureVirtualAccount();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Email verified ✓'), backgroundColor: Color(0xFF740690)),
        );
        _pollTimer?.cancel();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Not verified yet. Check your inbox and spam folder.'), backgroundColor: Color(0xFF740690)),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _checking = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(friendlyAuthMessage(e)), backgroundColor: const Color(0xFF740690)),
      );
    }
  }

  Future<void> _resend() async {
    setState(() => _sending = true);
    try {
      await AuthService().sendEmailVerification();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Verification email resent to ${widget.email}'), backgroundColor: const Color(0xFF740690)),
      );
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(friendlyAuthMessage(e)), backgroundColor: const Color(0xFF740690)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(friendlyAuthMessage(e)), backgroundColor: const Color(0xFF740690)),
      );
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  String _friendly(Object e) => e is OtpException ? e.message : friendlyAuthMessage(e);

  Future<void> _verifyOtpCode() async {
    final code = _codeController.text.trim();
    if (code.length != 6) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter the 6-digit code from your email'), backgroundColor: Color(0xFF740690)),
      );
      return;
    }
    setState(() => _verifying = true);
    try {
      await OtpService.instance.verifyOtp(
        email: widget.email,
        purpose: 'verify',
        code: code,
        uid: FirebaseAuth.instance.currentUser?.uid,
      );
      if (!mounted) return;
      setState(() => _isVerified = true);
      try {
        final u = FirebaseAuth.instance.currentUser;
        if (u != null) await UserRepository.instance.touchLogin(u);
      } catch (_) {}
      await _ensureVirtualAccount();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Email verified ✓'), backgroundColor: Color(0xFF740690)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_friendly(e)), backgroundColor: const Color(0xFF740690)),
      );
    } finally {
      if (mounted) setState(() => _verifying = false);
    }
  }

  Future<void> _resendOtp() async {
    setState(() => _sending = true);
    try {
      await OtpService.instance.sendOtp(email: widget.email, purpose: 'verify');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Verification code sent to ${widget.email}'), backgroundColor: const Color(0xFF740690)),
      );
      _cooldownTimer?.cancel();
      setState(() => _cooldown = 30);
      _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) {
          t.cancel();
          return;
        }
        setState(() => _cooldown--);
        if (_cooldown <= 0) t.cancel();
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_friendly(e)), backgroundColor: const Color(0xFF740690)),
      );
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _savePhone() async {
    final phone = _phoneController.text.trim();
    if (phone.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter your mobile number'), backgroundColor: Color(0xFF740690)),
      );
      return;
    }
    if (phone.length < 10) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a valid phone number'), backgroundColor: Color(0xFF740690)),
      );
      return;
    }
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    setState(() => _phoneSaving = true);
    try {
      await UserRepository.instance.updateProfile(uid, {'phone': phone});
      if (!mounted) return;
      setState(() {
        _phoneNeeded = false;
        _phoneSaving = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Phone number saved ✓'), backgroundColor: Color(0xFF740690)),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _phoneSaving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("We couldn't save your phone number. Please try again."), backgroundColor: Color(0xFF740690)),
      );
    }
  }

  bool _virtualAccountEnsured = false;

  /// Email-signup users get their Monnify virtual account only *after*
  /// verification (deferred from signup — unverified accounts must not
  /// receive bank details). Idempotent within this page session.
  Future<void> _ensureVirtualAccount() async {
    if (_virtualAccountEnsured) return;
    _virtualAccountEnsured = true;
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    try {
      final existing = await MonnifyService.instance.getUserAccountsOnce(user.uid);
      if (existing is List && existing.isNotEmpty) return;
      final snap = await UserRepository.instance.getUser(user.uid);
      final data = snap.data() ?? {};
      var name = (data['username'] ?? user.displayName ?? user.email?.split('@').first ?? 'User').toString().trim();
      if (name.isEmpty) name = 'User';
      final doc = await MonnifyService.instance.createReservedAccount(
        accountName: name,
        customerEmail: user.email ?? widget.email,
        customerName: name,
        getAllAvailableBanks: true,
      );
      await AppNotifications.virtualAccountCreated(
        bankName: (doc['primaryBankName'] ?? 'Monnify').toString(),
        accountNumber: (doc['primaryAccountNumber'] ?? '').toString(),
      );
    } catch (e) {
      debugPrint('Deferred virtual account creation failed:\n${monnifySupportReportFor(e)}');
    }
  }

  Future<void> _signOutToLogin() async {
    await AuthService().signOut();
    if (!mounted) return;
    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const Loginpage()));
  }

  void _continue() {
    // Hard gate: unverified users cannot enter the app (no skip anymore).
    // Phone prompt (Google users) still blocks until saved.
    if (_phoneNeeded) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please add your phone number before continuing'), backgroundColor: Color(0xFF740690)),
      );
      return;
    }
    if (!_isVerified) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please verify your email to continue'), backgroundColor: Color(0xFF740690)),
      );
      return;
    }
    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const RegentBottomNav()));
  }

  @override
  Widget build(BuildContext context) {
    // Hard gate: Android/system back must not slip past verification into
    // any underlying app route. The only way out is verifying (→ app) or
    // signing out (→ login).
    return PopScope(
      canPop: false,
      child: Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Color(0xFF740690)),
          onPressed: _signOutToLogin,
        ),
        title: const Text('Verify your email', style: TextStyle(fontFamily: 'DMSans', color: Color(0xFF2E0342), fontWeight: FontWeight.w700)),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Status card
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: _isVerified ? const Color(0xFFE8F5E9) : const Color(0xFFFFF3E0),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: _isVerified ? const Color(0xFF4CAF50).withValues(alpha: 0.3) : const Color(0xFFFF9800).withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: _isVerified ? const Color(0xFF4CAF50) : const Color(0xFFFF9800),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(_isVerified ? Icons.verified : Icons.mark_email_unread_outlined, color: Colors.white, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _isVerified ? 'Email verified ✓' : 'Email not verified',
                          style: TextStyle(
                            fontFamily: 'DMSans',
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                            color: _isVerified ? const Color(0xFF2E7D32) : const Color(0xFFE65100),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.email,
                          style: const TextStyle(fontFamily: 'DMSans', fontSize: 12.5, color: Colors.black87),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _isVerified
                              ? 'Your email is confirmed. You\'re all set.'
                              : _otpMode
                                  ? 'Enter the 6-digit code we emailed you (check spam too).'
                                  : 'We sent a verification link. Tap it in your inbox (check spam too). This page auto-checks every 3s.',
                          style: TextStyle(fontFamily: 'DMSans', fontSize: 11.5, color: Colors.black.withValues(alpha: 0.6)),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),

            if (!_isVerified) ...[
              if (_otpMode) ...[
                TextField(
                  controller: _codeController,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontFamily: 'DMSans', fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: 8, color: Color(0xFF2E0342)),
                  decoration: InputDecoration(
                    counterText: '',
                    hintText: '••••••',
                    hintStyle: const TextStyle(fontFamily: 'DMSans', fontSize: 22, color: Colors.grey, letterSpacing: 8),
                    filled: true,
                    fillColor: const Color(0xFFF7F7F7),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: Colors.grey.shade300)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: Colors.grey.shade300)),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Color(0xFF740690))),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _verifying ? null : _verifyOtpCode,
                    icon: _verifying
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.verified_outlined, size: 18),
                    label: Text(_verifying ? 'Verifying…' : 'Verify code', style: const TextStyle(fontFamily: 'DMSans', fontWeight: FontWeight.w600)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF740690),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
              ] else ...[
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _checking ? null : _checkNow,
                    icon: _checking
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.refresh, size: 18),
                    label: Text(_checking ? 'Checking…' : 'I\'ve verified — check now', style: const TextStyle(fontFamily: 'DMSans', fontWeight: FontWeight.w600)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF740690),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _otpMode
                      ? ((_sending || _cooldown > 0) ? null : _resendOtp)
                      : (_sending ? null : _resend),
                  icon: _sending
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.send_outlined, size: 18),
                  label: Text(
                    _otpMode
                        ? (_cooldown > 0 ? 'Resend code in ${_cooldown}s' : _sending ? 'Sending…' : 'Resend verification code')
                        : (_sending ? 'Sending…' : 'Resend verification email'),
                    style: const TextStyle(fontFamily: 'DMSans', fontWeight: FontWeight.w600),
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF740690),
                    side: const BorderSide(color: Color(0xFF740690)),
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Center(
                child: TextButton(
                  onPressed: _signOutToLogin,
                  child: const Text('Sign out — use a different account', style: TextStyle(fontFamily: 'DMSans', color: Colors.grey, fontSize: 13)),
                ),
              ),
            ] else ...[
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _phoneNeeded ? null : _continue,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF740690),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text('Continue', style: TextStyle(fontFamily: 'DMSans', fontWeight: FontWeight.w600)),
                ),
              ),
            ],

            // ── Phone missing notice (Google users) ──
            if (_phoneNeeded) ...[
              const SizedBox(height: 22),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFF3E5F5),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFF740690).withValues(alpha: 0.15)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.phone_outlined, size: 18, color: Color(0xFF740690)),
                        SizedBox(width: 6),
                        Text('Add your mobile number', style: TextStyle(fontFamily: 'DMSans', fontWeight: FontWeight.w700, fontSize: 13, color: Color(0xFF2E0342))),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Google doesn\'t share phone numbers. Please add yours so we can store it and create your virtual account correctly.',
                      style: TextStyle(fontFamily: 'DMSans', fontSize: 11.5, color: Colors.black.withValues(alpha: 0.6)),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _phoneController,
                      keyboardType: TextInputType.phone,
                      decoration: InputDecoration(
                        hintText: 'e.g. 08012345678',
                        hintStyle: const TextStyle(fontFamily: 'DMSans', fontSize: 13, color: Colors.grey),
                        prefixIcon: const Icon(Icons.phone, size: 18, color: Color(0xFF740690)),
                        filled: true,
                        fillColor: Colors.white,
                        contentPadding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: Colors.grey.shade300)),
                        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: Colors.grey.shade300)),
                        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFF740690))),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: _phoneSaving ? null : _savePhone,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF740690),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        child: _phoneSaving
                            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                            : const Text('Save phone number', style: TextStyle(fontFamily: 'DMSans', fontWeight: FontWeight.w600)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
      ),
    );
  }
}
