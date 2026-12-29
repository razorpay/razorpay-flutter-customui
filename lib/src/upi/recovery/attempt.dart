import 'dart:async';
import 'dart:convert';

import '../payments/payments.dart';
import '../shared/bridge.dart';
import '../shared/event.dart';
import '../shared/settings.dart';

class Outcome {
  final Map<String, dynamic>? success;
  final PaymentFailure? failure;
  final bool cancelled;
  final String? paymentId;

  const Outcome._({
    this.success,
    this.failure,
    this.cancelled = false,
    this.paymentId,
  });
}

/// One instance per accepted tap. The engine owns this instance across native
/// screen recreation. A new engine must never launch or submit from storage.
class Attempt {
  final String id;
  final String checkoutId;
  final String platform;
  final String app;
  final String? orderId;
  final UpiSettings settings;
  final Payments payments;
  final UpiBridge bridge;
  final Track track;
  final String merchantKey;
  final bool displayLogo;
  final Duration pollInterval;
  final int pollLimit;
  final Duration pollTimeout;

  Attempt({
    required this.id,
    required this.checkoutId,
    required this.platform,
    required this.app,
    required this.orderId,
    required this.settings,
    required this.payments,
    required this.bridge,
    required this.track,
    this.merchantKey = '',
    this.displayLogo = true,
    this.pollInterval = const Duration(milliseconds: 500),
    this.pollLimit = 20,
    this.pollTimeout = const Duration(seconds: 20),
  });

  final _done = Completer<Outcome>();
  final _returned = Completer<String?>();
  Completer<void>? _hostReady;
  bool _started = false;
  bool _launchRequested = false;
  bool _cancelSent = false;
  String? _paymentId;
  Future<bool>? _save;
  String get _storageKey => 'attempt.$id';

  Future<Outcome> run() {
    if (!_started) {
      _started = true;
      _start();
    }
    return _done.future;
  }

  /// Only a previously dispatched payment can enter here. No create or open.
  Future<Outcome> resumePolling(String paymentId) {
    if (_started) return _done.future;
    _started = _launchRequested = true;
    _paymentId = paymentId;
    _save = Future.value(true);
    _returned.complete('recreated');
    bridge.update(id, 'checking');
    _emit(UpiEvent.lifecycle, source: 'recreated');
    _emit(UpiEvent.returnSignal, source: 'recreated');
    _poll(paymentId, 'recreated').catchError((Object _) {
      if (!_done.isCompleted) {
        _fail(const PaymentFailure(100, 'Could not confirm payment status.'));
      }
    });
    return _done.future;
  }

  void signal(String attemptId, String kind) {
    if (!_started || _done.isCompleted || attemptId != id) return;
    if (kind == 'cancel') {
      _done.complete(Outcome._(cancelled: true, paymentId: _paymentId));
      if (!_returned.isCompleted) _returned.complete(null);
      _resumeLaunch();
      _emit(UpiEvent.confirmedCancel);
      _cancelIfCreated();
      _clear();
      return;
    }
    if (!_launchRequested && settings.recovery && platform == 'android') {
      if (kind == 'destroyed') _hostReady ??= Completer<void>();
      if (kind == 'recreated') _resumeLaunch();
    }
    if (const {
      'paused',
      'destroyed',
      'recreated',
      'back',
      'resumed',
      'active',
    }.contains(kind)) {
      _emit(UpiEvent.lifecycle, source: kind);
    }
    // The platform only emits resumed/active after a real app handoff.
    final valid = platform == 'android'
        ? kind == 'result' || (kind == 'resumed' && settings.recovery)
        : kind == 'active';
    if (!_launchRequested || !valid) return;
    final duplicate = _returned.isCompleted;
    _emit(
      UpiEvent.returnSignal,
      source: kind,
      reason: duplicate ? 'duplicate' : null,
    );
    if (!duplicate) _returned.complete(kind);
  }

  void _resumeLaunch() {
    _hostReady?.complete();
    _hostReady = null;
  }

