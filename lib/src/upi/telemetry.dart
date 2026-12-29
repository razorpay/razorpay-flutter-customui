import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'analytics/analytics.dart';
import 'shared/event.dart';
import 'shared/identity.dart';
import 'shared/settings.dart';
import 'shared/stub_transport.dart'
    if (dart.library.io) 'shared/io_transport.dart';
import 'shared/transport.dart';

class _Storage implements Store {
  @override
  Future<String?> read(String key) =>
      CheckoutTrace.channel.invokeMethod<String>(
          'read', {'key': key}).timeout(const Duration(seconds: 2));
  @override
  Future<bool> write(String key, String? value) async =>
      await CheckoutTrace.channel.invokeMethod<bool>('write',
          {'key': key, 'value': value}).timeout(const Duration(seconds: 2)) ==
      true;
}

/// An independent diagnostics channel. No payment operation waits on this queue.
class CheckoutTrace {
  static const channel = MethodChannel('razorpay_flutter_customui/telemetry');
  static const argument = '__rzp_flutter_trace';
  static final _storage = _Storage();
  static final _attempts = <String, CheckoutTrace>{};
  static Future<void> _pending = Future.value();
  static bool _installed = false;
  static final _merchantKey = RegExp(r'^rzp_(test|live)_[a-zA-Z0-9_]+$');
  static String? get _platform => kIsWeb
      ? null
      : defaultTargetPlatform == TargetPlatform.android
          ? 'android'
          : defaultTargetPlatform == TargetPlatform.iOS
              ? 'ios'
              : null;

  final String id;
  int _sequence = 0;
  int _offset = 0;
  static CheckoutTrace? _resynced;
  final String checkout;
  final String platform;
  final String key;
  final String? order;
  final String? selected;
  final Stopwatch clock = Stopwatch()..start();
  late final _analytics =
      UpiAnalytics(HttpTransport(), _storage, platform, key);
  String get _checkpoint => 'active.$platform.$key';
  Track? _track;
  bool _disabled = false;
  final _early = <void Function(Track)>[];
  String? _process;
  String? _payment;
  bool _invoked = false;
  bool _finished = false;

  CheckoutTrace._(
      this.checkout, this.platform, this.key, this.order, this.selected,
      {String? attempt})
      : id = attempt ?? newId();

  static void _queue(Future<void> Function() action) {
    _pending = _pending.then((_) => action()).catchError((_) {
      // A channel, analytics or disk failure is never a checkout failure.
    });
  }

  static void initialize(String key) {
    final os = _platform;
    if (os == null || !_merchantKey.hasMatch(key)) return;
    listen(key);
    _queue(() async {
      await CheckoutTrace._(newId(), os, key, null, null)._prepare();
    });
  }

  static CheckoutTrace? begin(String checkout, Map options) {
    final os = _platform;
    if (os == null ||
        options['method'] != 'upi' ||
        options['_[flow]'] != 'intent' ||
        options['key'] is! String ||
        !_merchantKey.hasMatch(options['key'])) return null;
    listen(options['key']);
    final trace = CheckoutTrace._(
        checkout,
        os,
        options['key'],
        options['order_id'] is String ? options['order_id'] : null,
        options['upi_app_package_name'] is String
            ? options['upi_app_package_name']
            : null);
    _register(trace);
    return trace;
  }

  static void _register(CheckoutTrace trace) {
    _attempts[trace.id] = trace;
    if (_attempts.length > 8) _attempts.remove(_attempts.keys.first);
    _queue(trace._prepare);
  }

  // Install before the existing resync call, even when the host registers
  // listeners before initializing the SDK. Never wait for a telemetry reply.
  static void listen([String? key]) {
    final os = _platform;
    if (os == null || (_installed && key == null)) return;
    try {
      if (!_installed) {
        channel.setMethodCallHandler(_receive);
        _installed = true;
      }
      if (os == 'android') {
        channel.invokeMethod<void>('listen', {'key': key}).catchError((_) {});
      }
    } catch (_) {
      // Diagnostics must not affect registration or submit.
    }
  }

  static CheckoutTrace? takeResynced() {
    final trace = _resynced;
    _resynced = null;
    return trace;
  }

  static Future<void> _receive(MethodCall call) async {
    final args = call.arguments;
    if (call.method != 'event' || args is! Map || args['stage'] is! String)
      return;
    final id = args['id'];
    final name = args['event'];
    if (!eventNames.containsValue(name)) return;
    var trace = _attempts[id];
    if (trace == null) {
      // An Android checkout can outlive its original Flutter engine.
      final merchant = args['merchant'];
      final checkout = args['checkout'];
      final validId = RegExp(r'^[a-zA-Z0-9]{14}$');
      if (_platform != 'android' ||
          merchant is! String ||
          !_merchantKey.hasMatch(merchant) ||
          id is! String ||
          !validId.hasMatch(id) ||
          checkout is! String ||
          !validId.hasMatch(checkout) ||
          args['sequence'] is! int ||
          args['eventId'] is! String) return;
      trace = CheckoutTrace._(
          checkout, 'android', merchant, args['order'], args['app'],
          attempt: id);
      _register(trace);
    }
    if (args['sequence'] is int && args['sequence'] <= trace._sequence) return;
    final event = eventNames.entries.firstWhere((e) => e.value == name).key;
    if (event == UpiEvent.callback &&
        args['stage'] == 'callback_resynced' &&
        args['replay'] != true) _resynced = trace;
    trace.record(event, args['stage'], args);
  }

