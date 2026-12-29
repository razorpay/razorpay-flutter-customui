import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:razorpay_flutter_customui/razorpay_flutter_customui.dart';
import 'package:razorpay_flutter_customui/src/upi/recovery/android_recovery.dart';
import 'package:razorpay_flutter_customui/src/upi/router.dart';
import 'package:razorpay_flutter_customui/src/upi/shared/bridge.dart';
import 'package:razorpay_flutter_customui/src/upi/shared/transport.dart';

const _key = 'rzp_test_pvr';
const _options = <String, dynamic>{
  'key': _key,
  'order_id': 'order_123',
  'method': 'upi',
  '_[flow]': 'intent',
  'upi_app_package_name': 'google_pay',
  'amount': 100,
};
const _success = {
  'razorpay_payment_id': 'pay_123',
  'razorpay_order_id': 'order_123',
  'razorpay_signature': 'fixture',
};
const _native = MethodChannel('razorpay_flutter_customui');

class _Backend implements Transport {
  bool enabled = true;
  bool timeout = false;
  bool analytics = false;
  bool useV2Table = true;
  int creates = 0;
  int polls = 0;
  Completer<Reply>? delayedStatus;
  int cancels = 0;
  final events = <Map>[];

  bool cacheMissing = false;
  String? settings() => cacheMissing
      ? null
      : jsonEncode({
          'flutter_upi': {
            'enabled': enabled,
            'app_checks': true,
            'recovery': true,
            'immediate': true,
            'analytics': {
              'enabled': analytics,
              'use_v2_table': useV2Table,
              'key': 'fixture',
              'identifier': 'fixture',
            },
            'targets': [
              {'key_id': _key},
            ],
          },
        });

