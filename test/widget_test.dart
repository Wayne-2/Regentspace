import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regentspace/components/recent_activities.dart';
import 'package:regentspace/components/timeconverter.dart';

void main() {
  test('formatTime labels recent timestamps', () {
    final now = DateTime.now();
    expect(formatTime(now.toIso8601String()), 'Just now');
    expect(
      formatTime(now.subtract(const Duration(minutes: 5)).toIso8601String()),
      '5 min ago',
    );
    expect(
      formatTime(now.subtract(const Duration(hours: 2)).toIso8601String()),
      '2 hrs ago',
    );
  });

  test('getServiceIcon maps common services', () {
    expect(getServiceIcon('Airtime'), Icons.phone_android);
    expect(getServiceIcon('Data'), Icons.wifi);
    expect(getServiceIcon('Cable TV'), Icons.tv);
    expect(getServiceIcon('Electricity'), Icons.flash_on);
    expect(getServiceIcon('Wallet funding'), Icons.account_balance_wallet_rounded);
    expect(getServiceIcon('Withdrawal'), Icons.arrow_upward_rounded);
  });

  testWidgets('renders a formatted relative time label', (tester) async {
    final label = formatTime(
      DateTime.now().subtract(const Duration(minutes: 5)).toIso8601String(),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Text(label))));
    expect(find.text('5 min ago'), findsOneWidget);
  });
}
