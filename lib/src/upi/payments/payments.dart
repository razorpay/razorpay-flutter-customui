import 'dart:async';
import 'dart:convert';

import '../shared/transport.dart';

class Created {
  final String paymentId;
  final String intentUrl;

  const Created(this.paymentId, this.intentUrl);
}

class PaymentFailure implements Exception {
  // Android codes follow RazorpayDelegate.translateRzpPaymentError.
  final int code;
  final String message;
  final Map<String, dynamic>? error;
  final String? paymentId;

  final bool timedOut;

  const PaymentFailure(
    this.code,
    this.message, {
    this.error,
    this.paymentId,
    this.timedOut = false,
  });
}

/// Per-attempt requests. Only the owner of the attempt can start another poll
/// or decide to cancel. Create is never retried, even on a transport timeout.
class Payments {
  static const _host = 'api.razorpay.com';
  static final _idPattern = RegExp(r'^pay_[a-zA-Z0-9]+$');
  static const _clientFields = {
    'key',
    'upi_app_package_name',
    'display_logo',
    'preferred_apps_order',
    'other_apps_order',
    'FRAMEWORK',
    'LIBRARY',
    'ep',
    '_',
    'checkout_id',
    'local_payment_id',
    'payment_id',
  };

  final Transport _transport;
  final String _platform;
  final Map<String, dynamic> _options;
  final Map<String, dynamic> _context;
  final String _checkoutId;

  // This is a client correlation ID, not an API field.
  final String localPaymentId;

  Payments(
    this._transport,
    this._platform,
    this._options,
    this._context,
    this._checkoutId,
    this.localPaymentId,
  );

  bool get _ios => _platform == 'ios';
  String get _key => _options['key'] as String;

  Map<String, dynamic> _payload() {
    // Translate the native form's _[field] keys to one JSON object. Never
    // forward the UI selection, stale IDs or arbitrary device context.
    final app = _context['app'];
    if (app is! String || app.trim().isEmpty) {
      throw const PaymentFailure(3, 'Missing UPI app.');
    }
    return {
      for (final entry in _options.entries)
        if (!_clientFields.contains(entry.key) && !entry.key.startsWith('_['))
          entry.key: entry.value,
      'key_id': _key,
      'method': 'upi',
      'currency': _options['currency'] ?? 'INR',
      '_': {
        'checkout_id': _checkoutId,
        if (_ios) 'id': _checkoutId,
        'flow': 'intent',
        'app': app,
        'os': _platform,
        'platform': 'mobile_sdk',
        'library': 'custom',
        'library_version': pluginVersion,
        for (final name in [
          'package_name',
          'locale',
          'data_network_type',
          'cellular_network_type',
          if (_ios) 'app_name',
          if (_ios) 'location',
        ])
          if (_context[name] != null) name: _context[name],
      },
    };
  }

  Future<Created> create() async {
    final uri = Uri.https(
      _host,
      '/v1/payments/create/ajax',
      _ios ? {'key_id': _key} : null,
    );
    final body = _payload();
    final Reply reply;
    try {
      reply = await _transport.send(
        'POST',
        uri,
        headers: const {'Content-Type': 'application/json'},
        body: body,
      );
    } on TimeoutException {
      throw const PaymentFailure(
        2,
        'Payment creation timed out.',
        timedOut: true,
      );
    } on FormatException {
      throw const PaymentFailure(100, 'Invalid payment response.');
    } on Exception {
      throw const PaymentFailure(2, 'Could not create payment.');
    }

    _checkReply(reply);
    final id = reply.body['payment_id'];
    if (id is! String || !_idPattern.hasMatch(id)) {
      throw const PaymentFailure(100, 'Missing or invalid payment ID.');
    }
    final data = reply.body['data'];
    final url =
        reply.body['intent_url'] ?? (data is Map ? data['intent_url'] : null);
    if (url is! String || url.trim().isEmpty) {
      throw PaymentFailure(100, 'Missing UPI payment link.', paymentId: id);
    }
    // The plugin validates the link against the selected app before launch.
    return Created(id, url);
  }

  Uri _uri(String id, String action, Map<String, String> query) {
    if (!_idPattern.hasMatch(id)) {
      throw const PaymentFailure(100, 'Invalid payment ID.');
    }
    return Uri.https(_host, '/v1/payments/$id/$action', query);
  }

  /// Null means no terminal result yet. Never use the external app's result
  /// or an unverified HTTP status as evidence of payment.
  Future<Map<String, dynamic>?> status(String paymentId) async {
    final account = _options['account_id'];
    final uri = _uri(paymentId, 'status', {
      'key_id': _key,
      if (_ios) 'platform': 'ios_sdk',
      if (_ios && _key.startsWith('rzp_live_partner') && account is String)
        'account_id': account,
    });
    final Reply reply;
    try {
      reply = await _transport.send('GET', uri);
    } on Exception {
      return null;
    }
    if (reply.status == 408 || reply.status == 429 || reply.status >= 500) {
      return null;
    }

    _checkReply(reply);
    final result = reply.body;
    final state = result['status'];
    if (state == 'created' || state == 'pending' || result.isEmpty) return null;
    if (state != null &&
        !const {'authorized', 'captured', 'success'}.contains(state)) {
      throw const PaymentFailure(100, 'Payment did not succeed.');
    }
    final order = _options['order_id'];
    if (result['razorpay_payment_id'] != paymentId ||
        (order != null &&
            result['razorpay_order_id'] != null &&
            result['razorpay_order_id'] != order)) {
      throw const PaymentFailure(100, 'Could not verify payment status.');
    }
    return result;
  }

  Future<void> cancel(String paymentId) async {
    final uri = _uri(paymentId, 'cancel', {'platform': '${_platform}_sdk'});
    final reply = await _transport.send(
      'GET',
      uri,
      headers: {
        if (!_ios)
          'Authorization': 'Basic ${base64Encode(utf8.encode('$_key:'))}',
      },
    );
    _checkReply(reply);
  }

  void _checkReply(Reply reply) {
    final error = reply.body['error'];
    if (error == null && reply.status >= 200 && reply.status < 300) return;
    final description = error is Map ? error['description'] : null;
    throw PaymentFailure(
      100,
      description is String && description.isNotEmpty
          ? description
          : 'Payment request failed.',
      error: error == null ? null : {'error': error},
    );
  }
}