  @override
  Future<Reply> send(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    Map<String, dynamic>? body,
  }) async {
    switch (uri.path) {
      case '/v1/payments/create/ajax':
        creates++;
        if (timeout) throw TimeoutException('offline');
        return const Reply(200, {
          'payment_id': 'pay_123',
          'data': {'intent_url': 'upi://pay?pa=test%40upi&tr=123'},
        });
      case '/v1/payments/pay_123/status':
        polls++;
        if (delayedStatus != null) return delayedStatus!.future;
        return const Reply(200, _success);
      case '/v1/payments/pay_123/cancel':
        cancels++;
        return const Reply(200, {});
      case '/v1/track':
        events.addAll((body!['events'] as List).cast<Map>());
        return const Reply(200, {});
      default:
        throw StateError('Unexpected endpoint');
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final native = <Map>[];
  final stored = <String, String>{};
  final launched = <String>[];
  final callbacks = <Map>[];
  final actions = <String>[];
  final loaderOptions = <Map>[];
  const savedId = '1234567890abcd';
  const session = {
    'key_id': _key,
    'checkout_id': 'checkout123',
    'local_payment_id': savedId,
    'payment_id': 'pay_123',
    'order_id': 'order_123',
  };
  void saveAttempt() {
    stored['attempt.$savedId'] = jsonEncode({
      ...session,
      'enabled': true,
      'recovery': true,
      'platform': 'android',
      'app': 'google_pay',
    });
  }

  late _Backend api;
  late Razorpay razorpay;
  late bool accept;

  Future<void> signal(String kind) async {
    await messenger.handlePlatformMessage(
      UpiBridge.channel.name,
      UpiBridge.channel.codec.encodeMethodCall(
        MethodCall('signal', {'local_payment_id': launched.last, 'kind': kind}),
      ),
      null,
    );
  }

  Future<void> initialize([TargetPlatform os = TargetPlatform.android]) async {
    debugDefaultTargetPlatformOverride = os;
    razorpay.initilizeSDK(_key);
    await Future<void>.delayed(Duration.zero);
  }

  setUp(() {
    native.clear();
    stored.clear();
    launched.clear();
    callbacks.clear();
    actions.clear();
    loaderOptions.clear();
    AndroidRecovery.discard();
    api = _Backend();
    accept = true;
    razorpay = Razorpay();
    UpiRouter.testFactory =
        (key, platform) => UpiRouter(key, platform, api, UpiBridge());
    messenger.setMockMethodCallHandler(_native, (call) async {
      if (call.method == 'submit') {
        native.add(call.arguments);
        return {
          'type': 0,
          'data': {'razorpay_payment_id': 'pay_native'},
        };
      }
      return null;
    });
    messenger.setMockMethodCallHandler(UpiBridge.channel, (call) async {
      actions.add(call.method);
      if (call.method == 'recoveryReady') return false;
      final args = call.arguments as Map;
      switch (call.method) {
        case 'show':
          loaderOptions.add(args);
          return true;
        case 'settings':
          return api.settings();
        case 'context':
          return {
            'package_name': 'test.pvr',
            'app_version': '1.0',
            if (args['app'] == 'google_pay') 'app': 'google_pay',
          };
        case 'read':
          return stored[args['key']];
        case 'write':
          final key = args['key'] as String;
          if (args['value'] == null) {
            stored.remove(key);
          } else {
            stored[key] = args['value'];
          }
          return true;
        case 'open':
          final id = args['local_payment_id'] as String;
          expect(jsonDecode(stored['attempt.$id']!)['payment_id'], 'pay_123');
          launched.add(id);
          return accept;
        default:
          return true;
      }
    });
  });

  tearDown(() {
    razorpay.clear();
    messenger.setMockMethodCallHandler(_native, null);
    messenger.setMockMethodCallHandler(UpiBridge.channel, null);
    UpiRouter.testFactory = null;
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    'restore polls before SDK init and dispatches once to the matching late listener',
    () async {
      saveAttempt();
      await AndroidRecovery.restore(session);
      expect(api.polls, 1);
      expect(stored.containsKey('attempt.$savedId'), isFalse);
      expect(actions, containsAllInOrder(['read', 'checking', 'dismiss']));
      expect(api.creates, 0);
      expect(launched, isEmpty);
      expect(native, isEmpty);
      razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, callbacks.add);
      razorpay.initilizeSDK('rzp_test_other');
      await Future<void>.delayed(Duration.zero);
      expect(callbacks, isEmpty);
      await initialize();
      await initialize();
      expect(callbacks, [
        {'type': 0, 'data': _success},
      ]);
    },
  );

  test(
    'restored cancel wins over a delayed authorization and duplicate returns',
    () async {
      saveAttempt();
      api.delayedStatus = Completer<Reply>();
      final work = AndroidRecovery.restore(session);
      await Future<void>.delayed(Duration.zero);
      expect(api.polls, 1);
      await AndroidRecovery.restore(session);
      await razorpay.submit(_options);
      launched.add(savedId); // signal() addresses the existing Android handoff.
      await signal('result');
      await signal('resumed');
      await signal('cancel');
      await work;
      razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, callbacks.add);
      razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, callbacks.add);
      await initialize();
      api.delayedStatus!.complete(const Reply(200, _success));
      await Future<void>.delayed(Duration.zero);
      expect(callbacks, [
        {
          'type': 1,
          'data': {'code': 0, 'message': 'Payment cancelled by user'},
        },
      ]);
      expect(api.cancels, 1);
      expect(api.polls, 1);
      expect(api.creates, 0);
      expect(native, isEmpty);
      expect(stored.containsKey('attempt.$savedId'), isFalse);
      expect(actions.where((a) => a == 'dismiss'), hasLength(1));
    },
  );

  test('Android keeps intermediate analytics on engine restoration', () async {
    saveAttempt();
    stored['attempt.$savedId'] = jsonEncode({
      ...jsonDecode(stored['attempt.$savedId']!) as Map,
      'analytics': true,
      'use_v2_table': false,
    });
    await AndroidRecovery.restore({
      ...session,
      'analytics_key': 'fixture',
      'identifier': 'fixture',
    });
    razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, callbacks.add);
    await initialize();
    await pumpEventQueue();
    expect(api.polls, 1);
    expect(api.creates, 0);
    expect(callbacks, [
      {'type': 0, 'data': _success}
    ]);
    expect(api.events.last['event'], 'flutter.upi.merchant_callback');
    for (final event in api.events) {
      expect(event.containsKey('event_version'), isFalse);
      expect(event['properties']['local_payment_id'], savedId);
    }
  });

  test('mismatched and unreadable records never restart a payment', () async {
    saveAttempt();
    await AndroidRecovery.restore({...session, 'payment_id': 'pay_other'});
    stored['attempt.$savedId'] = '{';
    await AndroidRecovery.restore(session);
    expect(api.polls, 0);
    expect(api.creates, 0);
    expect(launched, isEmpty);
    expect(AndroidRecovery.busy, isFalse);
    expect(actions.where((a) => a == 'dismiss'), hasLength(2));
  });

  test(
    'both platforms read native settings without a custom router',
    () async {
      UpiRouter.testFactory = null;
      int reads = 0;
      messenger.setMockMethodCallHandler(UpiBridge.channel, (call) async {
        if (call.method == 'settings') reads++;
        return null;
      });
      await initialize();
      await initialize(TargetPlatform.iOS);
      expect(reads, 2);
      await razorpay.submit(_options);
      expect(native, [_options]);
    },
  );

  test('first submit uses native until the SDK fills the cache', () async {
    api.cacheMissing = true;
    await initialize();
    await razorpay.submit(_options);
    expect(native, [_options]);
    api.cacheMissing = false;
    final payment = razorpay.submit(_options);
    await pumpEventQueue();
    expect(launched, hasLength(1));
    await signal('result');
    await payment;
    expect(api.creates, 1);
    expect(native, [_options]);
  });

  test('no settings and master off keep native SDK', () async {
    await razorpay.submit(_options);
    api.enabled = false;
    await initialize();
    await razorpay.submit(_options);
    expect(native, [_options, _options]);
    expect(api.creates, 0);
    expect(launched, isEmpty);
  });

  test(
    'other merchants, methods and unsupported variants stay native',
    () async {
      await initialize();
      final variants = [
        {'key': 'rzp_test_elsewhere'},
        {'method': 'card'},
        {'_[flow]': 'collect'},
        {'recurring': 1},
        {'provider': 'cred'},
        {'currency': 'USD'},
        {'upi_global': true},
        {'upi_app_package_name': ''},
        {'upi_app_package_name': 'unknown'},
      ];
      for (final variant in variants) {
        await razorpay.submit({..._options, ...variant});
      }
      expect(native, hasLength(variants.length));
      expect(api.creates, 0);
    },
  );

  test(
    'double tap, resume before result and rollback during payment',
    () async {
      api.analytics = true;
      await initialize();
      razorpay.on(
        Razorpay.EVENT_PAYMENT_SUCCESS,
        callbacks.add,
        unwrapData: true,
      );
      final first = razorpay.submit(_options);
      await razorpay.submit(_options);
      await Future<void>.delayed(Duration.zero);
      expect(launched, hasLength(1));
      api.enabled = false;
      await signal('resumed');
      await signal('result');
      await first;
      await Future<void>.delayed(Duration.zero);
      expect(callbacks, [_success]);
      expect(api.polls, 1);
      expect(api.creates, 1);
      expect(native, isEmpty);
      expect(api.events.last['event'], 'flutter.upi.merchant_callback');
      expect(
        api.events.map((e) => e['properties']['local_payment_id']).toSet(),
        {launched.single},
      );
      expect(api.events.every((e) => e['event_version'] == 'v2'), isTrue);
      await razorpay.submit(_options);
      expect(native, [_options]);
      expect(api.creates, 1);
      expect(callbacks.last['razorpay_payment_id'], 'pay_native');
    },
  );

  test(
    'timeout fails without launch or native fallback, next tap can retry',
    () async {
      await initialize();
      api.timeout = true;
      razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, callbacks.add);
      await razorpay.submit(_options);
      expect(api.creates, 1);
      expect(launched, isEmpty);
      expect(callbacks.single['data']['code'], 2);
      api.timeout = false;
      accept = false;
      await razorpay.submit(_options);
      expect(api.creates, 2);
      expect(callbacks.last['data']['code'], 100);
      expect(native, isEmpty);
      expect(api.cancels, 0);
    },
  );

  test(
      'Flutter table change affects the next payment and leaves polling intact',
      () async {
    api.analytics = true;
    api.useV2Table = false;
    await initialize();
    razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, callbacks.add);
    final first = razorpay.submit(_options);
    await pumpEventQueue();
    final saved = jsonDecode(stored['attempt.${launched.single}']!);
    expect(saved['use_v2_table'], isFalse);
    api.useV2Table = true;
    await signal('result');
    await first;
    await pumpEventQueue();
    expect(api.events.last['event'], 'flutter.upi.merchant_callback');
    expect(api.events.any((e) => e.containsKey('event_type')), isFalse);
    api.events.clear();
    final next = razorpay.submit(_options);
    await pumpEventQueue();
    await signal('result');
    await next;
    await pumpEventQueue();
    expect(api.events.last['event'], 'flutter.upi.merchant_callback');
    expect(api.events.every((e) => e['event_version'] == 'v2'), isTrue);
    expect(api.creates, 2);
    expect(api.polls, 2);
    expect(callbacks, hasLength(2));
    expect(native, isEmpty);
  });

  test('loader honors display_logo without passing payment data', () async {
    await initialize();
    api.timeout = true;
    await razorpay.submit({..._options, 'display_logo': false});
    await razorpay.submit(_options);
    expect(loaderOptions.map((args) => args['display_logo']), [false, true]);
    for (final options in loaderOptions) {
      expect(
          options.keys,
          unorderedEquals([
            'local_payment_id',
            'recovery',
            'display_logo',
          ]));
    }
  });

  test('only Android requests legacy resync when a listener registers',
      () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(_native, (call) async {
      calls.add(call.method);
      return null;
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, callbacks.add);
    await pumpEventQueue();
    expect(calls, isEmpty);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, callbacks.add);
    await pumpEventQueue();
    expect(calls, ['resync']);
  });

  test('iOS returns original flat data once to a late listener', () async {
    await initialize(TargetPlatform.iOS);
    final result = razorpay.submit(_options);
    await Future<void>.delayed(Duration.zero);
    await signal('active');
    await result;
    razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, callbacks.add);
    expect(callbacks, isEmpty);
    razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, callbacks.add);
    razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, callbacks.add);
    expect(callbacks, [_success]);
  });

  test('confirmed iOS cancel never returns a second result', () async {
    await initialize(TargetPlatform.iOS);
    razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, callbacks.add);
    final result = razorpay.submit(_options);
    await Future<void>.delayed(Duration.zero);
    await signal('cancel');
    await result;
    expect(callbacks, [
      {'error': 'Payment cancelled by user'},
    ]);
    expect(api.cancels, 1);
    expect(api.polls, 0);
  });

  test('Android retry uses a new local ID but the same checkout', () async {
    api.analytics = true;
    await initialize();
    razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, callbacks.add);
    razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, callbacks.add);
    final first = razorpay.submit(_options);
    await Future<void>.delayed(Duration.zero);
    await signal('cancel');
    await first;
    final next = razorpay.submit(_options);
    await Future<void>.delayed(Duration.zero);
    await signal('result');
    await next;
    await Future<void>.delayed(Duration.zero);
    expect(api.creates, 2);
    expect(api.cancels, 1);
    expect(callbacks.first['data']['code'], 0);
    expect(callbacks.last, {'type': 0, 'data': _success});
    expect(api.events.map((e) => e['checkout_id']).toSet(), hasLength(1));
    expect(
      api.events.map((e) => e['properties']['local_payment_id']).toSet(),
      launched.toSet(),
    );
    expect(launched.toSet(), hasLength(2));
  });

  test('iOS launch failure matches the native error shape', () async {
    await initialize(TargetPlatform.iOS);
    accept = false;
    razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, callbacks.add);
    await razorpay.submit(_options);
    expect(callbacks.single, {
      'code': 0,
      'description': 'Could not open the UPI app.',
    });
    expect(native, isEmpty);
    expect(api.polls, 0);
  });

  test('late error cannot leak into another checkout', () async {
    await initialize();
    api.timeout = true;
    await razorpay.submit(_options);
    razorpay.initilizeSDK('rzp_test_another');
    razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, callbacks.add);
    expect(callbacks, isEmpty);
  });
}
