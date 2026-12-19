import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../service/auth_service.dart';
import '../service/otp_service.dart';
import '../theme/app_theme.dart';

class ForgotPasswordPage extends StatefulWidget {
  final String initialEmail;
  const ForgotPasswordPage({super.key, this.initialEmail = ''});

  @override
  State<ForgotPasswordPage> createState() => _ForgotPasswordPageState();
}

class _ForgotPasswordPageState extends State<ForgotPasswordPage> {
  final _emailController = TextEditingController();
  final _codeController = TextEditingController();
  final _newPasswordController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _isLoading = false;
  bool _sent = false;

  // OTP mode (Cloudflare Worker configured): email → code → new password.
  // Legacy mode (no Worker URL) keeps the Firebase reset-link flow below.
  bool _otpMode = false;
  int _stage = 0; // 0 = email entry, 1 = code + new password (OTP mode only)

  @override
  void initState() {
    super.initState();
    _otpMode = OtpService.isConfigured;
    if (widget.initialEmail.trim().isNotEmpty) {
      _emailController.text = widget.initialEmail.trim();
    }
  }

  @override
  void dispose() {
    _emailController.dispose();
    _codeController.dispose();
    _newPasswordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  InputDecoration _otpFieldDecoration(String hint) => InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(fontFamily: 'DMSans', fontSize: 13, color: AppColors.textTertiary),
        filled: true,
        fillColor: const Color(0xFFF7F7F7),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      );

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: const Color(0xFF740690)),
    );
  }

  Future<void> _sendOtpReset(String email) async {
    setState(() => _isLoading = true);
    try {
      await OtpService.instance.sendOtp(email: email, purpose: 'reset');
      if (!mounted) return;
      setState(() {
        _stage = 1;
        _isLoading = false;
      });
      _showMessage('Reset code sent to $email — check inbox/spam.');
    } on OtpException catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      _showMessage(e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      _showMessage(friendlyAuthMessage(e));
    }
  }

  Future<void> _resetWithCode() async {
    final email = _emailController.text.trim();
    final code = _codeController.text.trim();
    final newPassword = _newPasswordController.text;
    if (code.length != 6) {
      _showMessage('Enter the 6-digit code from your email.');
      return;
    }
    if (newPassword.length < 6) {
      _showMessage('Your new password must be at least 6 characters.');
      return;
    }
    if (newPassword != _confirmController.text) {
      _showMessage('Passwords do not match.');
      return;
    }
    setState(() => _isLoading = true);
    try {
      final token = await OtpService.instance.verifyOtp(email: email, purpose: 'reset', code: code);
      if (token == null || token.isEmpty) {
        throw const OtpException('That code is incorrect. Please try again.');
      }
      await OtpService.instance.resetPassword(email: email, resetToken: token, newPassword: newPassword);
      if (!mounted) return;
      setState(() {
        _sent = true;
        _isLoading = false;
      });
      _showMessage('Password updated ✓ — log in with your new password.');
    } on OtpException catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      _showMessage(e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      _showMessage(friendlyAuthMessage(e));
    }
  }

  Future<void> _sendReset() async {
    final email = _emailController.text.trim();
    if (email.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter your email'), backgroundColor: Color(0xFF740690)),
      );
      return;
    }
    if (!email.contains('@') || !email.contains('.')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter a valid email'), backgroundColor: Color(0xFF740690)),
      );
      return;
    }

    if (_otpMode) {
      await _sendOtpReset(email);
      return;
    }

    setState(() => _isLoading = true);
    try {
      await AuthService().sendPasswordReset(email);
      if (mounted) setState(() { _sent = true; _isLoading = false; });
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      // Don't reveal whether an email is registered (avoids account enumeration).
      if (e.code == 'user-not-found') {
        setState(() => _sent = true);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(friendlyAuthMessage(e)), backgroundColor: Colors.red.shade700),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(friendlyAuthMessage(e)), backgroundColor: Colors.red.shade700),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 12),
              GestureDetector(
                onTap: () => Navigator.pop(context),
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Center(
                    child: Icon(Icons.arrow_back, color: Colors.white, size: 20),
                  ),
                ),
              ),
              const SizedBox(height: 32),
              Text(
                'Forgot Password',
                style: TextStyle(
                  fontFamily: 'DMSans',
                  fontSize: 26,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _sent
                    ? (_otpMode
                        ? 'Your password has been updated. Log in with your new password.'
                        : 'A password reset link has been sent to ${_emailController.text.trim()}. Check your inbox.')
                    : _stage == 1
                        ? 'Enter the code we emailed you, then choose a new password.'
                        : _otpMode
                            ? 'Enter the email address associated with your account and we\'ll send you a 6-digit reset code.'
                            : 'Enter the email address associated with your account and we\'ll send you a link to reset your password.',
                style: TextStyle(
                  fontFamily: 'DMSans',
                  fontSize: 13,
                  color: AppColors.textSecondary,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 32),
              if (!_sent && _otpMode && _stage == 1) ...[
                Text('Verification code', style: TextStyle(fontFamily: 'DMSans', fontSize: 12, fontWeight: FontWeight.w500, color: AppColors.textSecondary)),
                const SizedBox(height: 8),
                TextField(
                  controller: _codeController,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  textInputAction: TextInputAction.next,
                  decoration: _otpFieldDecoration('123456'),
                  style: TextStyle(fontFamily: 'DMSans', fontSize: 13, color: AppColors.textPrimary),
                ),
                const SizedBox(height: 14),
                Text('New password', style: TextStyle(fontFamily: 'DMSans', fontSize: 12, fontWeight: FontWeight.w500, color: AppColors.textSecondary)),
                const SizedBox(height: 8),
                TextField(
                  controller: _newPasswordController,
                  obscureText: true,
                  textInputAction: TextInputAction.next,
                  decoration: _otpFieldDecoration('At least 6 characters'),
                  style: TextStyle(fontFamily: 'DMSans', fontSize: 13, color: AppColors.textPrimary),
                ),
                const SizedBox(height: 14),
                Text('Confirm new password', style: TextStyle(fontFamily: 'DMSans', fontSize: 12, fontWeight: FontWeight.w500, color: AppColors.textSecondary)),
                const SizedBox(height: 8),
                TextField(
                  controller: _confirmController,
                  obscureText: true,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) {
                    if (!_isLoading) _resetWithCode();
                  },
                  decoration: _otpFieldDecoration('Re-enter new password'),
                  style: TextStyle(fontFamily: 'DMSans', fontSize: 13, color: AppColors.textPrimary),
                ),
                const SizedBox(height: 20),
                GestureDetector(
                  onTap: _isLoading ? null : _resetWithCode,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    decoration: BoxDecoration(
                      color: _isLoading ? const Color(0xFFCCCCCC) : AppColors.primary,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Center(
                      child: _isLoading
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : Text(
                              'Reset Password',
                              style: TextStyle(fontFamily: 'DMSans', fontSize: 14, fontWeight: FontWeight.w600, color: Colors.white),
                            ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton(
                      onPressed: _isLoading ? null : () => _sendOtpReset(_emailController.text.trim()),
                      child: Text('Resend code', style: TextStyle(fontFamily: 'DMSans', fontSize: 13, color: AppColors.primary)),
                    ),
                    TextButton(
                      onPressed: _isLoading ? null : () => setState(() => _stage = 0),
                      child: Text('Use a different email', style: TextStyle(fontFamily: 'DMSans', fontSize: 13, color: AppColors.textSecondary)),
                    ),
                  ],
                ),
              ] else if (!_sent) ...[
                Text(
                  'Email Address',
                  style: TextStyle(
                    fontFamily: 'DMSans',
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _emailController,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) {
                    if (!_isLoading) _sendReset();
                  },
                  decoration: InputDecoration(
                    hintText: 'you@example.com',
                    hintStyle: TextStyle(fontFamily: 'DMSans', fontSize: 13, color: AppColors.textTertiary),
                    filled: true,
                    fillColor: const Color(0xFFF7F7F7),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: const BorderSide(color: AppColors.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: const BorderSide(color: AppColors.border),
                    ),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                  ),
                  style: TextStyle(fontFamily: 'DMSans', fontSize: 13, color: AppColors.textPrimary),
                ),
                const SizedBox(height: 20),
                GestureDetector(
                  onTap: _isLoading ? null : _sendReset,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    decoration: BoxDecoration(
                      color: _isLoading ? const Color(0xFFCCCCCC) : AppColors.primary,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Center(
                      child: _isLoading
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                            : Text(
                                _otpMode ? 'Send verification code' : 'Send Reset Link',
                                style: TextStyle(fontFamily: 'DMSans', fontSize: 14, fontWeight: FontWeight.w600, color: Colors.white),
                              ),
                    ),
                  ),
                ),
              ] else ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE8F5E9),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.check_circle_rounded, color: Color(0xFF00875A), size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _otpMode
                              ? 'Password updated ✓ You can now log in with your new password.'
                              : 'Reset link sent! Check your email inbox (and spam folder).',
                          style: TextStyle(fontFamily: 'DMSans', fontSize: 12, color: Color(0xFF00875A)),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                GestureDetector(
                  onTap: () => Navigator.pop(context),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    decoration: BoxDecoration(
                      color: AppColors.primary,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Center(
                      child: Text(
                        'Back to Login',
                        style: TextStyle(fontFamily: 'DMSans', fontSize: 14, fontWeight: FontWeight.w600, color: Colors.white),
                      ),
                    ),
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
