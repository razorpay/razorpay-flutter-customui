import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:razorpay_flutter_customui_example/main.dart';

void main() {
  Future<void> startPurchase(WidgetTester tester, Completer<void> armed,
      List<String> calls) async {
    const customUi = MethodChannel('razorpay_flutter_customui');
    const upi = MethodChannel('razorpay_flutter_customui/upi');
    const otp = MethodChannel('razorpay_flutter_otp_assist');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    // Initialization also requests UPI metadata. These card tests stay offline.
    messenger.setMockMethodCallHandler(upi, (call) async {
      expect(call.method, 'context');
      return <String, dynamic>{};
    });
    messenger.setMockMethodCallHandler(otp, (call) async {
      calls.add(call.method);
      await armed.future;
      return null;
    });
    messenger.setMockMethodCallHandler(customUi, (call) async {
      if (call.method == 'getPaymentMethods') {
        return {'netbanking': {}, 'wallet': {}};
      }
      if (call.method == 'submit') {
        calls.add(call.method);
        expect(call.arguments['method'], 'card');
        expect(call.arguments['key'], startsWith('rzp_test_'));
        return {'type': 0, 'data': {}};
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(upi, null);
      messenger.setMockMethodCallHandler(otp, null);
      messenger.setMockMethodCallHandler(customUi, null);
    });

    await tester.pumpWidget(const MyApp(purchaseKey: 'rzp_test_dummy'));
    await tester.tap(find.text('Purchase'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Submit'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Submit'));
    await tester.pump();
    expect(calls, ['startSmsListener']);
  }

  testWidgets('Purchase waits for OTP Assist and ignores double taps',
      (tester) async {
    final armed = Completer<void>();
    final calls = <String>[];
    await startPurchase(tester, armed, calls);
    await tester.tap(find.text('Submit'));
    armed.complete();
    await tester.pumpAndSettle();
    expect(calls, ['startSmsListener', 'submit']);
  });

  testWidgets('OTP Assist failure still allows a card payment', (tester) async {
    final armed = Completer<void>();
    final calls = <String>[];
    await startPurchase(tester, armed, calls);
    armed.completeError(PlatformException(code: 'UNAVAILABLE'));
    await tester.pumpAndSettle();
    expect(calls, ['startSmsListener', 'submit']);
  });

  testWidgets('A stalled OTP request cannot hold up checkout', (tester) async {
    final armed = Completer<void>();
    final calls = <String>[];
    await startPurchase(tester, armed, calls);
    await tester.pump(const Duration(seconds: 2));
    expect(calls, ['startSmsListener', 'submit']);
    armed.complete();
    await tester.pumpAndSettle();
    expect(calls, ['startSmsListener', 'submit']);
  });
}
