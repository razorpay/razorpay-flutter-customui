import 'dart:async';
import 'dart:convert';

import '../shared/event.dart';
import '../shared/identity.dart';
import '../shared/settings.dart';
import '../shared/transport.dart';

/// A small, merchant-scoped outbox. Store operations are serialized across
/// checkout instances, but an HTTP upload never holds the storage queue.
class UpiAnalytics {
  UpiAnalytics(this._transport, this._store, this._platform, this._key);

  final Transport _transport;
  final Store _store;
  final String _platform;
  final String _key;
  String get _bucket => 'upi.events.v2.$_platform.$_key';

  static Future<void> _writes = Future.value();
  static final _uploading = <String>{};
  static const _maxRows = 64;
  static const _batchSize = 10;
  static const _events = {
    UpiEvent.submit: 'flutter.upi.submit',
    UpiEvent.creationOutcome: 'flutter.upi.creation_outcome',
    UpiEvent.launchRequest: 'flutter.upi.launch_request',
    UpiEvent.launchOutcome: 'flutter.upi.launch_outcome',
    UpiEvent.lifecycle: 'flutter.upi.lifecycle',
    UpiEvent.returnSignal: 'flutter.upi.return_signal',
    UpiEvent.pollingOutcome: 'flutter.upi.polling_outcome',
    UpiEvent.confirmedCancel: 'flutter.upi.confirmed_cancel',
    UpiEvent.merchantCallback: 'flutter.upi.merchant_callback',
  };
  static const _reasons = {
    'success',
    'timeout',
    'error',
    'unavailable',
    'unconfirmed',
    'duplicate',
    'storage_error',
    'cancelled',
  };
  static const _sources = {
    'paused',
    'destroyed',
    'recreated',
    'back',
    'resumed',
    'active',
    'result',
  };
  static final _id = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');
  static final _version = RegExp(r'^[0-9][.0-9]{0,30}$');
  static final _manufacturer = RegExp(r'^[a-zA-Z0-9 ._-]{1,40}$');
  static final _payment = RegExp(r'^pay_[a-zA-Z0-9]{1,60}$');
  static final _order = RegExp(r'^order_[a-zA-Z0-9]{1,60}$');

  bool _enabled(UpiSettings settings) =>
      settings.analytics &&
      settings.analyticsKey.isNotEmpty &&
      settings.identifier.isNotEmpty &&
      RegExp(r'^rzp_(test|live)_[a-zA-Z0-9_]+$').hasMatch(_key);

  Track tracker({
    required UpiSettings settings,
    required String checkoutId,
    required String localPaymentId,
    required String? orderId,
    required Map<String, dynamic> context,
  }) {
    final elapsed = Stopwatch()..start();
    String? created;
    return (event, {paymentId, reason, pollCount, source}) {
      if (!_enabled(settings)) return;
      if (paymentId != null && _payment.hasMatch(paymentId)) {
        created = paymentId;
      }
      final row = _sanitize({
        'event': _events[event],
        'event_id': newId(),
        'timestamp': DateTime.now().millisecondsSinceEpoch,
        'checkout_id': checkoutId,
        'local_payment_id': localPaymentId,
        'order_id': orderId,
        'payment_id': created,
        'reason': reason,
        'source': source,
        'poll_count': pollCount,
        'elapsed_ms': elapsed.elapsedMilliseconds,
        'os_version': context['os_version'],
        'device_manufacturer': context['device_manufacturer'],
        'build_id': pluginVersion,
      });
      if (row == null) return;
      _enqueue(
        settings,
        row,
        flush: event == UpiEvent.merchantCallback ||
            (event == UpiEvent.lifecycle && source == 'paused'),
      );
    };
  }

  // Rebuild the allow-listed record on replay too. Never accept arbitrary
  // properties, native payloads, free-form errors or raw app URLs.
  static Map<String, dynamic>? _sanitize(Map row) {
    bool matches(String name, RegExp pattern) =>
        row[name] is String && pattern.hasMatch(row[name]);
    if (!_events.containsValue(row['event']) ||
        !matches('event_id', _id) ||
        !matches('checkout_id', _id) ||
        !matches('local_payment_id', _id) ||
        !matches('build_id', _version) ||
        row['timestamp'] is! int) {
      return null;
    }
    return {
      for (final name in [
        'event',
        'event_id',
        'timestamp',
        'checkout_id',
        'local_payment_id',
        'build_id',
      ])
        name: row[name],
      if (matches('order_id', _order)) 'order_id': row['order_id'],
      if (matches('payment_id', _payment)) 'payment_id': row['payment_id'],
      if (matches('os_version', _version)) 'os_version': row['os_version'],
      if (matches('device_manufacturer', _manufacturer))
        'device_manufacturer': row['device_manufacturer'],
      if (_reasons.contains(row['reason'])) 'reason': row['reason'],
      if (_sources.contains(row['source'])) 'source': row['source'],
      for (final name in ['elapsed_ms', 'poll_count'])
        if (row[name] is int) name: row[name],
    };
  }

