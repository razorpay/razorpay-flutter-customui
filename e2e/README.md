# razorpay_flutter_customui + OTP Assist: emulator E2E

Runs on an Android emulator (with Google Play services). `host_app/` is a small Flutter app that uses this
plugin together with `razorpay_flutter_otp_assist` (sibling checkout, `../razorpay-flutter-otp-assist`).

```bash
bash e2e/run_all.sh            # finds or starts Pixel_9, builds the host app, runs everything
python3 e2e/customui_e2e.py -d emulator-5556 [--skip-install] [scenario ...]
```

| Scenario | What it proves |
|---|---|
| `real_payment_armed` | Dart `startSmsListener()` then `submit()`: the real `RazorpayPaymentActivity` hands its WebView to the bridge (`assistance started`) and releases it when the checkout closes |
| `real_payment_not_armed` | `submit()` without arming never starts assistance |
| `real_payment_one_shot` | an armed payment does not leak into the next one |
| `flutter_armed_fill` | Dart arms from a Flutter button, SMS arrives, **Allow**, the OTP lands in the mock bank page's text field, consumed through this plugin's `OtpAssistBridge` |
| `armed_fill`, `armed_deny`, `not_armed` | same through the sandbox page: fill, null-data consent cancellation (the SDK removes its waiting UI), nothing without arming |

The real-payment scenarios use a dummy key, so the payment ends in an API error. They still create the real payment
WebView and run the real bridge. Completion is detected from native signals (Activity launch, focus back on the host
app): the SDK's init-time API error also reaches Dart as an event, so Dart output cannot tell when a payment finished.

The mock bank page serves `OTPElf` as a locked stand-in for Razorpay's remote `otpelf.js`; see
`razorpay-flutter-otp-assist/example/e2e/README.md` for why (the SDK fills only `razorpay.com` pages).

## Manual check in the plugin's own example app

`example/` imports `razorpay_flutter_otp_assist` (git ref `feat/initial-otp-assist-plugin`) and arms it inside
`_submit()` before every `submit`. Test key: card fields are prefilled with Razorpay's test card. Live key: they start
empty and you type your own card (expiry as `MM/YY`; a live key charges ₹1).

```bash
cd example
flutter run -d <device> [--dart-define=PURCHASE_KEY=rzp_...]
# on an emulator, once the OTP ASSIST panel shows:
adb -s <emulator> emu sms send +919876543210 "Your OTP is 482913. Do not share it with anyone."
adb -s <device> logcat -s RzpOtpAssistWebView   # "assistance started on payment WebView" / "released"
```

Pass criterion: the log line above appears for an armed payment, the Razorpay **OTP ASSIST** panel is shown, and a
numeric-sender SMS triggers Google's consent dialog.
