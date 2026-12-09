import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../../components/loadingpopup.dart';
import '../../service/app_notifications.dart';
import '../../service/monnify_config.dart';
import '../../service/monnify_service.dart';
import '../../theme/app_theme.dart';

InputDecoration _inputDecoration(String hint) => InputDecoration(
  hintText: hint,
  hintStyle: AppTextStyles.body(color: AppColors.textHint),
  counterText: '',
  filled: true,
  fillColor: Colors.white,
  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
  enabledBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(14),
    borderSide: const BorderSide(color: AppColors.border),
  ),
  focusedBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(14),
    borderSide: const BorderSide(color: AppColors.primary, width: 1.3),
  ),
);

String _fmtMoney(num value) => NumberFormat.currency(
  locale: 'en_NG',
  symbol: '₦',
  decimalDigits: 2,
).format(value);

class WithdrawProfitSheet extends StatefulWidget {
  final double balance;

  const WithdrawProfitSheet({super.key, required this.balance});

  @override
  State<WithdrawProfitSheet> createState() => _WithdrawProfitSheetState();
}

class _WithdrawProfitSheetState extends State<WithdrawProfitSheet> {
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _accountNumberController =
      TextEditingController();
  final TextEditingController _accountNameController = TextEditingController();

  List<Map<String, String>> _banks = const [];
  Map<String, String>? _selectedBank;
  bool _loadingBanks = true;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _amountController.text = widget.balance.toStringAsFixed(2);
    _loadBanks();
  }

  @override
  void dispose() {
    _amountController.dispose();
    _accountNumberController.dispose();
    _accountNameController.dispose();
    super.dispose();
  }

  Future<void> _loadBanks() async {
    try {
      await MonnifyConfig.ensureConfigured();
      final banks = await MonnifyService.instance.getBanks();
      if (!mounted) return;
      setState(() {
        _banks = banks.cast<Map<String, String>>();
        _loadingBanks = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingBanks = false);
    }
  }

  void _setMaxAmount() {
    _amountController.text = widget.balance.toStringAsFixed(2);
    setState(() {});
  }

  Future<void> _pickBank() async {
    if (_loadingBanks) return;
    if (_banks.isEmpty) {
      _showMessage(
        'No banks available right now. Please try again.',
        error: true,
      );
      return;
    }
    final selected = await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _BankPickerSheet(banks: _banks),
    );
    if (selected != null && mounted) {
      setState(() => _selectedBank = selected);
    }
  }

  void _showMessage(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? AppColors.error : AppColors.primary,
      ),
    );
  }

  String _cleanError(Object error) {
    var message = error.toString();
    if (message.startsWith('Exception: ')) {
      message = message.substring('Exception: '.length);
    }
    return message.isEmpty
        ? 'Withdrawal could not be completed. Please try again.'
        : message;
  }

  Future<void> _recordWithdrawal(double amount) async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return;
      final snap = await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .get();
      final primary =
          snap.data()?['primaryVirtualAccount'] as Map<String, dynamic>?;
      final reference = (primary?['accountReference'] as String?)?.trim();
      if (reference == null || reference.isEmpty) return;
      await FirebaseFirestore.instance
          .collection('monnify_reserved_accounts')
          .doc(reference)
          .set({
            'totalWithdrawn': FieldValue.increment(amount),
            'lastWithdrawalAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('[Withdraw] Could not record withdrawal: $e');
    }
  }

  Future<void> _submit() async {
    final amount = double.tryParse(
      _amountController.text.replaceAll(',', '').trim(),
    );
    final accountNumber = _accountNumberController.text.trim();
    final accountName = _accountNameController.text.trim();
    final bank = _selectedBank;

    if (amount == null || amount <= 0) {
      _showMessage('Enter a valid amount', error: true);
      return;
    }
    if (amount > widget.balance + 0.001) {
      _showMessage('Amount exceeds your available balance', error: true);
      return;
    }
    if (bank == null) {
      _showMessage('Select where you want the money sent', error: true);
      return;
    }
    if (accountNumber.length != 10) {
      _showMessage('Enter a valid 10-digit account number', error: true);
      return;
    }
    if (accountName.length < 2) {
      _showMessage('Enter the recipient account name', error: true);
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() => _submitting = true);
    final messenger = ScaffoldMessenger.of(context);

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: Loadingpopup()),
    );

    try {
      await MonnifyConfig.ensureConfigured();
      if (!MonnifyConfig.isConfigured) {
        throw Exception(
          'Withdrawals are not configured yet. Please try again later.',
        );
      }
      await MonnifyService.instance.singleTransfer(
        amount: amount,
        destinationBankCode: bank['code']!,
        destinationAccountNumber: accountNumber,
        destinationAccountName: accountName,
        narration: 'Regentspace profit withdrawal',
      );
      await _recordWithdrawal(amount);
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      Navigator.of(context).pop();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Withdrawal of ${_fmtMoney(amount)} sent to ${bank['name']} • $accountNumber',
          ),
          backgroundColor: AppColors.primary,
        ),
      );
      await AppNotifications.transferSuccess(
        amount: _fmtMoney(amount).replaceAll('₦', ''),
        recipient: '${bank['name']} • $accountNumber',
      );
    } catch (e) {
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      setState(() => _submitting = false);
      final reason = _cleanError(e);
      _showMessage(reason, error: true);
      await AppNotifications.transferFailed(reason: reason);
    }
  }

  Widget _buildBankSelector() {
    final bank = _selectedBank;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: _loadingBanks ? null : _pickBank,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: AppColors.primarySoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.account_balance_rounded,
                  color: AppColors.primary,
                  size: 19,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Destination bank',
                      style: AppTextStyles.caption(
                        color: AppColors.textTertiary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _loadingBanks
                          ? 'Loading banks...'
                          : (bank?['name'] ?? 'Select a bank'),
                      style: AppTextStyles.bodyStrong(
                        color: bank == null
                            ? AppColors.textHint
                            : AppColors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.keyboard_arrow_down_rounded,
                color: AppColors.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SafeArea(
        top: false,
        child: DraggableScrollableSheet(
          initialChildSize: 0.86,
          minChildSize: 0.55,
          maxChildSize: 0.95,
          expand: false,
          builder: (context, scrollController) {
            return SingleChildScrollView(
              controller: scrollController,
              padding: const EdgeInsets.only(bottom: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 12, bottom: 4),
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: AppColors.borderStrong,
                          borderRadius: BorderRadius.circular(100),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Withdraw Profit',
                                style: AppTextStyles.headline(
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Send your earnings to a bank account',
                                style: AppTextStyles.caption(
                                  color: AppColors.textTertiary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        GestureDetector(
                          onTap: () => Navigator.pop(context),
                          child: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: AppColors.primarySoft,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Icon(
                              Icons.close_rounded,
                              size: 20,
                              color: AppColors.textTertiary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: AppColors.primarySoft,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: AppColors.primaryLight),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 42,
                                height: 42,
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: const Icon(
                                  Icons.account_balance_wallet_rounded,
                                  color: AppColors.primary,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Available to withdraw',
                                      style: AppTextStyles.caption(
                                        color: AppColors.textTertiary,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      _fmtMoney(widget.balance),
                                      style: AppTextStyles.title(
                                        color: AppColors.primaryDark,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),
                        Text(
                          'Amount',
                          style: AppTextStyles.label(
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _amountController,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(
                              RegExp(r'[0-9.,]'),
                            ),
                          ],
                          style: AppTextStyles.title(
                            color: AppColors.textPrimary,
                          ),
                          decoration: _inputDecoration('0.00').copyWith(
                            prefixText: '₦ ',
                            prefixStyle: AppTextStyles.title(
                              color: AppColors.textPrimary,
                            ),
                            suffixIcon: TextButton(
                              onPressed: _setMaxAmount,
                              child: Text(
                                'Max',
                                style: AppTextStyles.label(
                                  color: AppColors.primary,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                        Text(
                          'Withdraw to',
                          style: AppTextStyles.label(
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        _buildBankSelector(),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _accountNumberController,
                          keyboardType: TextInputType.number,
                          maxLength: 10,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          style: AppTextStyles.bodyStrong(
                            color: AppColors.textPrimary,
                          ),
                          decoration: _inputDecoration('Account number'),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _accountNameController,
                          textCapitalization: TextCapitalization.words,
                          style: AppTextStyles.bodyStrong(
                            color: AppColors.textPrimary,
                          ),
                          decoration: _inputDecoration('Account name'),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(
                              Icons.info_outline_rounded,
                              size: 16,
                              color: AppColors.textTertiary,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'Withdrawals are processed through Monnify. Check the destination details before continuing.',
                                style: AppTextStyles.caption(
                                  color: AppColors.textTertiary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton(
                            onPressed: _submitting ? null : _submit,
                            child: _submitting
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      valueColor: AlwaysStoppedAnimation(
                                        Colors.white,
                                      ),
                                    ),
                                  )
                                : const Text('Withdraw'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _BankPickerSheet extends StatefulWidget {
  final List<Map<String, String>> banks;

  const _BankPickerSheet({required this.banks});

  @override
  State<_BankPickerSheet> createState() => _BankPickerSheetState();
}

class _BankPickerSheetState extends State<_BankPickerSheet> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _query.isEmpty
        ? widget.banks
        : widget.banks
              .where(
                (bank) => (bank['name'] ?? '').toLowerCase().contains(
                  _query.toLowerCase(),
                ),
              )
              .toList();

    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SafeArea(
        top: false,
        child: DraggableScrollableSheet(
          initialChildSize: 0.85,
          minChildSize: 0.5,
          maxChildSize: 0.95,
          expand: false,
          builder: (context, scrollController) {
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 12, bottom: 4),
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AppColors.borderStrong,
                      borderRadius: BorderRadius.circular(100),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Select destination bank',
                          style: AppTextStyles.headline(
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: () => Navigator.pop(context),
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: AppColors.primarySoft,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(
                            Icons.close_rounded,
                            size: 20,
                            color: AppColors.textTertiary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: TextField(
                    controller: _searchController,
                    onChanged: (value) => setState(() => _query = value.trim()),
                    style: AppTextStyles.body(color: AppColors.textPrimary),
                    decoration: _inputDecoration('Search bank').copyWith(
                      prefixIcon: const Icon(
                        Icons.search_rounded,
                        color: AppColors.textTertiary,
                      ),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close_rounded, size: 18),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _query = '');
                              },
                            ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: filtered.isEmpty
                      ? Center(
                          child: Text(
                            'No bank found',
                            style: AppTextStyles.body(
                              color: AppColors.textTertiary,
                            ),
                          ),
                        )
                      : ListView.separated(
                          controller: scrollController,
                          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) =>
                              const Divider(height: 1, color: AppColors.border),
                          itemBuilder: (context, index) {
                            final bank = filtered[index];
                            return ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                bank['name']!,
                                style: AppTextStyles.bodyStrong(
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              subtitle: Text(
                                bank['code']!,
                                style: AppTextStyles.caption(
                                  color: AppColors.textTertiary,
                                ),
                              ),
                              trailing: const Icon(
                                Icons.chevron_right_rounded,
                                color: AppColors.textTertiary,
                              ),
                              onTap: () => Navigator.pop(context, bank),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
