import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:razorpay_flutter_customui/src/upi/payments/payments.dart';
import 'package:razorpay_flutter_customui/src/upi/recovery/attempt.dart';
import 'package:razorpay_flutter_customui/src/upi/shared/bridge.dart';
import 'package:razorpay_flutter_customui/src/upi/shared/event.dart';
import 'package:razorpay_flutter_customui/src/upi/shared/identity.dart';
import 'package:razorpay_flutter_customui/src/upi/shared/settings.dart';

const _payment = Created('pay_123', 'upi://pay?pa=test%40upi&tr=123');
const _success = {'razorpay_payment_id': 'pay_123'};

class _Payments implements Payments {
  @override
  final String localPaymentId = newId();
  int creates = 0;
  int polls = 0;
  final cancellations = <String>[];
  final createResult = Completer<Created>();
  final pollResult = Completer<Map<String, dynamic>?>();

  @override
  Future<Created> create() {
    creates++;
    return createResult.future;
  }

  @override
  Future<Map<String, dynamic>?> status(String paymentId) {
    expect(paymentId, _payment.paymentId);
    polls++;
    return pollResult.future;
  }

  @override
  Future<void> cancel(String paymentId) async {
    cancellations.add(paymentId);
  }
}

class _Bridge extends UpiBridge {
  final saved = <String, String>{};
  int opens = 0;
  final launch = Completer<bool>();
  bool canSave = true;
  String? checking;

  @override
  Future<bool> show(String id, bool recovery,
          {bool displayLogo = true}) async =>
      true;
  @override
  Future<void> update(String id, String method) async {
    checking = method;
  }

  @override
  Future<bool> write(String key, String? value) async {
    if (!canSave) return false;
    if (value == null) {
      saved.remove(key);
    } else {
      saved[key] = value;
    }
    return true;
  }

  @override
  Future<bool> open(
    String id,
    String app,
    String url,
    bool checks, {
    Map<String, dynamic>? session,
  }) {
    opens++;
    expect(saved.values.single, contains(_payment.paymentId));
    expect(url, _payment.intentUrl);
    expect(checks, isTrue);
    return launch.future;
  }
}

