import 'dart:async';
import 'package:eventify/eventify.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'amazon_pay.dart';
import 'src/upi/shared/identity.dart';
import 'src/upi/telemetry.dart';

class Razorpay {
  // Response codes from platform
  static const _CODE_PAYMENT_SUCCESS = 0;
  static const _CODE_PAYMENT_ERROR = 1;

  // Event names
  static const EVENT_PAYMENT_SUCCESS = 'payment.success';
  static const EVENT_PAYMENT_ERROR = 'payment.error';

  // Payment error codes
  static const NETWORK_ERROR = 0;
  static const INVALID_OPTIONS = 1;
  static const PAYMENT_CANCELLED = 2;
  static const TLS_ERROR = 3;
  static const INCOMPATIBLE_PLUGIN = 4;
  static const UNKNOWN_ERROR = 100;

  static const MethodChannel _channel =
      const MethodChannel('razorpay_flutter_customui');

  // EventEmitter instance used for communication
  late EventEmitter _eventEmitter;
  late AmazonPay amazonPay;

  /// Tracks event registrations that should receive the inner `data` map
  /// (unwrapped from the native `{type, data}` envelope) instead of the
  /// raw envelope. This lets merchants share a single handler between
  /// razorpay_flutter_customui and razorpay_flutter (with `rawMap: true`).
  /// Default (`.on()` without `unwrapData: true`) is unchanged from prior
  /// behavior to avoid breaking existing integrations.
  final Set<String> _unwrappedDataEvents = <String>{};

  Razorpay() {
    _eventEmitter = new EventEmitter();
    amazonPay = AmazonPay(_channel, _eventEmitter);
  }

  Future<Map<dynamic, dynamic>> getPaymentMethods() async {
    final Map<dynamic, dynamic> paymentMethodsObj =
        await _channel.invokeMethod('getPaymentMethods');
    return paymentMethodsObj;
  }

  Future<Map<dynamic, dynamic>> getRecommendedInstruments(
      [Map<String, dynamic>? options]) async {
    final Map<dynamic, dynamic> recommendedInstruments =
        await _channel.invokeMethod('getRecommendedInstruments', options ?? {});
    return recommendedInstruments;
  }

  Future<dynamic> getAppsWhichSupportUpi() async {
    final paymentMethodsObj =
        await _channel.invokeMethod('getAppsWhichSupportUpi');
    return paymentMethodsObj;
  }

  Future<String> getCardsNetwork(String cardNumber) async {
    final String cardNetwork =
        await _channel.invokeMethod('getCardNetwork', cardNumber);
    return cardNetwork;
  }

  Future<bool> isCredAppAvailable() async {
    final bool isCredAppPresent =
        await _channel.invokeMethod('isCredAppAvailable');
    return isCredAppPresent;
  }

  Future<String> getWalletLogoUrl(String walletName) async {
    final walletLogoUrl =
        await _channel.invokeMethod('getWalletLogoUrl', walletName);
    return walletLogoUrl;
  }

  Future<String> getBankLogoUrl(String bankName) async {
    final bankLogoUrl =
        await _channel.invokeMethod('getBankLogoUrl', bankName);
    return bankLogoUrl;
  }

  Future<dynamic> getSubscriptionAmount(String subscriptionId) async {
    final dynamic subscriptionAmount =
        await _channel.invokeMethod('getSubscriptionAmount', subscriptionId);
    return subscriptionAmount;
  }

  Future<dynamic> getCardNetworkLength(String network) async {
    final dynamic cardNetworkLength =
        await _channel.invokeMethod('getCardNetworkLength', network);
    return cardNetworkLength;
  }

  Future<bool> isValidCardNumber(String network) async {
    final dynamic isValidCard =
        await _channel.invokeMethod('isValidCardNumber', network);
    return isValidCard;
  }

  Future<Map<dynamic, dynamic>> isValidVpa(String vpa) async {
    final dynamic isValidVpa = await _channel.invokeMethod('isValidVpa', vpa);
    return isValidVpa;
  }


  String? _checkoutId;
  final _listeners = <String>{};

  initilizeSDK(String key) {
    _checkoutId = null;
    CheckoutTrace.initialize(key);
    _channel.invokeMethod('initilizeSDK', key);
  }

  submit(Map<String, dynamic> options) async {
    Map<String, dynamic> validationResult = _validateOptions(options);

    if (!validationResult['success']) {
      // No payment Activity will consume the request. Clear it before a
      // merchant can retry from the error callback.
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        try {
          await _channel
              .invokeMethod<void>('disarmOtpAssist')
              .timeout(const Duration(seconds: 1));
        } on TimeoutException {
          // The merchant must still get the validation error.
        } on MissingPluginException {
          // Older native implementations don't expose this method.
        } on PlatformException {
          // Cleanup must not replace the validation error.
        }
      }
      _handleResult({
        'type': _CODE_PAYMENT_ERROR,
        'data': {
          'code': INVALID_OPTIONS,
          'message': validationResult['message']
        }
      });
      return;
    }