  Future<List<Map<String, dynamic>>> _read() async {
    final text = await _store.read(_bucket);
    if (text == null) return [];
    try {
      final decoded = jsonDecode(text);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map(_sanitize)
            .whereType<Map<String, dynamic>>()
            .toList();
      }
    } on FormatException {
      // Unreadable storage is never sent to Lumberjack.
    }
    return [];
  }

  Future<bool> _save(List<Map<String, dynamic>> rows) =>
      _store.write(_bucket, rows.isEmpty ? null : jsonEncode(rows));

  static Future<void> _serial(Future<void> Function() change) {
    return _writes = _writes.then((_) => change()).catchError((_) {
      // Storage failures must not break checkout or poison the next write.
    });
  }

  Future<void> replay(UpiSettings settings) async {
    if (_enabled(settings)) await _enqueue(settings, null, flush: true);
  }

  Future<void> _enqueue(
    UpiSettings settings,
    Map<String, dynamic>? row, {
    required bool flush,
  }) async {
    List<Map<String, dynamic>> batch = [];
    String uuid = '';
    await _serial(() async {
      final rows = await _read();
      if (row != null) {
        rows.add(row);
        if (rows.length > _maxRows) rows.removeRange(0, rows.length - _maxRows);
        if (!await _save(rows)) return;
      }
      final pending =
          rows.where((r) => !_uploading.contains(r['event_id'])).toList();
      if (pending.isEmpty) return;
      if (!flush && !settings.immediate && pending.length < _batchSize) return;
      // Generate a plugin-private installation identifier, never a hardware ID.
      final saved = await _store.read('$_bucket.uuid');
      if (saved != null && _id.hasMatch(saved)) {
        uuid = saved;
      } else {
        uuid = newId();
        await _store.write('$_bucket.uuid', uuid);
      }
      // A pause or terminal callback is also a chance to retry older failures.
      batch = !flush && settings.immediate && row != null ? [row] : pending;
      for (final r in batch) {
        _uploading.add(r['event_id']);
      }
    });
    if (batch.isEmpty) return;
    final ids = batch.map((r) => r['event_id']).toSet();
    try {
      final response = await _transport.send(
        'POST',
        Uri.https(
          'lumberjack.razorpay.com',
          '/v1/track',
          _platform == 'android' ? {'key_id': _key} : null,
        ),
        headers: {
          'x-identifier': settings.identifier,
          'Content-Type': 'application/json',
        },
        body: {
          'key': settings.analyticsKey,
          'mode': 'live',
          'context': {
            if (!settings.useV2Table && _platform == 'ios') ...{
              'merchant_key_id': _key,
              'merchant_key': _key,
            },
            'mode': _key.startsWith('rzp_test_') ? 'test' : 'live',
            'platform': 'mobile_sdk',
            'device': {'id': uuid},
            'sdk': {
              'type': 'custom',
              'framework': 'flutter',
              'version': pluginVersion,
              'platform': _platform,
            },
          },
          'events': [
            for (final row in batch) _event(row, uuid, settings.useV2Table),
          ],
        },
      );
      if (response.status >= 200 && response.status < 300) {
        await _serial(() async {
          final rows = await _read();
          rows.removeWhere((r) => ids.contains(r['event_id']));
          await _save(rows);
        });
      }
    } catch (_) {
      // Retain the original records for the next replay.
    } finally {
      _uploading.removeAll(ids);
    }
  }

  // Both destinations use /v1/track. Like the native SDKs, omit the V2
  // envelope for intermediate and keep correlation IDs in properties.
  Map<String, dynamic> _event(
    Map<String, dynamic> row,
    String uuid,
    bool useV2Table,
  ) =>
      {
        'event': row['event'],
        'timestamp': row['timestamp'],
        if (useV2Table) ...{
          'event_id': row['event_id'],
          'event_type': 'checkout-custom',
          'event_version': 'v2',
          'origin': 'customui_$_platform',
          'uuid': uuid,
          'checkout_id': row['checkout_id'],
          'build_id': row['build_id'],
          'platform': 2,
          'env': 1,
          'os_version': row['os_version'] ?? '',
          'device_manufacturer': row['device_manufacturer'] ?? '',
          'merchant_key': _key,
          'merchant_id': '',
          'method': 'upi',
          if (row.containsKey('order_id')) 'order_id': row['order_id'],
        },
        'properties': {
          if (!useV2Table) ...{
            'merchant_key': _key,
            'local_order_id': row['checkout_id'],
            if (_platform == 'ios') 'sdk_session_id': row['checkout_id'],
            'platform_version': row['build_id'],
            'os_version': row['os_version'] ?? '',
            'device_manufacturer': row['device_manufacturer'] ?? '',
          },
          'framework': 'flutter',
          'framework_version': row['build_id'],
          'library': 'custom',
          'method': 'upi',
          'platform': 'mobile_sdk',
          'os': _platform,
          for (final name in [
            'event_id',
            'checkout_id',
            'local_payment_id',
            'order_id',
            'payment_id',
            'reason',
            'source',
            'poll_count',
            'elapsed_ms',
          ])
            if (row.containsKey(name)) name: row[name],
        },
      };
}