void main() {
  late _Payments api;
  late _Bridge bridge;
  late Attempt attempt;
  late Future<Outcome> result;
  late List<String> events;
  void start({bool recovery = true, String platform = 'android'}) {
    api = _Payments();
    bridge = _Bridge();
    events = [];
    attempt = Attempt(
      id: api.localPaymentId,
      checkoutId: 'check123',
      orderId: 'order_123',
      platform: platform,
      app: 'gpay',
      settings: UpiSettings(enabled: true, recovery: recovery, appChecks: true),
      payments: api,
      bridge: bridge,
      pollInterval: Duration.zero,
      pollLimit: 3,
      track: (event, {paymentId, reason, pollCount, source}) {
        events.add('$event:$source:$reason:$pollCount');
      },
    );
    result = attempt.run();
  }

  Future<void> drain() => Future<void>.delayed(Duration.zero);
  void signal(String kind) => attempt.signal(attempt.id, kind);
  Future<void> handoff() async {
    api.createResult.complete(_payment);
    bridge.launch.complete(true);
    await drain();
  }

  for (final first in ['result', 'resumed']) {
    test(
      'Android $first then duplicate signals and recreation cause one poll',
      () async {
        start();
        attempt.run();
        await handoff();
        final state = jsonDecode(bridge.saved.values.single);
        expect(state['local_payment_id'], attempt.id);
        expect(state['checkout_id'], attempt.checkoutId);
        expect(state['order_id'], 'order_123');
        expect(state['recovery'], isTrue);
        expect(bridge.saved.values.single, isNot(contains('upi://')));
        signal('paused');
        signal('destroyed');
        signal('recreated');
        signal('recreated');
        signal(first);
        signal('result');
        signal('resumed');
        api.pollResult.complete(_success);
        expect((await result).success, _success);
        signal('cancel');
        await drain();
        expect(api.creates, 1);
        expect(bridge.opens, 1);
        expect(bridge.checking, 'checking');
        expect(api.polls, 1);
        expect(api.cancellations, isEmpty);
        expect(bridge.saved, isEmpty);
        expect(
          events.where(
            (event) => event.startsWith('${UpiEvent.pollingOutcome}'),
          ),
          hasLength(1),
        );
      },
    );
  }

  test(
    'Android recovery off waits for result; Back is not confirmation',
    () async {
      start(recovery: false);
      await handoff();
      signal('paused');
      signal('resumed');
      signal('back');
      await drain();
      expect(api.polls, 0);
      signal('result');
      api.pollResult.complete(_success);
      expect((await result).success, _success);
      expect(api.cancellations, isEmpty);
    },
  );

  test(
    'iOS activation is buffered until acceptance even with recovery off',
    () async {
      start(platform: 'ios', recovery: false);
      api.createResult.complete(_payment);
      await drain();
      signal('active');
      signal('active');
      await drain();
      expect(api.polls, 0);
      bridge.launch.complete(true);
      api.pollResult.complete(_success);
      expect((await result).success, _success);
      expect(api.polls, 1);
    },
  );

  test('rejected launch discards buffered return', () async {
    start();
    api.createResult.complete(_payment);
    await drain();
    signal('result');
    bridge.launch.complete(false);
    expect((await result).failure, isNotNull);
    expect(api.polls, 0);
    expect(api.cancellations, isEmpty);
  });

  test(
    'confirmed cancel before create closes once, cancels late ID without launching',
    () async {
      start();
      await drain();
      signal('cancel');
      signal('cancel');
      expect((await result).cancelled, isTrue);
      expect(api.cancellations, isEmpty);
      api.createResult.complete(_payment);
      await drain();
      expect(api.cancellations, ['pay_123']);
      expect(bridge.opens, 0);
    },
  );

  test('cancel during polling wins over a later successful response', () async {
    start();
    await handoff();
    signal('result');
    await drain();
    expect(api.polls, 1);
    signal('cancel');
    api.pollResult.complete(_success);
    expect((await result).cancelled, isTrue);
    await drain();
    expect(api.cancellations, ['pay_123']);
    expect(api.polls, 1);
  });

  test(
    'pending exhausts the poll budget without cancellation or success',
    () async {
      start();
      await handoff();
      signal('result');
      api.pollResult.complete(null);
      expect((await result).failure!.message, contains('confirm payment'));
      expect(api.polls, 3);
      expect(api.cancellations, isEmpty);
    },
  );

  test(
    'storage failure leaves payment for reconciliation without launch',
    () async {
      start();
      bridge.canSave = false;
      api.createResult.complete(_payment);
      final outcome = await result;
      expect(outcome.failure, isNotNull);
      expect(outcome.paymentId, _payment.paymentId);
      expect(bridge.opens, 0);
      expect(api.creates, 1);
    },
  );

  test(
    'timeout has no fallback and a retry with the same checkout ignores old signals',
    () async {
      start();
      final previous = attempt;
      await drain();
      api.createResult.completeError(
        const PaymentFailure(2, 'Timeout', timedOut: true),
      );
      expect((await result).failure!.timedOut, isTrue);
      expect(api.creates, 1);
      expect(bridge.opens, 0);
      start();
      await handoff();
      expect(attempt.checkoutId, previous.checkoutId);
      expect(attempt.id, isNot(previous.id));
      attempt.signal(previous.id, 'result');
      attempt.signal(previous.id, 'cancel');
      await drain();
      expect(api.polls, 0);
      signal('result');
      api.pollResult.complete(_success);
      expect((await result).success, _success);
      expect(api.cancellations, isEmpty);
    },
  );

  test(
    'recreation during create waits for the new host before launch',
    () async {
      start();
      await drain();
      signal('destroyed');
      api.createResult.complete(_payment);
      await drain();
      expect(bridge.opens, 0);
      signal('recreated');
      bridge.launch.complete(true);
      await drain();
      expect(bridge.opens, 1);
      signal('result');
      api.pollResult.complete(_success);
      expect((await result).success, _success);
      expect(api.creates, 1);
    },
  );
}
