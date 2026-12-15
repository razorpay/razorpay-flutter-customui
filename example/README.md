# Custom UI sample for Android

Run the sample from the repository root with a connected Android device or emulator. Replace `rzp_test_YOUR_KEY` with your Razorpay test key ID.

```sh
cd example
flutter pub get
flutter run --dart-define=PURCHASE_KEY=rzp_test_YOUR_KEY
```

Choose **Purchase** to open the payment form. This button is disabled if `PURCHASE_KEY` is missing. Test keys prefill a test card. Live keys leave the form empty and can charge ₹1.

## OTP Assist flow

The [payment selection page](lib/payment_slection_page.dart) starts OTP Assist only for card payments. UPI, netbanking, wallets and Amazon Pay submit directly.

```mermaid
flowchart TD
    A["Merchant starts a payment"] --> B{"Card payment?"}
    B -->|Yes| C["await RazorpayOtpAssist.startSmsListener()"]
    C --> D["Razorpay.submit(options)"]
    B -->|No| D
    D --> E{"Key present and non-null?"}
    E -->|No| F["Disarm pending request"]
    F --> G["Report INVALID_OPTIONS to Dart"]
    E -->|Yes| H["Open RazorpayPaymentActivity and create WebView"]
    H --> I{"OTP Assist installed and armed?"}
    I -->|No| J["Continue checkout"]
    I -->|Yes| K["Consume request and start assistance on the WebView"]
    K --> L["Forward SMS consent result if prompted"]
    L --> J
    J --> M["Return payment result to Dart"]
    J --> N["Release OTP Assist on activity destruction"]
```

The opt-in call records a pending request. Listening starts when the [Android bridge](../android/src/main/java/com/razorpay/flutter_customui/OtpAssistBridge.java) attaches to the WebView. A retry needs a fresh opt-in, including after a validation error.

## Check the integration

Run `flutter test` in this directory to check double taps, OTP setup failures and timeouts. For card payments, the sample waits up to one second for OTP Assist before continuing checkout.

After building the sample, run `./gradlew :app:testDebugUnitTest` from `example/android` to check checkout recreation, consent handling and payment callbacks. The Android tests use Robolectric with the published OTP Assist plugin and a mocked payment SDK.

For a manual test, use an Android device with Google Play services. Run `adb logcat -s RzpOtpAssistWebView OtpAssistBridge` and submit a test card. Look for `assistance started on payment WebView` on entry and `released` on exit. A test checkout may skip the bank OTP screen. These logs confirm the session lifecycle. Verifying autofill requires a bank OTP screen and SMS consent.