    CheckoutTrace? trace;
    try {
      if (options['method'] == 'upi' && options['_[flow]'] == 'intent') {
        trace = CheckoutTrace.begin(_checkoutId ??= newId(), options);
      }
    } catch (_) {
      // Diagnostics must not prevent native submission.
    }
    try {
      final response = await _channel.invokeMethod('submit', trace == null
          ? options
          : {
              ...options,
              CheckoutTrace.argument: trace.id,
              if (trace.platform == 'android') '__rzp_flutter_checkout': trace.checkout,
            });
      // Android ignores a duplicate submit while the first checkout is open.
      if (response == null) {
        trace?.finish(ignored: true);
        return;
      }
      _handleResult(response, trace);
    } on PlatformException {
      trace?.callback('channel_error');
      rethrow;
    } finally {
      trace?.finish();
    }
  }

  payWithCred(Map<String, dynamic> options) async {
    Map<String, dynamic> validationResult = _validateOptions(options);

    if (!validationResult['success']) {
      _handleResult({
        'type': _CODE_PAYMENT_ERROR,
        'data': {
          'code': INVALID_OPTIONS,
          'message': validationResult['message']
        }
      });
      return;
    }

    var response = await _channel.invokeMethod('payWithCred', options);
    _handleResult(response);
  }

  /// Handles checkout response from platform
  _handleResult(Map<dynamic, dynamic> response, [CheckoutTrace? trace]) {
    String eventName;

    dynamic payload;

    if (response['razorpay_payment_id'] != null ||
        response['type'] == _CODE_PAYMENT_SUCCESS) {
      eventName = EVENT_PAYMENT_SUCCESS;
    } else {
      eventName = EVENT_PAYMENT_ERROR;
    }

    if (_unwrappedDataEvents.contains(eventName)) {
      final data = response['data'];
      payload = data is Map<dynamic, dynamic> ? data : <dynamic, dynamic>{};
    } else {
      payload = response;
    }

    if (trace != null) {
      final data = response['data'];
      trace.callback('dart_response_received', {
        'outcome': eventName == EVENT_PAYMENT_SUCCESS ? 'success' : 'error',
        'payment_id': data is Map ? data['razorpay_payment_id'] : response['razorpay_payment_id'],
      });
      if (!_listeners.contains(eventName)) trace.callback('listener_missing');
    }
    _eventEmitter.emit(eventName, trace, payload);
  }

  /// Registers event listeners for payment events.
  ///
  /// By default the handler receives the raw native `{type, data}` envelope
  /// (unchanged from prior behavior). Set [unwrapData] to `true` to receive
  /// just the inner `data` map instead — e.g. `{razorpay_payment_id: ...}`
  /// directly, matching the shape `razorpay_flutter` emits when registered
  /// with `rawMap: true`. Useful when sharing a single handler between
  /// `razorpay_flutter_customui` and `razorpay_flutter`.
  void on(String event, Function handler, {bool unwrapData = false}) {
    if (unwrapData) {
      _unwrappedDataEvents.add(event);
    } else {
      _unwrappedDataEvents.remove(event);
    }

    EventCallback cb = (event, cont) {
      final trace = event.sender;
      if (trace is CheckoutTrace) trace.invoked();
      try {
        handler(event.eventData);
      } catch (_) {
        if (trace is CheckoutTrace) trace.callback('callback_exception');
        rethrow;
      }
    };
    _listeners.add(event);
    _eventEmitter.on(event, null, cb);
    _resync();
  }

  /// Retrieves lost responses from platform
  void _resync() async {
    CheckoutTrace.listen();
    var response = await _channel.invokeMethod('resync');
    if (response != null) {
      final trace = CheckoutTrace.takeResynced();
      try {
        _handleResult(response, trace);
      } finally {
        trace?.finish();
      }
    }
  }

  void clear() {
    _listeners.clear();
    _unwrappedDataEvents.clear();
    _eventEmitter.clear();
  }

  /// Validate payment options
  static Map<String, dynamic> _validateOptions(Map<String, dynamic> options) {
    var key = options['key'];
    if (key == null) {
      return {
        'success': false,
        'message': 'Key is required. Please check if key is present in options.'
      };
    }
    return {'success': true};
  }
}

class PaymentSuccessResponse {
  String paymentId;
  String orderId;
  String signature;

  PaymentSuccessResponse(this.paymentId, this.orderId, this.signature);

  static PaymentSuccessResponse fromMap(Map<dynamic, dynamic> map) {
    String paymentId = map["razorpay_payment_id"];
    String signature = map["razorpay_signature"];
    String orderId = map["razorpay_order_id"];

    return new PaymentSuccessResponse(paymentId, orderId, signature);
  }
}

class PaymentFailureResponse {
  int code;
  String message;

  PaymentFailureResponse(this.code, this.message);

  static PaymentFailureResponse fromMap(Map<dynamic, dynamic> map) {
    var code = map["http_status_code"] as int;
    var message = map["metadata.reason"] as String;
    return new PaymentFailureResponse(code, message);
  }
}
