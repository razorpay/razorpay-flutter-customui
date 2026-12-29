import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'analytics/analytics.dart';
import 'config/config.dart';
import 'payments/payments.dart';
import 'recovery/attempt.dart';
import 'shared/bridge.dart';
import 'shared/event.dart';
import 'shared/identity.dart';
import 'shared/settings.dart';
import 'shared/stub_transport.dart'
    if (dart.library.io) 'shared/io_transport.dart';
import 'shared/transport.dart';

/// Internal only. The public plugin still accepts the merchant's original map.
class UpiRouter {
  final String key;
  final String platform;
  final Transport transport;
  final UpiBridge bridge;
  final String checkoutId = newId();
  late final _config = UpiConfig(key);
  late final _analytics = UpiAnalytics(transport, bridge, platform, key);

  UpiRouter(this.key, this.platform, this.transport, this.bridge);

  @visibleForTesting
  static UpiRouter Function(String, String)? testFactory;

  static UpiRouter? initialize(String key) {
    if (kIsWeb || key.isEmpty) return null;
    final platform = defaultTargetPlatform == TargetPlatform.android
        ? 'android'
        : defaultTargetPlatform == TargetPlatform.iOS
        ? 'ios'
        : null;
    if (platform == null) return null;
    final router = forPlatform(key, platform);
    router._replay();
    return router;
  }

  static UpiRouter forPlatform(String key, String platform) {
    final factory = kDebugMode ? testFactory : null;
    return factory?.call(key, platform) ??
        UpiRouter(key, platform, HttpTransport(), UpiBridge());
  }

  Future<void> _replay() async {
    try {
      await _analytics.replay(_config.parse(await bridge.settings()));
    } catch (_) {
      // Missing native storage must not prevent checkout.
    }
  }

  bool eligible(Map<String, dynamic> options) {
    final app = options['upi_app_package_name'];
    final order = options['order_id'];
    return options['key'] == key &&
        options['method'] == 'upi' &&
        options['_[flow]'] == 'intent' &&
        app is String &&
        app.trim().isNotEmpty &&
        (order == null || (order is String && order.isNotEmpty)) &&
        (options['currency'] ?? 'INR') == 'INR' &&
        !options.keys.any(
          const {
            'vpa',
            'recurring',
            'subscription_id',
            'mandate',
            'token',
            'provider',
            'upi_global',
            'global',
            'upi',
            'upi[flow]',
            '_[provider]',
            '_[upi_global]',
          }.contains,
        );
  }

  /// Return null only before accepting the payment. Never resubmit after
  /// starting an attempt, even if the native config changes mid-payment.
  Future<UpiResult?> submit(Map<String, dynamic> input) async {
    final UpiSettings settings;
    final app = input['upi_app_package_name'] as String;
    final Map<String, dynamic> context;
    final Map<String, dynamic> options;
    try {
      // Match MethodChannel's snapshot semantics for nested notes and options.
      options = jsonDecode(jsonEncode(input)) as Map<String, dynamic>;
      settings = _config.parse(await bridge.settings());
      if (!settings.enabled) return null;
      context = await bridge.context(app);
      if (context['app'] is! String || (context['app'] as String).isEmpty)
        return null;
    } catch (_) {
      return null;
    }

    return _run(newId(), checkoutId, app, options, context, settings);
  }

  Future<UpiResult?> restore(Map session) async {
    final id = session['local_payment_id'];
    final payment = session['payment_id'];
    if (platform != 'android' ||
        session['key_id'] != key ||
        id is! String ||
        !RegExp(r'^[a-zA-Z0-9]{14}$').hasMatch(id) ||
        payment is! String ||
        !RegExp(r'^pay_[a-zA-Z0-9]+$').hasMatch(payment))
      return null;
    final state = jsonDecode(await bridge.read('attempt.$id') ?? 'null');
    if (state is! Map ||
        state['platform'] != platform ||
        state['local_payment_id'] != id ||
        state['payment_id'] != payment ||
        state['checkout_id'] is! String ||
        state['checkout_id'] != session['checkout_id'] ||
        state['order_id'] != session['order_id'] ||
        state['enabled'] != true ||
        state['recovery'] != true ||
        state['app'] is! String)
      return null;
    final settings = UpiSettings(
      enabled: true,
      recovery: true,
      appChecks: state['app_checks'] == true,
      immediate: state['immediate'] == true,
      analytics: state['analytics'] == true,
      useV2Table: state['use_v2_table'] != false,
      analyticsKey: session['analytics_key'] ?? '',
      identifier: session['identifier'] ?? '',
    );
    _analytics.replay(settings);
    return _run(
      id,
      state['checkout_id'],
      state['app'],
      {'key': key, 'order_id': state['order_id']},
      const {},
      settings,
      paymentId: payment,
    );
  }

  Future<UpiResult> _run(
    String id,
    String checkoutId,
    String app,
    Map<String, dynamic> options,
    Map<String, dynamic> context,
    UpiSettings settings, {
    String? paymentId,
  }) async {
    final order = options['order_id'] as String?;
    final analytics = _analytics.tracker(
      settings: settings,
      checkoutId: checkoutId,
      localPaymentId: id,
      orderId: order,
      context: context,
    );
    void track(
      UpiEvent event, {
      String? paymentId,
      String? reason,
      int? pollCount,
      String? source,
    }) {
      try {
        analytics(
          event,
          paymentId: paymentId,
          reason: reason,
          pollCount: pollCount,
          source: source,
        );
      } catch (_) {
        // A telemetry failure must never suppress submit or a merchant callback.
      }
    }

    final attempt = Attempt(
      id: id,
      merchantKey: key,
      displayLogo: options['display_logo'] != false,
      checkoutId: checkoutId,
      platform: platform,
      app: app,
      orderId: order,
      settings: settings,
      bridge: bridge,
      track: track,
      payments: Payments(transport, platform, options, context, checkoutId, id),
    );
    if (paymentId == null) track(UpiEvent.submit);
    try {
      bridge.listen(attempt.signal);
      final outcome = await (paymentId == null
          ? attempt.run()
          : attempt.resumePolling(paymentId));
      return UpiResult(platform, outcome, track);
    } finally {
      bridge.listen(null);
      await bridge.update(id, 'dismiss');
    }
  }
}

/// Preserve the wire formats used by RazorpayDelegate on each platform.
class UpiResult {
  final String platform;
  final Outcome outcome;
  final Track track;

  UpiResult(this.platform, this.outcome, this.track);

  bool get success => outcome.success != null;

  void delivered() {
    track(
      UpiEvent.merchantCallback,
      paymentId: outcome.paymentId,
      reason: success
          ? 'success'
          : outcome.cancelled
          ? 'cancelled'
          : 'error',
    );
  }

  Map<String, dynamic> get payload {
    final data = outcome.success;
    if (data != null) {
      if (platform == 'ios') return data;
      return {
        'type': 0,
        'data': {
          for (final name in [
            'razorpay_payment_id',
            'razorpay_order_id',
            'razorpay_signature',
          ])
            if (data.containsKey(name)) name: data[name],
        },
      };
    }
    final failure = outcome.failure;
    final message = outcome.cancelled
        ? 'Payment cancelled by user'
        : failure?.message ?? 'Payment could not be confirmed.';
    if (platform == 'ios') {
      if (outcome.cancelled) return {'error': message};
      return {'code': 0, 'description': message, ...?failure?.error};
    }
    // These are the actual native Android callback codes in 1.6.0.
    return {
      'type': 1,
      'data': {
        'code': outcome.cancelled ? 0 : failure?.code ?? 100,
        'message': message,
      },
    };
  }
}
