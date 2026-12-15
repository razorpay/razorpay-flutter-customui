import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:razorpay_flutter_customui/razorpay_flutter_customui.dart';

void main() {
  const MethodChannel channel = MethodChannel('razorpay_flutter_customui');

  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    channel.setMockMethodCallHandler((MethodCall methodCall) async {
      return '42';
    });
  });

  tearDown(() {
    channel.setMockMethodCallHandler(null);
  });

  test('getPlatformVersion', () async {
    // expect(await RazorpayFlutterCustomui.platformVersion, '42');
  });

  group('submit validation', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('disarms OTP Assist before reporting an error and allows a plain retry',
        () async {
      final calls = <String>[];
      channel.setMockMethodCallHandler((call) async {
        if (call.method == 'resync') return null;
        if (call.method == 'disarmOtpAssist') {
          await Future<void>.delayed(Duration.zero);
        }
        calls.add(call.method);
        if (call.method == 'submit') return {'type': 0, 'data': {}};
        return null;
      });

      final razorpay = Razorpay();
      razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, (response) {
        expect(response['data']['code'], Razorpay.INVALID_OPTIONS);
        calls.add('error');
      });

      await razorpay.submit({});
      await razorpay.submit({'key': 'rzp_test_key'});
      expect(calls, ['disarmOtpAssist', 'error', 'submit']);
    });

    test('preserves the validation error if native cleanup fails', () async {
      channel.setMockMethodCallHandler((call) async {
        if (call.method == 'resync') return null;
        throw PlatformException(code: 'UNAVAILABLE');
      });
      final razorpay = Razorpay();
      Map<dynamic, dynamic>? error;
      razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, (response) {
        error = response;
      });

      await razorpay.submit({'key': null});
      expect(error?['data']['code'], Razorpay.INVALID_OPTIONS);
    });

    test('skips Android cleanup on iOS', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final calls = <String>[];
      channel.setMockMethodCallHandler((call) async {
        calls.add(call.method);
        return null;
      });
      await Razorpay().submit({});
      expect(calls, isEmpty);
    });
  });

  test('on() default (unwrapData: false) delivers the raw {type, data} envelope', () async {
    channel.setMockMethodCallHandler((MethodCall methodCall) async {
      if (methodCall.method == 'submit') {
        return {
          'type': 0,
          'data': {'razorpay_payment_id': 'pay_123'},
        };
      }
      if (methodCall.method == 'resync') return null;
      return null;
    });

    final razorpay = Razorpay();
    Map<dynamic, dynamic>? received;
    razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, (Map<dynamic, dynamic> response) {
      received = response;
    });

    await razorpay.submit({'key': 'rzp_test_key'});

    expect(received, isNotNull);
    expect(received!['type'], 0);
    expect(received!['data'], {'razorpay_payment_id': 'pay_123'});
    expect(received!['razorpay_payment_id'], isNull);
  });

  test('on(unwrapData: true) delivers just the inner data map', () async {
    channel.setMockMethodCallHandler((MethodCall methodCall) async {
      if (methodCall.method == 'submit') {
        return {
          'type': 0,
          'data': {'razorpay_payment_id': 'pay_456'},
        };
      }
      if (methodCall.method == 'resync') return null;
      return null;
    });

    final razorpay = Razorpay();
    Map<dynamic, dynamic>? received;
    razorpay.on(
      Razorpay.EVENT_PAYMENT_SUCCESS,
      (Map<dynamic, dynamic> response) {
        received = response;
      },
      unwrapData: true,
    );

    await razorpay.submit({'key': 'rzp_test_key'});

    expect(received, isNotNull);
    expect(received!['razorpay_payment_id'], 'pay_456');
    expect(received!.containsKey('type'), isFalse);
  });
}
