import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:razorpay_flutter_customui/razorpay_flutter_customui.dart';

/// Apple Pay test screen (iOS only).
///
/// Flow: Init SDK -> check canMakePayment -> Pay with Apple Pay. The payment options are an
/// editable JSON box: Init SDK uses its `key`, and Pay sends the whole JSON to `submit` as is.
///
/// Key and merchant identifier can be passed at run time instead of typing them:
///   flutter run --dart-define=APPLE_PAY_KEY=rzp_live_xxx \
///     --dart-define=APPLE_PAY_MERCHANT_ID=merchant.com.yourcompany
///
/// iOS needs the razorpay-applepay-pod pod (see ios/Podfile), plus the Apple Pay capability with
/// that merchant identifier on the Runner target.
/// Apple Pay has no test mode: use a live key and a real device with a supported card in Wallet.
class ApplePayPage extends StatefulWidget {
  @override
  _ApplePayPageState createState() => _ApplePayPageState();
}

class _ApplePayPageState extends State<ApplePayPage> {
  final _razorpay = Razorpay();
  final _orderId = TextEditingController();
  final _options = TextEditingController(text: _defaultOptions());
  final _log = <String>[];

  /// `method: card` and `app.name: apple_pay` select Apple Pay. The order ID has its own field.
  static String _defaultOptions() => const JsonEncoder.withIndent('  ').convert({
        'key': const String.fromEnvironment('APPLE_PAY_KEY'),
        'amount': 100,
        'currency': 'INR',
        'email': 'test@example.com',
        'contact': '9999999999',
        'method': 'card',
        'app': {
          'name': 'apple_pay',
          'apple_pay': {'merchant_identifier': const String.fromEnvironment('APPLE_PAY_MERCHANT_ID')},
        },
      });

  @override
  void initState() {
    super.initState();
    _razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, (response) => _add('SUCCESS: $response'));
    _razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, (response) => _add('ERROR: $response'));
  }

  @override
  void dispose() {
    _razorpay.clear();
    _orderId.dispose();
    _options.dispose();
    super.dispose();
  }

  void _add(String line) {
    debugPrint('[ApplePayExample] $line');
    setState(() => _log.insert(0, line));
  }

  /// The JSON box as a map, or null (with the reason logged) when it is not a JSON object.
  Map<String, dynamic>? _parseOptions() {
    try {
      final decoded = jsonDecode(_options.text);
      if (decoded is Map<String, dynamic>) return decoded;
      _add('Invalid JSON: expected an object');
    } on FormatException catch (e) {
      _add('Invalid JSON: ${e.message}');
    }
    return null;
  }

  void _init() {
    final key = _parseOptions()?['key'];
    if (key is! String || key.isEmpty) {
      _add('Set "key" in the JSON first');
      return;
    }
    _razorpay.initilizeSDK(key);
    _add('initilizeSDK($key)');
  }

  Future<void> _canMakePayment() async {
    _add('applePay.canMakePayment = ${await _razorpay.applePay.canMakePayment()}');
  }

  void _pay() {
    final options = _parseOptions();
    if (options == null) return;
    // A fresh order is needed for every payment, so it has its own field instead of living in the JSON.
    final orderId = _orderId.text.trim();
    if (orderId.isNotEmpty) options['order_id'] = orderId;
    _add('submit: $options');
    _razorpay.submit(options);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Apple Pay')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: _orderId,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Order ID (order_..., overrides order_id in the JSON)',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _options,
              minLines: 12,
              maxLines: null,
              autocorrect: false,
              enableSuggestions: false,
              style: const TextStyle(fontFamily: 'Menlo', fontSize: 12),
              decoration: const InputDecoration(
                labelText: 'Payment options (JSON)',
                alignLabelWithHint: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              ElevatedButton(onPressed: _init, child: const Text('1. Init SDK')),
              ElevatedButton(onPressed: _canMakePayment, child: const Text('2. Can make payment?')),
              ElevatedButton(onPressed: _pay, child: const Text('3. Pay with Apple Pay')),
            ]),
            const Divider(height: 32),
            ..._log.map((line) => Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: SelectableText(line, style: const TextStyle(fontFamily: 'Menlo', fontSize: 12)),
                )),
          ],
        ),
      ),
    );
  }
}
