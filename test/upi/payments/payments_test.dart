import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:razorpay_flutter_customui/src/upi/payments/payments.dart';
import 'package:razorpay_flutter_customui/src/upi/shared/transport.dart';

class _Api implements Transport {
  final List<Uri> requests = [];
  late String method;
  late Map<String, String> headers;
  Map<String, dynamic>? payload;
  late Object next;

  @override
  Future<Reply> send(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    Map<String, dynamic>? body,
  }) async {
    requests.add(uri);
    this.method = method;
    this.headers = headers;
    payload = body;
    final response = next;
    if (response is Reply) return response;
    throw response;
  }
}

void main() {
  const link = 'upi://pay?pa=test%40upi&tr=123';
  const options = <String, dynamic>{
    'key': 'rzp_test_key',
    'amount': 100,
    'order_id': 'order_123',
    'method': 'upi',
    '_[flow]': 'intent',
    'upi_app_package_name': 'com.google.android.apps.nbu.paisa.user',
    'notes': {'reference': 'test'},
    'display_logo': false,
    '_[checkout_id]': 'stale',
    'local_payment_id': 'stale',
  };
  const context = <String, dynamic>{
    'app': 'gpay',
    'app_name': 'Cinema',
    'package_name': 'test.cinema',
    'locale': 'en_IN',
    'data_network_type': 'wifi',
    'cellular_network_type': '4g',
    'unrelated': 'private',
  };

  late _Api api;
  late Payments android;
  late Payments ios;
  setUp(() {
    api = _Api();
    android = Payments(
      api,
      'android',
      options,
      context,
      'check123',
      'local123',
    );
    ios = Payments(
      api,
      'ios',
      {...options, 'key': 'rzp_live_partner_example', 'account_id': 'acc_test'},
      context,
      'check123',
      'local123',
    );
  });

  test(
    'Android JSON preserves merchant data and replaces client fields',
    () async {
      api.next = Reply(200, {
        'payment_id': 'pay_123',
        'data': {'intent_url': link},
      });
      final payment = await android.create();
      expect(payment.paymentId, 'pay_123');
      expect(payment.intentUrl, link);
      expect(api.method, 'POST');
      expect(
        api.requests.single.toString(),
        'https://api.razorpay.com/v1/payments/create/ajax',
      );
      expect(api.headers['Content-Type'], 'application/json');
      expect(api.payload, {
        'key_id': 'rzp_test_key',
        'method': 'upi',
        'amount': 100,
        'order_id': 'order_123',
        'currency': 'INR',
        'notes': {'reference': 'test'},
        '_': {
          'checkout_id': 'check123',
          'app': 'gpay',
          'flow': 'intent',
          'os': 'android',
          'platform': 'mobile_sdk',
          'library': 'custom',
          'library_version': pluginVersion,
          'package_name': 'test.cinema',
          'locale': 'en_IN',
          'data_network_type': 'wifi',
          'cellular_network_type': '4g',
        },
      });
    },
  );

  test(
    'iOS carries checkout alias, merchant app and partner status query',
    () async {
      api.next = Reply(200, {'payment_id': 'pay_123', 'intent_url': link});
      expect((await ios.create()).intentUrl, link);
      expect(api.requests.single.queryParameters, {
        'key_id': 'rzp_live_partner_example',
      });
      expect(api.payload!['_']['id'], 'check123');
      expect(api.payload!['_']['app_name'], 'Cinema');
      expect(api.payload!['_']['os'], 'ios');
      api.next = Reply(200, {'status': 'created'});
      expect(await ios.status('pay_123'), isNull);
      expect(api.requests.last.queryParameters, {
        'key_id': 'rzp_live_partner_example',
        'platform': 'ios_sdk',
        'account_id': 'acc_test',
      });
    },
  );

  test('create timeout is one terminal failure, no second request', () async {
    api.next = TimeoutException('test');
    await expectLater(
      android.create(),
      throwsA(
        isA<PaymentFailure>()
            .having((e) => e.code, 'network error', 2)
            .having((e) => e.message, 'message', contains('timed out')),
      ),
    );
    expect(api.requests, hasLength(1));
  });

  test('malformed ID or missing link cannot launch', () async {
    for (final reply in [
      Reply(200, {'intent_url': link}),
      Reply(200, {'payment_id': 'pay_123/../other', 'intent_url': link}),
      Reply(200, {'payment_id': 'pay_123', 'data': 1}),
      Reply(400, {'payment_id': 'pay_123', 'intent_url': link}),
    ]) {
      api.next = reply;
      await expectLater(android.create(), throwsA(isA<PaymentFailure>()));
    }
    await expectLater(
      android.cancel('pay_123?test'),
      throwsA(isA<PaymentFailure>()),
    );
    expect(api.requests, hasLength(4));
  });

  test('status only accepts backend success for this payment', () async {
    final success = {
      'razorpay_payment_id': 'pay_123',
      'razorpay_order_id': 'order_123',
      'razorpay_signature': 'test',
    };
    for (final next in [
      TimeoutException('test'),
      Reply(503, success),
      Reply(429, {}),
      Reply(200, {...success, 'status': 'created'}),
    ]) {
      api.next = next;
      expect(await android.status('pay_123'), isNull);
    }
    api.next = Reply(200, success);
    expect(await android.status('pay_123'), success);
    expect(api.method, 'GET');
    expect(
      api.requests.last.toString(),
      'https://api.razorpay.com/v1/payments/pay_123/status?key_id=rzp_test_key',
    );
    for (final bad in [
      {...success, 'razorpay_payment_id': 'pay_456'},
      {...success, 'razorpay_order_id': 'order_456'},
      {...success, 'status': 'failed'},
      {'status': 'captured'},
    ]) {
      api.next = Reply(200, bad);
      await expectLater(
        android.status('pay_123'),
        throwsA(isA<PaymentFailure>()),
      );
    }
  });

  test('backend error wins over success-shaped fields', () async {
    final detail = {'code': 'BAD_REQUEST_ERROR', 'description': 'Rejected'};
    api.next = Reply(200, {'error': detail, 'razorpay_payment_id': 'pay_123'});
    final failure = throwsA(
      isA<PaymentFailure>()
          .having((e) => e.message, 'message', 'Rejected')
          .having((e) => e.error, 'error', {'error': detail}),
    );
    await expectLater(ios.create(), failure);
    await expectLater(ios.status('pay_123'), failure);
  });

  test(
    'cancel uses platform-specific GET with public key only on Android',
    () async {
      api.next = Reply(200, {});
      await android.cancel('pay_123');
      expect(api.method, 'GET');
      expect(
        api.requests.single.toString(),
        'https://api.razorpay.com/v1/payments/pay_123/cancel?platform=android_sdk',
      );
      expect(
        api.headers['Authorization'],
        'Basic ${base64Encode(utf8.encode('rzp_test_key:'))}',
      );
      await ios.cancel('pay_123');
      expect(api.headers, isEmpty);
      expect(api.requests.last.queryParameters, {'platform': 'ios_sdk'});
    },
  );
}
