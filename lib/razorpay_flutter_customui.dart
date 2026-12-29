import 'dart:async';
import 'package:eventify/eventify.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'amazon_pay.dart';
import 'src/upi/router.dart';
import 'src/upi/recovery/android_recovery.dart';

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

  // One private return channel per engine, even if the merchant creates
  // multiple Razorpay objects. Release before calling a merchant listener.
  static bool _upiInProgress = false;
  static int _nativeSubmissions = 0;
  UpiRouter? _upi;
  UpiResult? _pendingUpi;
  final _listeners = <String>{};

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


  initilizeSDK(String key) {
    _channel.invokeMethod('initilizeSDK', key);
    _pendingUpi = null;
    _upi = UpiRouter.initialize(key);
    if (_upi?.platform == 'android') {
      AndroidRecovery.connect().then((_) => _deliverUpi());
    }
  }

  submit(Map<String, dynamic> options) async {
    if (_upiInProgress || AndroidRecovery.busy) return;
    AndroidRecovery.discard();
    _pendingUpi = null;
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

    final router = _upi;
    if (router != null && router.eligible(options)) {
      if (_nativeSubmissions != 0) return;
      _upiInProgress = true;
      final UpiResult? result;
      try {
        result = await router.submit(options);
      } finally {
        _upiInProgress = false;
      }
      if (result != null) {
        if (_upi?.key != router.key) return;
        _pendingUpi = result;
        _deliverUpi();
        return;
      }
    }
    await _submitNative('submit', options);
  }

  Future<void> _submitNative(String method, Map<String, dynamic> options) async {
    _nativeSubmissions++;
    final dynamic response;
    try {
      response = await _channel.invokeMethod(method, options);
    } finally {
      _nativeSubmissions--;
    }
    // Android ignores a duplicate submit while the first checkout is open.
    if (response != null) _handleResult(response);
  }

  void _deliverUpi() {
    final router = _upi;
    final pending = _pendingUpi ??
        (router == null
            ? null
            : AndroidRecovery.take(
                router.key,
                _listeners.contains(EVENT_PAYMENT_SUCCESS),
                _listeners.contains(EVENT_PAYMENT_ERROR),
              ));
    if (pending == null) return;
    final name = pending.success ? EVENT_PAYMENT_SUCCESS : EVENT_PAYMENT_ERROR;
    if (!_listeners.contains(name)) return;
    _pendingUpi = null;
    pending.delivered();
    _handleResult(pending.payload);
  }

  payWithCred(Map<String, dynamic> options) async {
    if (_upiInProgress || AndroidRecovery.busy) return;
    AndroidRecovery.discard();
    _pendingUpi = null;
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

    await _submitNative('payWithCred', options);
  }

  /// Handles checkout response from platform
  _handleResult(Map<dynamic, dynamic> response) {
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

    _eventEmitter.emit(eventName, null, payload);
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
      handler(event.eventData);
    };
    _eventEmitter.on(event, null, cb);
    _listeners.add(event);
    if (_pendingUpi != null) {
      _deliverUpi();
    } else if (_upi?.platform == 'android') {
      // Recovered callbacks can register during the new page's initState.
      scheduleMicrotask(_deliverUpi);
    }
    // Only Android retains legacy results for resync. iOS has no channel
    // handler for this request and delivers its flat callback directly.
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      _resync();
    }
  }

  /// Retrieves lost responses from platform
  void _resync() async {
    var response = await _channel.invokeMethod('resync');
    if (response != null) {
      _handleResult(response);
    }
  }

  void clear() {
    _pendingUpi = null;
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
