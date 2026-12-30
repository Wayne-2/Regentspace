import 'package:flutter/material.dart';

import '../service/monnify_error.dart';
import '../service/monnify_service.dart';
import '../theme/app_theme.dart';

/// Recovery flow for virtual accounts that exist at Monnify but not in the
/// app (e.g. created before local persistence existed): the user pastes the
/// accountReference from their Monnify dashboard, the app fetches the
/// account and persists it — dashboard/finance/balance then populate
/// automatically via their Firestore streams.
Future<void> showRecoverAccountDialog(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  final controller = TextEditingController();
  var busy = false;
  String? errorText;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        backgroundColor: Colors.white,
        title: Text('Recover virtual account', style: AppTextStyles.title()),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Already created an account at Monnify? Enter its account reference (find it in your Monnify dashboard under the customer\'s reserved account) and we\'ll link it to your app.',
              style: AppTextStyles.body(),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                hintText: 'e.g. REGENT_1734567890123',
                prefixIcon: Icon(Icons.link_rounded, size: 18),
              ),
              onSubmitted: (_) {
                if (!busy) Navigator.of(ctx).pop();
              },
            ),
            if (errorText != null) ...[
              const SizedBox(height: 10),
              Text(errorText!, style: AppTextStyles.caption(color: AppColors.error)),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.of(ctx).pop(),
            child: Text('Cancel', style: AppTextStyles.body(color: AppColors.textSecondary)),
          ),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    final ref = controller.text.trim();
                    if (ref.isEmpty) {
                      setState(() => errorText = 'Enter the account reference first.');
                      return;
                    }
                    setState(() {
                      busy = true;
                      errorText = null;
                    });
                    try {
                      final doc = await MonnifyService.instance
                          .recoverReservedAccountByReference(ref);
                      if (!ctx.mounted) return;
                      Navigator.of(ctx).pop();
                      messenger.showSnackBar(
                        SnackBar(
                          content: Text(
                            'Virtual account recovered: ${(doc['primaryBankName'] ?? 'Monnify')} • ${(doc['primaryAccountNumber'] ?? '')}',
                          ),
                          backgroundColor: const Color(0xFF00875A),
                        ),
                      );
                    } catch (e) {
                      debugPrint('Recover virtual account failed:\n${monnifySupportReportFor(e)}');
                      if (!ctx.mounted) return;
                      setState(() {
                        busy = false;
                        errorText = e is MonnifyException
                            ? e.shortTitle
                            : 'Could not recover that account. Check the reference and try again.';
                      });
                    }
                  },
            child: busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Text('Recover'),
          ),
        ],
      ),
    ),
  );
  controller.dispose();
}
