import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:razorpay_flutter_customui/razorpay_flutter_customui.dart';
import 'package:razorpay_flutter_customui/src/upi/telemetry.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const checkout = MethodChannel('razorpay_flutter_customui');
  const key = 'rzp_test_dummy';
  const options = {
    'key': key,
    'method': 'upi',
    '_[flow]': 'intent',
    'upi_app_package_name': 'test.bank',
    'order_id': 'order_dummy',
  };
  final submitted = <Map>[];
  final rows = <Map>[];
  final markers = <String, String?>{};
  int coldReads = 0;
  bool disabled = false;

  Future<void> signal(String id, String event, String stage) async {
    await messenger.handlePlatformMessage(
        CheckoutTrace.channel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall('event', {
          'id': id,
          'event': event,
          'stage': stage,
          'response': 'privateValue',
          'intent_url': 'upi://pay?pa=privateValue',
          'hostname': 'privateValue',
          'intent_url_present': true,
        })),
        (_) {});
  }

  setUp(() {
    submitted.clear();
    rows.clear();
    markers.clear();
    coldReads = 0;
    disabled = false;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(CheckoutTrace.channel, (call) async {
      if (call.method == 'listen') return null;
      if (call.method == 'settings') {
        if (coldReads-- > 0) return null;
        return {
          'process': 'current',
          'key': 'test',
          'sdk_identifier': 'wrapper',
          'isLumberjackEnabled': !disabled
        };
      }
      final name = call.arguments['key'] as String;
      if (call.method == 'read') return markers[name];
      if (name.startsWith('active.')) {
        markers[name] = call.arguments['value'];
        return true;
      }
      // A failed disk write prevents any network operation in this test.
      rows.add(jsonDecode(call.arguments['value']).single);
      return false;
    });
    messenger.setMockMethodCallHandler(checkout, (call) async {
      if (call.method != 'submit') return null;
      submitted.add(call.arguments);
      final id = call.arguments[CheckoutTrace.argument];
      if (id != null) {
        await signal('unknown', 'flutter.checkout.lifecycle', 'ignored');
        await signal(id, 'flutter.checkout.lifecycle', 'created');
        await signal(id, 'flutter.upi.launch', 'launch_requested');
      }
      return {
        'type': 0,
        'data': {
          'razorpay_payment_id': 'pay_dummy',
          'signature': 'privateValue'
        }
      };
    });
  });

  tearDown(() async {
    await pumpEventQueue(times: 60);
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(checkout, null);
    messenger.setMockMethodCallHandler(CheckoutTrace.channel, null);
  });

  test(
      'isolates retries and keeps the original merchant payload while Butler warms up',
      () async {
    coldReads = 2;
    final app = Razorpay();
    final callbacks = <Map>[];
    app.on(Razorpay.EVENT_PAYMENT_SUCCESS, (value) => callbacks.add(value),
        unwrapData: true);
    await app.submit(options);
    await app.submit(options);
    await pumpEventQueue(times: 100);
    expect(callbacks, hasLength(2));
    expect(callbacks.first['signature'], 'privateValue');
    expect(options.containsKey(CheckoutTrace.argument), isFalse);
    expect(rows.map((row) => row['stage']), [
      'created',
      'launch_requested',
      'dart_response_received',
      'merchant_callback',
      'created',
      'launch_requested',
      'dart_response_received',
      'merchant_callback',
    ]);
    expect(rows.map((r) => r['checkout_id']).toSet(), hasLength(1));
    expect(rows.map((r) => r['local_payment_id']).toSet(), hasLength(2));
    expect(rows.last['payment_id'], 'pay_dummy');
    expect(rows.first['selected_app'], 'test.bank');
    expect(jsonEncode(rows), isNot(contains('privateValue')));
    expect(markers.values.every((v) => v == null), isTrue);
  });

  test(
      'interrupted is emitted once for an unfinished attempt in another process',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    markers['active.ios.$key'] = jsonEncode({
      'process': 'old',
      'attempt': 'attemptOld',
      'checkout': 'checkoutOld',
      'payment': 'pay_old',
      'stage': 'paused',
      'at': 1
    });
    final app = Razorpay();
    app.initilizeSDK(key);
    app.initilizeSDK(key);
    await pumpEventQueue(times: 50);
    expect(rows.single['event'], 'flutter.checkout.interrupted');
    expect(rows.single['local_payment_id'], 'attemptOld');
    expect(rows.single['last_stage'], 'paused');
    expect(markers['active.ios.$key'], isNull);
  });

  test(
      'non-intent payments bypass diagnostics and missing listeners are reported',
      () async {
    final app = Razorpay();
    await app.submit({...options, '_[flow]': 'collect'});
    expect(submitted.single.containsKey(CheckoutTrace.argument), isFalse);
    await app.submit(options);
    await pumpEventQueue(times: 60);
    expect(rows.last['stage'], 'listener_missing');
  });

  test('disabled native analytics still delivers the checkout response',
      () async {
    disabled = true;
    final app = Razorpay();
    final callbacks = <Map>[];
    app.on(Razorpay.EVENT_PAYMENT_SUCCESS, (value) => callbacks.add(value));
    await app.submit(options);
    await pumpEventQueue(times: 60);
    expect(callbacks.single['data']['razorpay_payment_id'], 'pay_dummy');
    expect(rows, isEmpty);
    expect(markers, isEmpty);
  });

  test('a replacement engine observes buffered and resynced replies separately',
      () async {
    const id = 'attemptDemo001';
    const checkoutId = 'checkoutId0001';
    Future<void> emit(int seq, String stage) async {
      await messenger.handlePlatformMessage(
          CheckoutTrace.channel.name,
          const StandardMethodCodec().encodeMethodCall(MethodCall('event', {
            'id': id,
            'event': 'flutter.checkout.callback',
            'stage': stage,
            'merchant': key,
            'checkout': checkoutId,
            'app': 'test.bank',
            'payment_id': 'pay_original',
            'sequence': seq,
            'eventId': 'original-$seq',
            'at': 1000 + seq,
            'elapsed': seq,
            'replay': stage == 'callback_buffered'
          })),
          (_) {});
    }

    var available = false;
    messenger.setMockMethodCallHandler(checkout, (call) async {
      if (call.method != 'resync' || !available) return null;
      await emit(10, 'callback_resynced');
      return {
        'type': 1,
        'data': {'code': 100}
      };
    });
    final app = Razorpay();
    final callbacks = <Map>[];
    app.initilizeSDK(key);
    await emit(9, 'callback_buffered');
    await emit(9, 'callback_buffered');
    await pumpEventQueue(times: 30);
    expect(rows.single['stage'], 'callback_buffered');
    expect(rows.single['event_id'], 'original-9');
    expect(rows.single['timestamp'], 1009);
    expect(callbacks, isEmpty);
    available = true;
    app.on(Razorpay.EVENT_PAYMENT_ERROR, (value) => callbacks.add(value));
    await pumpEventQueue(times: 60);
    expect(callbacks.single['data']['code'], 100);
    expect(rows.map((r) => r['stage']), [
      'callback_buffered',
      'callback_resynced',
      'dart_response_received',
      'merchant_callback'
    ]);
    expect(rows.map((r) => r['event_sequence']), [9, 10, 11, 12]);
    expect(
        rows.every((r) =>
            r['checkout_id'] == checkoutId &&
            r['local_payment_id'] == id &&
            r['payment_id'] == 'pay_original'),
        isTrue);
    expect(markers, isEmpty);
  });
}
