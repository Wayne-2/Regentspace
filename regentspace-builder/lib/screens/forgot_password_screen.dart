// Template forgot-password screen — replaced by generator.
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../config/build_config.dart';
import '../service/auth_service.dart';

class ForgotPasswordScreen extends StatefulWidget {
  final String initialEmail;
  const ForgotPasswordScreen({super.key, this.initialEmail = ''});

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  final _emailCtrl = TextEditingController();
  final _auth = AuthService();
  bool _loading = false;
  bool _sent = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.initialEmail.trim().isNotEmpty) {
      _emailCtrl.text = widget.initialEmail.trim();
    }
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    super.dispose();
  }

  Future<void> _sendReset() async {
    final email = _emailCtrl.text.trim().toLowerCase();
    if (email.isEmpty) {
      setState(() => _error = 'Please enter your email address');
      return;
    }
    if (!RegExp(r'^[\w.+-]+@[\w-]+\.[\w.-]+$').hasMatch(email)) {
      setState(() => _error = 'Please enter a valid email address');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() { _loading = true; _error = null; });
    try {
      await _auth.sendPasswordReset(email);
      if (!mounted) return;
      setState(() { _sent = true; _loading = false; });
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      // Don't reveal whether an email is registered (avoids account enumeration).
      if (e.code == 'user-not-found') {
        setState(() { _sent = true; _loading = false; _error = null; });
      } else {
        setState(() { _loading = false; _error = _friendlyError(e.code); });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() { _loading = false; _error = 'Could not send the reset email. Please try again.'; });
    }
  }

  String _friendlyError(String code) {
    switch (code) {
      case 'invalid-email':
        return 'Please enter a valid email address';
      case 'too-many-requests':
        return 'Too many attempts. Please try again in a minute.';
      case 'network-request-failed':
        return 'Network error. Check your connection and try again.';
      case 'user-not-found':
        return 'No account found with that email';
      case 'operation-not-allowed':
        return 'Password reset is not enabled yet';
      default:
        return 'Could not send the reset email. Please try again.';
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = BuildConfig.load();
    final primary = config.getContainerBg('login_button', fallback: const Color(0xFF6C0090));
    return Scaffold(
      backgroundColor: config.getScreenBg(1),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  GestureDetector(
                    onTap: () => Navigator.pop(context),
                    child: Container(
                      width: 32, height: 32,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Color(0xFFE0E0E0)),
                      ),
                      child: Icon(Icons.arrow_back, size: 16, color: Color(0xFFB0B0B0)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    config.appName,
                    style: TextStyle(
                      fontFamily: 'DMSans', fontSize: 14, fontWeight: FontWeight.w600,
                      color: config.getElementColor('intro_title', fallback: const Color(0xFF444444)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 28),
              Text('Forgot Password',
                style: TextStyle(fontFamily: 'DMSans', fontSize: 22, fontWeight: FontWeight.w700,
                  color: config.getElementColor('login_heading', fallback: const Color(0xFF333333)))),
              const SizedBox(height: 4),
              Text('Enter your email and we will send you a link to set a new password.',
                style: TextStyle(fontFamily: 'DMSans', fontSize: 13,
                  color: config.getElementColor('login_subtitle', fallback: const Color(0xFFAAAAAA)))),
              const SizedBox(height: 28),
              _buildField('Email', 'you@example.com', controller: _emailCtrl, keyboardType: TextInputType.emailAddress),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
              ],
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                child: GestureDetector(
                  onTap: _loading ? null : _sendReset,
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    decoration: BoxDecoration(
                      color: _loading ? primary.withValues(alpha: 0.5) : primary,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Center(
                      child: _loading
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : Text('Send Reset Link',
                              style: const TextStyle(fontFamily: 'DMSans', fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white)),
                    ),
                  ),
                ),
              ),
              if (_sent) ...[
                const SizedBox(height: 20),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE8F5E9),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.check_circle_rounded, color: Color(0xFF0D9229), size: 18),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Reset link sent to ${_emailCtrl.text.trim().toLowerCase()}. Check your inbox and spam folder.',
                          style: const TextStyle(fontFamily: 'DMSans', fontSize: 12, color: Color(0xFF0D9229), height: 1.4),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: GestureDetector(
                    onTap: () => Navigator.pop(context),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: primary),
                      ),
                      child: Center(
                        child: Text('Back to Login',
                            style: TextStyle(fontFamily: 'DMSans', fontSize: 13, fontWeight: FontWeight.w600, color: primary)),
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

  Widget _buildField(String label, String hint, {TextEditingController? controller, bool obscure = false, TextInputType? keyboardType}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontFamily: 'DMSans', fontSize: 12, color: Color(0xFF888888))),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          obscureText: obscure,
          keyboardType: keyboardType,
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(fontFamily: 'DMSans', fontSize: 13, color: Color(0xFFC0C0C0)),
            filled: true,
            fillColor: Colors.white,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: Color(0xFFE0E0E0))),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: Color(0xFFE0E0E0))),
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          ),
          style: TextStyle(fontFamily: 'DMSans', fontSize: 13),
        ),
      ],
    );
  }
}