  Future<void> _start() async {
    try {
      final shown =
          await bridge.show(id, settings.recovery, displayLogo: displayLogo);
      if (_done.isCompleted) return;
      if (!shown) {
        _fail(const PaymentFailure(100, 'Could not open checkout.'));
        return;
      }

      final Created payment;
      try {
        payment = await payments.create();
        _paymentId = payment.paymentId;
        _emit(UpiEvent.creationOutcome, reason: 'success');
      } catch (error) {
        final failure = error is PaymentFailure
            ? error
            : const PaymentFailure(100, 'Could not create payment.');
        _paymentId = failure.paymentId;
        _emit(
          UpiEvent.creationOutcome,
          reason: failure.timedOut ? 'timeout' : 'error',
        );
        if (_done.isCompleted) {
          _cancelIfCreated();
        } else {
          _fail(failure);
        }
        return;
      }
      // The customer may already have received cancellation while create was
      // in flight. Only the backend cancellation remains in that case.
      if (_done.isCompleted) {
        _cancelIfCreated();
        return;
      }

      _save = bridge.write(
        _storageKey,
        jsonEncode({
          'checkout_id': checkoutId,
          'local_payment_id': id,
          'order_id': orderId,
          'payment_id': payment.paymentId,
          'platform': platform,
          'app': app,
          'enabled': settings.enabled,
          'app_checks': settings.appChecks,
          'recovery': settings.recovery,
          'immediate': settings.immediate,
          'analytics': settings.analytics,
          'use_v2_table': settings.useV2Table,
        }),
      );
      final saved = await _save!;
      if (_done.isCompleted) return;
      if (!saved) {
        _emit(UpiEvent.lifecycle, reason: 'storage_error');
        _fail(
          const PaymentFailure(
            100,
            'Could not save payment. Check the order before retrying.',
          ),
        );

        return;
      }

      // If creation finished during host Activity recreation, wait for
      // reattachment before the first dispatch. Never repeat a dispatch.
      while (_hostReady != null) {
        await _hostReady!.future.timeout(const Duration(seconds: 3));
        if (_done.isCompleted) return;
      }
      _launchRequested = true;
      _emit(UpiEvent.launchRequest);
      bool opened;
      try {
        opened = await bridge.open(
          id,
          app,
          payment.intentUrl,
          settings.appChecks,
          session: platform == 'android' && settings.recovery
              ? {
                  'key_id': merchantKey,
                  'checkout_id': checkoutId,
                  'payment_id': payment.paymentId,
                  'order_id': orderId,
                  'analytics_key': settings.analyticsKey,
                  'identifier': settings.identifier,
                }
              : null,
        );
      } catch (_) {
        opened = false;
      }
      _emit(UpiEvent.launchOutcome, reason: opened ? 'success' : 'unavailable');
      if (_done.isCompleted) return;
      if (!opened) {
        _fail(const PaymentFailure(100, 'Could not open the UPI app.'));
        return;
      }

      // A fast app can return before open completes. Buffer its first signal
      // but never poll on a rejected launch or create a second polling loop.
      final source = await _returned.future;
      if (source == null || _done.isCompleted) return;
      bridge.update(id, 'checking');
      await _poll(payment.paymentId, source);
    } catch (_) {
      _fail(
        const PaymentFailure(
          100,
          'Checkout interrupted. Check the order before retrying.',
        ),
      );
    }
  }

  Future<void> _poll(String paymentId, String source) async {
    final clock = Stopwatch()..start();
    int count = 0;
    while (count < pollLimit && !_done.isCompleted) {
      if (count > 0) await Future<void>.delayed(pollInterval);
      final remaining = pollTimeout - clock.elapsed;
      if (_done.isCompleted) return;
      if (remaining <= Duration.zero) break;
      count++;
      try {
        final success = await payments.status(paymentId).timeout(remaining);
        if (_done.isCompleted) return;
        if (success == null) continue;
        _done.complete(Outcome._(success: success, paymentId: paymentId));
        _emit(
          UpiEvent.pollingOutcome,
          source: source,
          pollCount: count,
          reason: 'success',
        );
        _clear();
        return;
      } on TimeoutException {
        break;
      } on PaymentFailure catch (failure) {
        if (_done.isCompleted) return;
        _emit(
          UpiEvent.pollingOutcome,
          source: source,
          pollCount: count,
          reason: 'error',
        );
        _fail(failure);
        return;
      }
    }
    if (_done.isCompleted) return;
    _emit(
      UpiEvent.pollingOutcome,
      source: source,
      pollCount: count,
      reason: 'unconfirmed',
    );
    _fail(
      const PaymentFailure(
        100,
        'Could not confirm payment status. Check the order before retrying.',
      ),
    );
  }

  void _fail(PaymentFailure failure) {
    if (_done.isCompleted) return;
    _done.complete(Outcome._(failure: failure, paymentId: _paymentId));
    _clear();
  }

  void _cancelIfCreated() {
    final paymentId = _paymentId;
    if (paymentId == null || _cancelSent) return;
    _cancelSent = true;
    payments.cancel(paymentId).catchError((Object _) {
      // Best effort. The merchant must reconcile late authorization.
    });
  }

  Future<void> _clear() async {
    if (_save == null) return;
    try {
      await _save;
    } catch (_) {
      // A timed-out store may still have committed.
    }
    try {
      await bridge.write(_storageKey, null);
    } catch (_) {
      // Attempt-specific keys are never reused for retries.
    }
  }

  void _emit(UpiEvent event, {String? reason, String? source, int? pollCount}) {
    try {
      track(
        event,
        paymentId: _paymentId,
        reason: reason,
        source: source,
        pollCount: pollCount,
      );
    } catch (_) {
      // Telemetry must never change the outcome.
    }
  }
}
