import 'package:firebase_auth/firebase_auth.dart';

import 'package:flutter/material.dart';
import '../../service/auth_service.dart';
import '../../theme/app_theme.dart';
import '../../auth_page/login.dart';

class SecurityPage extends StatefulWidget {
  const SecurityPage({super.key});

  @override
  State<SecurityPage> createState() => _SecurityPageState();
}

class _SecurityPageState extends State<SecurityPage> {
  void _showChangePasswordDialog() {
    final currentCtrl = TextEditingController();
    final newCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        backgroundColor: Colors.white,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24),
        title: Text("Change Password", textAlign: TextAlign.center, style: AppTextStyles.title(color: AppColors.textPrimary)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildDialogField("Current Password", currentCtrl, obscure: true),
            const SizedBox(height: 12),
            _buildDialogField("New Password", newCtrl, obscure: true),
            const SizedBox(height: 12),
            _buildDialogField("Confirm New Password", confirmCtrl, obscure: true),
          ],
        ),
        actions: [
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Divider(height: 0.5, thickness: 0.5, color: AppColors.border),
              TextButton(
                onPressed: () => Navigator.pop(context),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: const RoundedRectangleBorder(),
                  minimumSize: const Size(double.infinity, 48),
                ),
                child: Text("Cancel", style: AppTextStyles.body(color: AppColors.textSecondary)),
              ),
              const Divider(height: 0.5, thickness: 0.5, color: AppColors.border),
              TextButton(
                onPressed: () async {
                  if (newCtrl.text != confirmCtrl.text) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Passwords do not match'), backgroundColor: AppColors.error),
                    );
                    return;
                  }
                  if (newCtrl.text.length < 6) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Password must be at least 6 characters'), backgroundColor: AppColors.error),
                    );
                    return;
                  }
                  try {
                    final user = FirebaseAuth.instance.currentUser;
                    final email = user?.email;
                    if (user == null || email == null || email.isEmpty) return;
                    final cred = EmailAuthProvider.credential(
                      email: email,
                      password: currentCtrl.text,
                    );
                    await user.reauthenticateWithCredential(cred);
                    await user.updatePassword(newCtrl.text);
                    if (context.mounted) {
                      Navigator.pop(context);
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Password updated successfully'), backgroundColor: AppColors.primary),
                      );
                    }
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(friendlyAuthMessage(e)), backgroundColor: AppColors.error),
                      );
                    }
                  }
                },
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: const RoundedRectangleBorder(),
                  minimumSize: const Size(double.infinity, 48),
                ),
                child: Text("Update", style: AppTextStyles.body(color: AppColors.primary).copyWith(fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDialogField(String label, TextEditingController ctrl, {bool obscure = false}) {
    return TextField(
      controller: ctrl,
      obscureText: obscure,
      decoration: InputDecoration(
        labelText: label,
        labelStyle: AppTextStyles.body(color: AppColors.textTertiary),
        focusedBorder: OutlineInputBorder(
          borderSide: const BorderSide(color: AppColors.primary, width: 1.3),
          borderRadius: BorderRadius.circular(12),
        ),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currentUser = FirebaseAuth.instance.currentUser;
    final hasPasswordProvider = currentUser?.providerData.any((provider) => provider.providerId == 'password') ?? false;
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: Colors.white,
        centerTitle: true,
        title: Text("Security & Privacy", style: AppTextStyles.headline(color: AppColors.textPrimary)),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded, size: 18, color: AppColors.textPrimary),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Password ──
            Text("Password", style: AppTextStyles.titleSmall(color: AppColors.textPrimary)),
            const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.border),
              ),
              child: _SettingTile(
                icon: Icons.lock_outline_rounded,
                title: 'Change Password',
                subtitle: hasPasswordProvider
                    ? 'Update your account password'
                    : 'Managed by your sign-in provider',
                onTap: hasPasswordProvider
                    ? _showChangePasswordDialog
                    : () {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Password changes are managed by Google for Google sign-in accounts.'),
                            backgroundColor: AppColors.primary,
                          ),
                        );
                      },
              ),
            ),

            const SizedBox(height: 24),

            // ── Security Options ──
            Text("Security Options", style: AppTextStyles.titleSmall(color: AppColors.textPrimary)),
            const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.border),
              ),
              child: Column(
                children: [
                  _SwitchTile(
                    icon: Icons.fingerprint_rounded,
                    title: 'Biometric Login',
                    subtitle: 'Not available yet',
                    value: false,
                    onChanged: null,
                  ),
                  const Divider(height: 1, thickness: 0.5, indent: 52, color: AppColors.border),
                  _SwitchTile(
                    icon: Icons.security_rounded,
                    title: 'Two-Factor Authentication',
                    subtitle: 'Not available yet',
                    value: false,
                    onChanged: null,
                  ),
                ],
              ),
            ),

            const SizedBox(height: 24),

            // ── Privacy ──
            Text("Privacy", style: AppTextStyles.titleSmall(color: AppColors.textPrimary)),
            const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.border),
              ),
              child: Column(
                children: [
                  _SettingTile(
                    icon: Icons.visibility_outlined,
                    title: 'Profile Visibility',
                    subtitle: 'Not available yet',
                  ),
                  const Divider(height: 1, thickness: 0.5, indent: 52, color: AppColors.border),
                  _SettingTile(
                    icon: Icons.delete_outline_rounded,
                    title: 'Delete Account',
                    subtitle: 'Permanently delete your account',
                    onTap: () => _confirmDeleteAccount(context),
                    isDestructive: true,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _confirmDeleteAccount(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        backgroundColor: Colors.white,
        title: const Text('Delete Account', textAlign: TextAlign.center, style: TextStyle(fontFamily: 'DMSans', fontWeight: FontWeight.w600, color: Color(0xFF1A1A1E))),
        content: const Text('This action is permanent and cannot be undone. All your data will be lost.', textAlign: TextAlign.center, style: TextStyle(fontFamily: 'DMSans', color: Color(0xFF5A5A64))),
        actions: [
          Column(
            children: [
              const Divider(height: 0.5, thickness: 0.5, color: Color(0xFFE8E8EA)),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14), shape: const RoundedRectangleBorder(), minimumSize: const Size(double.infinity, 48)),
                child: const Text('Cancel', style: TextStyle(fontFamily: 'DMSans', color: Color(0xFF5A5A64))),
              ),
              const Divider(height: 0.5, thickness: 0.5, color: Color(0xFFE8E8EA)),
              TextButton(
                onPressed: () async {
                  Navigator.pop(ctx);
                  try {
                    await FirebaseAuth.instance.currentUser?.delete();
                    if (context.mounted) {
                      Navigator.of(context).pushAndRemoveUntil(
                        MaterialPageRoute(builder: (_) => const Loginpage()),
                        (_) => false,
                      );
                    }
                  } catch (e) {
                    if (context.mounted) {
                      final requiresRecentLogin =
                          e is FirebaseAuthException && e.code == 'requires-recent-login';
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            requiresRecentLogin
                                ? 'For your safety, sign in again and retry deleting your account.'
                                : "We couldn't delete your account. Please try again.",
                          ),
                          backgroundColor: const Color(0xFFC62828),
                        ),
                      );
                    }
                  }
                },
                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14), shape: const RoundedRectangleBorder(), minimumSize: const Size(double.infinity, 48)),
                child: const Text('Delete', style: TextStyle(fontFamily: 'DMSans', color: Color(0xFFE53935), fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SettingTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final bool isDestructive;

  const _SettingTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
    this.isDestructive = false,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final color = !enabled
        ? AppColors.textHint
        : (isDestructive ? AppColors.error : AppColors.primary);
    final textColor = !enabled
        ? AppColors.textTertiary
        : (isDestructive ? AppColors.error : AppColors.textPrimary);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: isDestructive && enabled ? AppColors.error.withValues(alpha: 0.1) : AppColors.primarySoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: color, size: 20),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: AppTextStyles.body(color: textColor)),
                    const SizedBox(height: 2),
                    Text(subtitle, style: AppTextStyles.caption(color: AppColors.textTertiary)),
                  ],
                ),
              ),
              if (enabled)
                const Icon(Icons.arrow_forward_ios_rounded, size: 14, color: AppColors.textHint)
              else
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppColors.primarySoft,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: AppColors.primaryLight),
                  ),
                  child: Text('Soon', style: AppTextStyles.labelSmall(color: AppColors.textTertiary)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SwitchTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  const _SwitchTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: AppColors.primarySoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              icon,
              color: enabled ? AppColors.primary : AppColors.textHint,
              size: 20,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppTextStyles.body(
                    color: enabled ? AppColors.textPrimary : AppColors.textTertiary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(subtitle, style: AppTextStyles.caption(color: AppColors.textTertiary)),
              ],
            ),
          ),
          Switch(
            value: value,
            onChanged: onChanged,
            activeThumbColor: Colors.white,
            activeTrackColor: AppColors.primary,
          ),
        ],
      ),
    );
  }
}
