import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';

/// Apple Pay support (iOS only).
///
/// Opt in by adding `pod 'razorpay-applepay-pod'` to your app's `ios/Podfile`.
///
/// Usage:
///   final razorpay = Razorpay();
///   razorpay.initilizeSDK('rzp_live_xxx');
///
///   // 1. Show the Apple Pay button only when this returns true
///   bool canPay = await razorpay.applePay.canMakePayment();
///
///   // 2. Pay — uses existing razorpay.submit(), nothing new needed
///   razorpay.submit({
///     'key': 'rzp_live_xxx',
///     'method': 'card',
///     'app': {
///       'name': 'apple_pay',
///       'apple_pay': {'merchant_identifier': 'merchant.com.yourcompany'},
///     },
///     ...payment options...
///   });
class ApplePay {
  final MethodChannel _channel;

  ApplePay(this._channel);

  /// Returns true if this merchant has Apple Pay enabled and Apple Wallet holds
  /// a card on a network the merchant accepts.
  ///
  /// Call [Razorpay.initilizeSDK] first. Returns false on Android, and on iOS
  /// when the `razorpay-applepay-pod` pod is not installed.
  Future<bool> canMakePayment() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) {
      return false;
    }
    try {
      final result = await _channel.invokeMethod('applePayCanMakePayment');
      return result == true;
    } catch (_) {
      return false;
    }
  }
}
