import 'package:flutter/material.dart';
import '../../theme/app_theme.dart';

class PricingPage extends StatelessWidget {
  const PricingPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: Colors.white,
        centerTitle: true,
        title: Text("Pricing Guide", style: AppTextStyles.headline(color: AppColors.textPrimary)),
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
            // ── Intro ──
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.primarySoft,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.primaryLight, width: 1),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: AppColors.primary,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(Icons.info_outline_rounded, size: 16, color: Colors.white),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Suggested Customer Pricing',
                          style: AppTextStyles.title(color: AppColors.textPrimary),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Use this guide to set your rates in "Manage Rates". Your customers pay the base price plus your commission/margin. The difference is your profit per transaction.',
                    style: AppTextStyles.body(color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 24),

            // ── Airtime ──
            _sectionHeader('Airtime', Icons.phone_android_rounded),
            const SizedBox(height: 10),
            _pricingCard(
              title: 'MTN Airtime',
              subtitle: 'Commission: 3.5%',
              example: 'Customer buys ₦1,000 → You charge ₦1,035 → Your profit: ₦35',
            ),
            _pricingCard(
              title: 'GLO Airtime',
              subtitle: 'Commission: 3.0%',
              example: 'Customer buys ₦1,000 → You charge ₦1,030 → Your profit: ₦30',
            ),
            _pricingCard(
              title: 'Airtel Airtime',
              subtitle: 'Commission: 3.0%',
              example: 'Customer buys ₦1,000 → You charge ₦1,030 → Your profit: ₦30',
            ),
            _pricingCard(
              title: '9mobile Airtime',
              subtitle: 'Commission: 3.0%',
              example: 'Customer buys ₦1,000 → You charge ₦1,030 → Your profit: ₦30',
            ),

            const SizedBox(height: 24),

            // ── Data ──
            _sectionHeader('Data Bundles', Icons.wifi_rounded),
            const SizedBox(height: 10),
            _pricingCard(
              title: 'MTN Data',
              subtitle: 'Margin: ₦250–₦280 per GB',
              example: 'SME plan → You add ₦280 on top of base price',
            ),
            _pricingCard(
              title: 'GLO Data',
              subtitle: 'Margin: ₦240–₦270 per GB',
              example: 'SME plan → You add ₦270 on top of base price',
            ),
            _pricingCard(
              title: 'Airtel Data',
              subtitle: 'Margin: ₦255–₦285 per GB',
              example: 'SME plan → You add ₦285 on top of base price',
            ),
            _pricingCard(
              title: '9mobile Data',
              subtitle: 'Margin: ₦270–₦300 per GB',
              example: 'SME plan → You add ₦300 on top of base price',
            ),

            const SizedBox(height: 24),

            // ── Cable TV ──
            _sectionHeader('Cable TV Subscriptions', Icons.tv_rounded),
            const SizedBox(height: 10),
            _pricingCard(
              title: 'DSTV',
              subtitle: 'Commission: 2.5%',
              example: 'Package costs ₦5,000 → You charge ₦5,125 → Your profit: ₦125',
            ),
            _pricingCard(
              title: 'GOTV',
              subtitle: 'Commission: 2.0%',
              example: 'Package costs ₦3,000 → You charge ₦3,060 → Your profit: ₦60',
            ),
            _pricingCard(
              title: 'Startimes',
              subtitle: 'Commission: 1.5%',
              example: 'Package costs ₦2,000 → You charge ₦2,030 → Your profit: ₦30',
            ),

            const SizedBox(height: 24),

            // ── Electricity ──
            _sectionHeader('Electricity Bills', Icons.flash_on_rounded),
            const SizedBox(height: 10),
            _pricingCard(
              title: 'All Discos',
              subtitle: 'Processing fee: 1.0%',
              example: 'Customer buys ₦5,000 units → You charge ₦5,050 → Your profit: ₦50',
            ),

            const SizedBox(height: 24),

            // ── Limits ──
            _sectionHeader('Transaction Limits', Icons.payment_rounded),
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _limitRow('Minimum transaction', '₦100'),
                  const Divider(height: 1, thickness: 0.5),
                  _limitRow('Maximum transaction', '₦500,000'),
                ],
              ),
            ),

            const SizedBox(height: 24),

            // ── Note ──
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.primarySoft,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.primaryLight, width: 1),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: AppColors.primary,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(Icons.lightbulb_rounded, size: 16, color: Colors.white),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Tip: Set competitive rates',
                          style: AppTextStyles.title(color: AppColors.textPrimary),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Your rates apply to all apps you generate. Adjust them in Finance > Manage Rates to match your market and profit goals.',
                    style: AppTextStyles.body(color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 30),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String title, IconData icon) {
    return Row(
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: AppColors.primarySoft,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, color: AppColors.primary, size: 18),
        ),
        const SizedBox(width: 10),
        Text(title, style: AppTextStyles.titleSmall(color: AppColors.textPrimary)),
      ],
    );
  }

  Widget _pricingCard({required String title, required String subtitle, required String example}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: AppTextStyles.body(color: AppColors.textPrimary)),
                const SizedBox(height: 2),
                Text(subtitle, style: AppTextStyles.caption(color: AppColors.textTertiary)),
              ],
            ),
          ),
          Text(
            example,
            style: AppTextStyles.captionStrong(color: AppColors.textSecondary),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _limitRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: AppTextStyles.body(color: AppColors.textSecondary)),
          Text(value, style: AppTextStyles.bodyStrong(color: AppColors.textPrimary)),
        ],
      ),
    );
  }
}