  Future<void> _prepare() async {
    if (_track != null || _disabled) return;
    final meta = await channel
        .invokeMapMethod<String, dynamic>('settings')
        .timeout(const Duration(seconds: 1));
    if (meta == null) return;
    final settings = UpiSettings.fromNative(meta);
    if (!settings.analytics) {
      _disabled = meta['isLumberjackEnabled'] == false;
      if (_disabled) _early.clear();
      return;
    }
    _process = meta['process'];
    _track = _analytics.tracker(
        settings: settings,
        checkoutId: checkout,
        localPaymentId: id,
        orderId: order,
        context: {...meta, 'selected_app': selected});
    _analytics.replay(settings);
    try {
      await _reportInterrupted(settings, meta);
    } catch (_) {
      // A corrupt checkpoint shouldn't suppress the current attempt.
    }
  }

  Future<void> _reportInterrupted(
      UpiSettings settings, Map<String, dynamic> meta) async {
    final previous = await _storage.read(_checkpoint);
    if (previous == null || _process == null) return;
    final last = jsonDecode(previous);
    if (last is! Map ||
        last['process'] == _process ||
        last['at'] is! int ||
        last['checkout'] is! String ||
        last['attempt'] is! String) return;
    final interrupted = _analytics.tracker(
        settings: settings,
        checkoutId: last['checkout'],
        localPaymentId: last['attempt'],
        orderId: last['order'],
        context: {...meta, 'selected_app': last['app']});
    interrupted(UpiEvent.interrupted, 'previous_attempt',
        eventSequence: last['sequence'] is int ? last['sequence'] + 1 : null,
        paymentId: last['payment'],
        fields: {
          'last_stage': last['stage'],
          'process_changed': true,
          'time_since_last_event_ms':
              DateTime.now().millisecondsSinceEpoch - last['at']
        });
    if (platform == 'android') {
      await channel.invokeMethod<void>(
          'clearInterrupted', {'key': _checkpoint, 'value': previous});
    } else {
      await _storage.write(_checkpoint, null);
    }
  }

  void record(UpiEvent event, String stage, [Map fields = const {}]) {
    final at = fields['at'] as int? ?? DateTime.now().millisecondsSinceEpoch;
    final elapsed =
        fields['elapsed'] as int? ?? clock.elapsedMilliseconds + _offset;
    _offset = elapsed - clock.elapsedMilliseconds;
    final sequence = _sequence = fields['sequence'] as int? ?? _sequence + 1;
    _queue(() async {
      if (_disabled) return;
      final payment = fields['payment_id'];
      if (payment is String &&
          RegExp(r'^pay_[a-zA-Z0-9]{1,60}$').hasMatch(payment)) {
        _payment = payment;
      }
      // A fresh install can populate Butler after the first lifecycle signal.
      // Buffer only sanitized metadata in memory until the cache is available.
      final snapshot = _payment;
      final values = UpiAnalytics.diagnostics(fields);
      if (_early.length == 16) _early.removeAt(0);
      _early.add((track) => track(event, stage,
          paymentId: snapshot,
          fields: values,
          at: at,
          elapsedMs: elapsed,
          eventId: fields['eventId'],
          eventSequence: sequence));
      if (_track == null) await _prepare();
      final track = _track;
      if (track == null) return;
      for (final send in _early) {
        send(track);
      }
      _early.clear();
      if (platform == 'android' ||
          _process == null ||
          event == UpiEvent.callback) return;
      final safe =
          UpiAnalytics.diagnostics({'selected_app': selected, 'stage': stage});
      await _storage.write(
          _checkpoint,
          jsonEncode({
            'checkout': checkout,
            'attempt': id,
            'process': _process,
            'at': at,
            'sequence': sequence,
            'stage': safe['stage'],
            'app': safe['selected_app'],
            'payment': _payment,
            if (order != null &&
                RegExp(r'^order_[a-zA-Z0-9]{1,60}$').hasMatch(order!))
              'order': order,
          }));
    });
  }

  void callback(String stage, [Map fields = const {}]) =>
      record(UpiEvent.callback, stage, fields);

  void invoked() {
    if (!_invoked) callback('merchant_callback');
    _invoked = true;
  }

  void finish({bool ignored = false}) {
    if (_finished) return;
    _finished = true;
    _attempts.remove(id);
    if (ignored || platform == 'android') return;
    _queue(() async {
      final raw = await _storage.read(_checkpoint);
      if (raw != null && jsonDecode(raw)['attempt'] == id)
        await _storage.write(_checkpoint, null);
    });
  }
}
