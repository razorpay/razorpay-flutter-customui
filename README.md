# Razorpay Flutter Custom-UI

Flutter plugin for Razorpay Custom SDK.

[![pub package](https://img.shields.io/pub/v/razorpay_flutter_customui.svg)](https://pub.dartlang.org/packages/razorpay_flutter_customui)

- [Getting Started](#getting-started)
- [Prerequisites](#prerequisites)
- [Installation](#installation)
- [Usage](#usage)
- [Troubleshooting](#troubleshooting)
- [API](#api)
- [Example App](https://github.com/razorpay/razorpay-flutter/tree/master/example)

## Getting Started

This flutter plugin is a wrapper around our Android and iOS SDKs.

The following documentation is only focused on the wrapper around our native Android and iOS SDKs. To know more about our SDKs and how to link them within the projects, refer to the following documentation:

**iOS / Android**: [https://razorpay.com/docs/](https://razorpay.com/docs/payment-gateway/flutter-integration/custom/)

To know more about Razorpay payment flow and steps involved, read up here: [https://razorpay.com/docs/](https://razorpay.com/docs/)

## Prerequisites

- Learn about the <a href="https://razorpay.com/docs/payment-gateway/payment-flow/" target="_blank">Razorpay Payment Flow</a>.
- Sign up for a <a href="https://dashboard.razorpay.com/#/access/signin">Razorpay Account</a> and generate the <a href="https://razorpay.com/docs/payment-gateway/dashboard-guide/settings/#api-keys/" target="_blank">API Keys</a> from the Razorpay Dashboard. Using the Test keys helps simulate a sandbox environment. No actual monetary transaction happens when using the Test keys. Use Live keys once you have thoroughly tested the application and are ready to go live.

## Installation

This plugin is available on Pub: [https://pub.dev/packages/razorpay_flutter_customui](https://pub.dev/packages/razorpay_flutter)

Add this to `dependencies` in your app's `pubspec.yaml`

```yaml
razorpay_flutter_customui: ^1.3.3
```

**Note for Android**: Make sure that the minimum API level for your app is 19 or higher.

### Proguard rules

If you are using proguard for your builds, you need to add following lines to proguard files

```
-keepattributes *Annotation*
-dontwarn com.razorpay.**
-keep class com.razorpay.** {*;}
-optimizations !method/inlining/
-keepclasseswithmembers class * {
  public void onPayment*(...);
}
```

Follow [this](https://github.com/razorpay/razorpay-flutter/issues/42#issuecomment-550161626) for more details.

**Note for iOS**: Make sure that the minimum deployment target for your app is iOS 10.0 or higher. Also, don't forget to enable bitcode for your project.

Run `flutter packages get` in the root directory of your app.

## Usage

Sample code to integrate can be found in [example/lib/main.dart](example/lib/main.dart).

#### Import package

```dart
import 'package:razorpay_flutter_customui/razorpay_flutter_customui.dart';
```

#### Create Razorpay instance

```dart
_razorpay = Razorpay();
```

#### Attach event listeners

The plugin uses event-based communication, and emits events when payment fails or succeeds.

The event names are exposed via the constants `EVENT_PAYMENT_SUCCESS`, `EVENT_PAYMENT_ERROR` and `EVENT_EXTERNAL_WALLET` from the `Razorpay` class.

Use the `on(String event, Function handler)` method on the `Razorpay` instance to attach event listeners.

```dart

_razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, _handlePaymentSuccess);
_razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, _handlePaymentError);
```

The handlers would be defined somewhere as

```dart

void _handlePaymentSuccess(Map<dynamic, dynamic> response) {
  // Do something when payment succeeds
}

void _handlePaymentError(Map<dynamic, dynamic> response) {
  // Do something when payment fails
}
```

To clear event listeners, use the `clear` method on the `Razorpay` instance.

```dart
_razorpay.clear(); // Removes all listeners
```

#### Setup options

```dart
var options = {
  'key': '<YOUR_KEY_HERE>',
  'amount': 100,
  'name': 'Acme Corp.',
  'description': 'Fine T-Shirt',
  'prefill': {
    'contact': '8888888888',
    'email': 'test@razorpay.com'
  }
};
```

A detailed list of options can be found [here](https://razorpay.com/docs/payment-gateway/integrations-guide/checkout/standard/#checkout-form).

#### Open Checkout

```dart
_razorpay.submit(options);
```

### Android: OTP Assist (opt-in SMS auto-fill)

Add [`razorpay_flutter_otp_assist`](https://pub.dev/packages/razorpay_flutter_otp_assist) to **your app** (this plugin does not depend on it) and arm it right before each payment you want assisted:

```dart
try {
  await RazorpayOtpAssist.startSmsListener().timeout(const Duration(seconds: 1));
} on Exception {
  // Continue checkout with manual OTP entry.
}
_razorpay.submit(options);
```

The payment screen then starts OTP Assist on its WebView, forwards the SMS-consent result to it, and releases it when the screen closes. The request is consumed by one payment, so call it again for the next one. Without the package, or without the call, behaviour is unchanged. Ignored on iOS.

If `submit()` fails validation before checkout opens, it clears the pending request before reporting the error. Call `startSmsListener()` again if you want assistance on the retry.

Android keeps the checkout open during rotation and resizing. If the activity is recreated, the SDK wrapper attempts to restore the card page from in-memory WebView history. OTP assistance may end, so the customer can enter the OTP manually. If the page cannot be restored, check payment status before retrying. The plugin never calls `submit()` again automatically.

Register plugins with `GeneratedPluginRegistrant.registerWith(flutterEngine)` (the default). An app that overrides `configureFlutterEngine` and adds only `RazorpayPlugin` by hand never attaches the otp-assist plugin, so arming silently does nothing.

See the [sample app](example/README.md) to run the Android checkout and inspect the OTP Assist flow.

### iOS: Apple Pay (opt-in)

Add the Apple Pay plugin pod to **your app's** `ios/Podfile` (this plugin does not depend on it), then run `pod install`:

```ruby
pod 'razorpay-applepay-pod'
```

In Xcode, add the **Apple Pay** capability to the Runner target with the merchant identifier registered with Razorpay. Apple Pay needs a live key with Apple Pay enabled and a real device with a supported card in Apple Wallet.

Show the Apple Pay button only when `canMakePayment()` returns `true`. It returns `false` on Android, before `initilizeSDK`, and when the pod is not installed.

```dart
_razorpay.initilizeSDK('rzp_live_xxx');
final canPay = await _razorpay.applePay.canMakePayment();
```

Pay through `submit` with `method: 'card'` and `app.name: 'apple_pay'`. `merchant_identifier` must match the one in your app's Apple Pay capability:

```dart
_razorpay.submit({
  'key': 'rzp_live_xxx',
  'amount': 100,
  'currency': 'INR',
  'order_id': 'order_xxx',
  'email': 'customer@example.com',
  'contact': '9999999999',
  'method': 'card',
  'app': {
    'name': 'apple_pay',
    'apple_pay': {'merchant_identifier': 'merchant.com.yourcompany'},
  },
});
```

Apple's payment sheet opens instead of the checkout screen, and the result arrives on `EVENT_PAYMENT_SUCCESS` / `EVENT_PAYMENT_ERROR` as for any other payment. Apple Pay can be used alongside the Amazon Pay pod.

## Troubleshooting

### Enabling Bitcode

Open `ios/Podfile` and find this section:

```ruby
post_install do |installer|
  installer.pods_project.targets.each do |target|
    target.build_configurations.each do |config|
      config.build_settings['ENABLE_BITCODE'] = 'NO'
    end
  end
end
```

Set `config.build_settings['ENABLE_BITCODE'] = 'YES'`.

### Setting Swift version

Add the following line below `config.build_settings['ENABLE_BITCODE'] = 'YES'`:

`config.build_settings['SWIFT_VERSION'] = '5.0'`

### `CocoaPods could not find compatible versions for pod "razorpay_flutter"` when running `pod install`

```
Specs satisfying the `razorpay_flutter (from
    `.symlinks/plugins/razorpay_flutter/ios`)` dependency were found, but they
    required a higher minimum deployment target.
```

This is due to your minimum deployment target being less than iOS 10.0. To change this, open `ios/Podfile` in your project and add/uncomment this line at the top:

```ruby
# platform :ios, '9.0'
```

and change it to

```ruby
platform :ios, '10.0'
```

and run `pod install` again in the `ios` directory.

### iOS build fails with `'razorpay_flutter/razorpay_flutter-Swift.h' file not found`

Add use_frameworks! in `ios/Podfile` and run `pod install` again in the `ios` directory.

### Gradle build fails with `Error: uses-sdk:minSdkVersion 16 cannot be smaller than version 19 declared in library [:razorpay_flutter]`

This is due to your Android minimum SDK version being less than 19. To change this, open `android/app/build.gradle`, find `minSdkVersion` in `defaultConfig` and set it to at least `19`.

### A lot of errors saying `xxxx is not defined for the class 'Razorpay'`

We export a class `Razorpay` from `package:razorpay_flutter/razorpay_flutter.dart`. Check if your code is redeclaring the `Razorpay` class.

### Type 'xxxx' is not a subtype of type 'xxxx' of 'response' in `Razorpay.on.<anonymous closure>`

```
[VERBOSE-2:ui_dart_state.cc(148)] Unhandled Exception: type 'PaymentFailureResponse' is not a subtype of type 'PaymentSuccessResponse' of 'response'
#0      Razorpay.on.<anonymous closure> (package:razorpay_flutter/razorpay_flutter.dart:87:14)
#1      EventEmitter.emit.<anonymous closure> (package:eventify/src/event_emitter.dart:94:14)
#2      List.forEach (dart:core-patch/growable_array.dart:278:8)
#3      EventEmitter.emit (package:eventify/src/event_emitter.dart:90:15)
#4      Razorpay._handleResult (package:razorpay_flutter/razorpay_flutter.dart:81:19)
#5      Razorpay.open (package:razorpay_flutter/razorpay_flutter.dart:49:5)
```

Check the signatures of the callbacks for payment events. They should match the ones described [here](#onstring-eventname-function-listener).

## API

### Razorpay

#### open(map<String, dynamic> options)

Open Razorpay Checkout.

The `options` map has `key` as a required property. All other properties are optional.
For a complete list of options, please see [the Checkout documentation](https://razorpay.com/docs/payment-gateway/integrations-guide/checkout/standard/#checkout-form).

#### on(String eventName, Function listener)

Register event listeners for payment events.

- `eventName`: The name of the event.
- `listener`: The function to be called. The listener should accept a single argument of the following type:
  - [`PaymentSuccessResponse`](#paymentsuccessresponse) for `EVENT_PAYMENT_SUCCESS`
  - [`PaymentFailureResponse`](#paymentfailureresponse) for `EVENT_PAYMENT_FAILURE`

#### clear()

Clear all event listeners.

#### Error Codes

The error codes have been exposed as integers by the `Razorpay` class.

The error code is available as the `code` field of the `PaymentFailureResponse` instance passed to the callback.

| Error Code        | Description                                                          |
| ----------------- | -------------------------------------------------------------------- |
| NETWORK_ERROR     | There was a network error, for example loss of internet connectivity |
| INVALID_OPTIONS   | An issue with options passed in `Razorpay.open`                      |
| PAYMENT_CANCELLED | User cancelled the payment                                           |
| TLS_ERROR         | Device does not support TLS v1.1 or TLS v1.2                         |
| UNKNOWN_ERROR     | An unknown error occurred.                                           |

#### Event names

The event names have also been exposed as Strings by the `Razorpay` class.

| Event Name            | Description                     |
| --------------------- | ------------------------------- |
| EVENT_PAYMENT_SUCCESS | The payment was successful.     |
| EVENT_PAYMENT_ERROR   | The payment was not successful. |

### PaymentSuccessResponse

| Field Name | Type   | Description                                                                                  |
| ---------- | ------ | -------------------------------------------------------------------------------------------- |
| paymentId  | String | The ID for the payment.                                                                      |
| orderId    | String | The order ID if the payment was for an order, `null` otherwise.                              |
| signature  | String | The signature to be used for payment verification. (Only valid for orders, `null` otherwise) |

### PaymentFailureResponse

| Field Name | Type   | Description        |
| ---------- | ------ | ------------------ |
| code       | int    | The error code.    |
| message    | String | The error message. |
