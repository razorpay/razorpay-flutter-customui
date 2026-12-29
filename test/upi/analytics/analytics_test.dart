import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:razorpay_flutter_customui/src/upi/analytics/analytics.dart';
import 'package:razorpay_flutter_customui/src/upi/shared/event.dart';
import 'package:razorpay_flutter_customui/src/upi/shared/settings.dart';
import 'package:razorpay_flutter_customui/src/upi/shared/transport.dart';

class _Memory implements Store {
  final values = <String, String>{};
  bool available = true;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<bool> write(String key, String? value) async {
    if (!available) throw StateError('Storage unavailable');
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
    return true;
  }
}

class _Client implements Transport {
  final bodies = <Map<String, dynamic>>[];
  final urls = <Uri>[];
  final requests = <Map<String, String>>[];
  Future<Reply> Function() respond = () async => const Reply(200, {});

  @override
  Future<Reply> send(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    Map<String, dynamic>? body,
  }) {
    urls.add(uri);
    requests.add(headers);
    bodies.add(body!);
    return respond();
  }
}

void main() {
  const immediate = UpiSettings(
    analytics: true,
    useV2Table: true,
    immediate: true,
    analyticsKey: 'test-upload-key',
    identifier: 'example',
  );
  const batched = UpiSettings(
    analytics: true,
    useV2Table: true,
    analyticsKey: 'test-upload-key',
    identifier: 'example',
  );
  const key = 'rzp_test_example';
  const intermediate = UpiSettings(
    analytics: true,
    useV2Table: false,
    immediate: true,
    analyticsKey: 'test-upload-key',
    identifier: 'example',
  );
  late _Memory store;
  late _Client client;

  setUp(() {
    store = _Memory();
    client = _Client();
  });

  Track tracker(UpiSettings settings, {String platform = 'android'}) =>
      UpiAnalytics(client, store, platform, key).tracker(
        settings: settings,
        checkoutId: 'check123',
        localPaymentId: 'local123',
        orderId: 'order_123',
        context: {
          'os_version': '17.5',
          'device_manufacturer': 'Example',
          'signature': 'secret',
          'contact': '+919999999999',
          'url': 'upi://pay?pa=user%40bank',
        },
      );

  for (final platform in ['android', 'ios']) {
    test(
        '$platform switches pending events only on explicit replay and '
        'keeps the same IDs', () async {
      client.respond = () async => const Reply(429, {});
      tracker(immediate, platform: platform)(
        UpiEvent.callback,
        "sdk_success",
        paymentId: 'pay_123',
        fields: const {'outcome': 'success'},
      );
      await pumpEventQueue();
      final v2 = client.bodies.single['events'].single;
      expect(v2['event_version'], 'v2');
      expect(v2['build_id'], pluginVersion);
      final uploader = UpiAnalytics(client, store, platform, key);
      await uploader.replay(const UpiSettings());
      expect(client.bodies, hasLength(1));
      client.respond = () async => const Reply(204, {});
      await uploader.replay(intermediate);
      expect(client.bodies, hasLength(2));
      expect(client.urls.last, client.urls.first);
      expect(client.requests.last, client.requests.first);
      final body = client.bodies.last;
      final event = body['events'].single as Map;
      expect(event.keys, unorderedEquals(['event', 'timestamp', 'properties']));
      expect(event['event'], v2['event']);
      expect(event['timestamp'], v2['timestamp']);
      final properties = event['properties'];
      expect(body['context']['sdk']['version'], pluginVersion);
      expect(properties['framework_version'], pluginVersion);
      expect(properties['platform_version'], pluginVersion);
      expect(properties['event_id'], v2['event_id']);
      expect(properties['merchant_key'], key);
      expect(properties['os'], platform);
      expect(properties['checkout_id'], 'check123');
      expect(properties['local_payment_id'], 'local123');
      expect(properties['payment_id'], 'pay_123');
      expect(properties['order_id'], 'order_123');
      expect(jsonEncode(body), isNot(contains('secret')));
      if (platform == 'ios') {
        expect(body['context']['merchant_key_id'], key);
        expect(properties['sdk_session_id'], 'check123');
      }
      await uploader.replay(immediate);
      expect(client.bodies, hasLength(2));
    });
  }

  test('replay accepts stable and beta builds and drops invalid IDs', () async {
    tracker(batched)(UpiEvent.lifecycle, 'created');
    await pumpEventQueue();
    final bucket = store.values.keys.single;
    final row = jsonDecode(store.values[bucket]!).single as Map;
    store.values[bucket] = jsonEncode([
      {...row, 'event_id': 'stable123', 'build_id': '1.6.0'},
      {...row, 'event_id': 'beta123', 'build_id': '1.6.1-beta.1'},
      {...row, 'event_id': 'invalid123', 'build_id': '1.6.1-beta.invalid'},
    ]);
    await UpiAnalytics(client, store, 'android', key).replay(intermediate);
    final events = client.bodies.single['events'] as List;
    expect(events.map((e) => e['properties']['framework_version']),
        ['1.6.0', '1.6.1-beta.1']);
  });

  test('offline replay retains IDs and timestamps and sends only V2', () async {
    client.respond = () async => throw TimeoutException('offline');
    final track = tracker(immediate);
    track(UpiEvent.lifecycle, 'created');
    track(UpiEvent.launch, 'dispatch_accepted', paymentId: 'pay_123');
    track(UpiEvent.launch, 'launch_requested');
    await pumpEventQueue();
    expect(client.bodies, hasLength(3));
    expect(
      client.urls.first.toString(),
      'https://lumberjack.razorpay.com/v1/track?key_id=$key',
    );
    expect(client.requests.first['x-identifier'], 'example');
    final events = client.bodies.map((b) => b['events'].single).toList();
    expect(events.first['origin'], 'customui_android');
    expect(events.first['properties']['payment_id'], isNull);
    expect(events.last['properties']['payment_id'], 'pay_123');
    expect(events.map((e) => e['event_id']).toSet(), hasLength(3));
    for (final e in events) {
      expect(e['event_version'], 'v2');
      expect(e['event_type'], 'checkout-custom');
      expect(e['checkout_id'], 'check123');
      expect(e['properties']['local_payment_id'], 'local123');
      expect(e['properties']['framework_version'], pluginVersion);
    }
    client.respond = () async => const Reply(204, {});
    final restarted = UpiAnalytics(client, store, 'android', key);
    await restarted.replay(immediate);
    expect(client.bodies.last['events'], events);
    await restarted.replay(immediate);
    expect(client.bodies, hasLength(4));
  });

  test(
    'iOS batching flushes on callback and strips sensitive fields',
    () async {
      client.respond = () async => const Reply(503, {});
      final track = tracker(batched, platform: 'ios');
      track(UpiEvent.lifecycle, 'created');
      track(
        UpiEvent.lifecycle,
        'resumed',
        fields: const {
          'source': 'upi://pay?pa=user%40bank',
          'unknown': 'secret'
        },
        paymentId: '+919999999999',
      );
      await pumpEventQueue();
      expect(client.bodies, isEmpty);
      track(UpiEvent.callback, 'merchant_callback',
          fields: const {'outcome': 'error'});
      await pumpEventQueue();
      final events = client.bodies.single['events'];
      expect(events, hasLength(3));
      expect(client.urls.single.query, isEmpty);
      expect(events.first['origin'], 'customui_ios');
      final serialized = jsonEncode([client.bodies, store.values]);
      for (final value in ['secret', '999999', 'upi://', 'signature']) {
        expect(serialized, isNot(contains(value)));
      }
      await UpiAnalytics(client, store, 'android', key).replay(batched);
      await UpiAnalytics(
        client,
        store,
        'ios',
        'rzp_test_other',
      ).replay(batched);
      expect(client.bodies, hasLength(1));
      await UpiAnalytics(client, store, 'ios', key).replay(batched);
      expect(client.bodies, hasLength(2));
    },
  );

  test(
    'a stalled upload does not block saving later events or erase them on ACK',
    () async {
      final blocked = Completer<Reply>();
      client.respond = () => blocked.future;
      final track = tracker(immediate);
      track(UpiEvent.lifecycle, 'created');
      await pumpEventQueue();
      client.respond = () async => const Reply(500, {});
      track(UpiEvent.launch, 'dispatch_accepted', paymentId: 'pay_123');
      await pumpEventQueue();
      expect(client.bodies, hasLength(2));
      expect(store.values.values.join(), contains('pay_123'));
      blocked.complete(const Reply(200, {}));
      await pumpEventQueue();
      await UpiAnalytics(client, store, 'android', key).replay(immediate);
      expect(client.bodies.last['events'], client.bodies[1]['events']);
    },
  );

  test(
    'immediate pause and callback retry failures but skip active uploads',
    () async {
      final blocked = Completer<Reply>();
      final track = tracker(immediate);
      client.respond = () => blocked.future;
      track(UpiEvent.lifecycle, 'created');
      await pumpEventQueue();
      client.respond = () async => const Reply(503, {});
      track(UpiEvent.launch, 'dispatch_accepted', paymentId: 'pay_123');
      await pumpEventQueue();
      final failed = client.bodies.last['events'].single;
      track(UpiEvent.lifecycle, 'paused');
      await pumpEventQueue();
      final paused = client.bodies.last['events'];
      expect(paused, hasLength(2));
      expect(paused.first, failed);
      expect(paused.last['event'], 'flutter.checkout.lifecycle');
      client.respond = () async => const Reply(200, {});
      track(UpiEvent.callback, 'merchant_callback');
      await pumpEventQueue();
      final finalBatch = client.bodies.last['events'];
      expect(finalBatch, hasLength(3));
      expect(finalBatch.take(2), paused);
      expect(finalBatch.last['event'], 'flutter.checkout.callback');
      blocked.complete(const Reply(200, {}));
      await pumpEventQueue();
      await UpiAnalytics(client, store, 'android', key).replay(immediate);
      expect(client.bodies, hasLength(4));
    },
  );

  test('disabled tracking and storage failures never upload', () async {
    tracker(const UpiSettings())(UpiEvent.lifecycle, 'created');
    await pumpEventQueue();
    expect(store.values, isEmpty);
    store.available = false;
    tracker(immediate)(UpiEvent.lifecycle, 'created');
    await pumpEventQueue();
    expect(client.bodies, isEmpty);
    store.available = true;
    tracker(immediate)(UpiEvent.lifecycle, 'created');
    await pumpEventQueue();
    expect(client.bodies, hasLength(1));
  });
}
