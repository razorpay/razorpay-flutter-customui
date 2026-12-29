import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:razorpay_flutter_customui/razorpay_flutter_customui.dart';
import 'package:razorpay_flutter_customui/src/upi/router.dart';
import 'package:razorpay_flutter_customui/src/upi/shared/bridge.dart';
import 'package:razorpay_flutter_customui/src/upi/shared/transport.dart';

class _StatusOnly implements Transport {
  int polls = 0;

  @override
  Future<Reply> send(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    Map<String, dynamic>? body,
  }) async {
    expect(method, 'GET');
    expect(uri.path, '/v1/payments/pay_existing/status');
    expect(uri.queryParameters['key_id'], 'rzp_test_host');
    polls++;
    return const Reply(200, {'razorpay_payment_id': 'pay_existing'});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'merchant already listening when the new engine receives restore',
    () async {
      const session = {
        'local_payment_id': '0123456789abcd',
        'payment_id': 'pay_existing',
        'checkout_id': 'existing',
        'key_id': 'rzp_test_host',
      };
      const recovery = MethodChannel('razorpay_flutter_customui/recovery');
      const native = MethodChannel('razorpay_flutter_customui');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final api = _StatusOnly();
      UpiRouter.testFactory = (key, os) => UpiRouter(key, os, api, UpiBridge());
      messenger.setMockMethodCallHandler(native, (call) async => null);
      final actions = <String>[];
      messenger.setMockMethodCallHandler(UpiBridge.channel, (call) async {
        actions.add(call.method);
        switch (call.method) {
          case 'settings':
            return null;
          case 'context':
            return <String, dynamic>{};
          case 'read':
            return jsonEncode({
              ...session,
              'enabled': true,
              'platform': 'android',
              'app': 'google_pay',
              'recovery': true,
            });
          default:
            return true;
        }
      });
      final received = <Map>[];
      final merchant = Razorpay();
      merchant.on(
        Razorpay.EVENT_PAYMENT_SUCCESS,
        received.add,
        unwrapData: true,
      );
      merchant.initilizeSDK('rzp_test_host');
      await Future<void>.delayed(Duration.zero);
      expect(actions, contains('recoveryReady'));
      expect(received, isEmpty);
      await messenger.handlePlatformMessage(
        recovery.name,
        recovery.codec.encodeMethodCall(const MethodCall('restore', session)),
        null,
      );
      await Future<void>.delayed(Duration.zero);
      expect(api.polls, 1);
      expect(actions, containsAllInOrder(['checking', 'dismiss']));
      expect(received, [
        {'razorpay_payment_id': 'pay_existing'},
      ]);
      merchant.clear();
      UpiRouter.testFactory = null;
    },
  );
}
