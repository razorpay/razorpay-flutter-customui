import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:razorpay_flutter_customui/razorpay_flutter_customui.dart';

void main() {
  const MethodChannel channel = MethodChannel('razorpay_flutter_customui');

  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> calls;

  void mockNative(Object? Function(MethodCall call) answer) {
    calls = <String>[];
    channel.setMockMethodCallHandler((call) async {
      calls.add(call.method);
      return answer(call);
    });
  }

  tearDown(() {
    channel.setMockMethodCallHandler(null);
    debugDefaultTargetPlatformOverride = null;
  });

  group('applePay.canMakePayment', () {
    test('asks native on iOS and returns its answer', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      mockNative((_) => true);

      expect(await Razorpay().applePay.canMakePayment(), isTrue);
      expect(calls, ['applePayCanMakePayment']);
    });

    test('returns false when native says no', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      mockNative((_) => false);

      expect(await Razorpay().applePay.canMakePayment(), isFalse);
    });

    test('returns false when native fails', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      mockNative((_) => throw PlatformException(code: 'UNAVAILABLE'));

      expect(await Razorpay().applePay.canMakePayment(), isFalse);
    });

    test('returns false on Android without calling native', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      mockNative((_) => true);

      expect(await Razorpay().applePay.canMakePayment(), isFalse);
      expect(calls, isEmpty);
    });
  });
}
