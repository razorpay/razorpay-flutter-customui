# Flutter CustomUI UPI Intent diagnostics

The plugin keeps the native checkout, WebView, payment creation and merchant callbacks. These events cover mobile submissions with `method=upi` and `_[flow]=intent`. No merchant code changes are required. The branch applies to integrations using this build, without a merchant allowlist.

## Turning off forced polling

Merge this top-level object into the Android CustomUI Butler configuration (`android_customui`).

```json
{
  "flutter_customui": {
    "force_backend_polling": false
  }
}
```

- Only a JSON boolean `false` turns the change off. Missing or invalid settings default to on. The plugin reads the SDK's cached `rzp_config_json` at result handling or after the return grace period. A Butler update takes effect after the native cache refreshes. It cannot cancel a poll already in progress.
- With the switch off, Android forwards the original result and leaves the existing SDK fallback for a recreated Activity with null data in place. A foreground transition alone will not start polling. Diagnostics continue. iOS payment behavior is independent of this switch.
- With the switch on, the plugin observes the regular Android UPI launch (request 99) and associates a newly observed SDK payment ID with the attempt. The ID must still match at return. Collect, recurring, mandates, wallets and OTP are outside the new recovery path.
- The plugin records the original result, including empty responses, then asks the SDK to check payment status by calling its existing four-argument result handler with null data and the recreation flag set. This includes populated success and failure responses. The SDK's own recreation flag can therefore be true even if the Activity survived. Use the wrapper's `activity_recreated` for the observed lifecycle.
- If the Activity resumes after dispatch and pause without a result for one second, the same recovery path runs once. A late result is recorded and suppressed. If the wrapper cannot establish a fresh ID or the overload is unavailable, it leaves the regular result path intact. If a known payment ID changes before a result arrives, the wrapper reports a verification error to avoid applying the result to another payment.
- No synthetic UPI status, payment creation, automatic retry of a charge or new polling endpoint is involved. A request to poll does not establish that a backend request was sent or a payment succeeded.

## Reading an attempt

Filter by `properties.os`, group by `local_payment_id` and use `event_sequence` within the live attempt. A retry gets a new local ID even when the wrapper's `checkout_id` or merchant order is reused. Use `order_id` and `payment_id` for backend joins where available. Deduplicate deliveries by `event_id`. The wrapper's checkout ID is generated locally and can differ from the native SDK's ID.

| Event | What to look for |
| --- | --- |
| `flutter.checkout.webview_error` | DNS, connectivity, SSL, HTTP, navigation and renderer errors. Only Razorpay hostnames are retained. |
| `flutter.upi.launch` | Selected app, Android target package when explicit, URI presence, dispatch accepted or failed. iOS records visible UPI navigation. A 10-second missing launch or navigation signal and a 3-second missing background signal are diagnostics only. |
| `flutter.checkout.lifecycle` | Android creation, pause, stop, resume, state save, recreation and detach. iOS application activation, background and foreground notifications. |
| `flutter.upi.activity_result` | Original Android result, data classification, missing result after foreground, late or duplicate result. iOS activation after background is a lifecycle signal. |
| `flutter.upi.sdk_forward` | Android original or recovery path, `response_modified`, actual and forwarded recreation flags and forwarded null data. |
| `flutter.upi.recovery` | Android polling request, unavailable or failed request, duplicate suppression and SDK outcome. |
| `flutter.checkout.cancel` | Wrapper-visible back or cancel action, dialog presentation, confirm, decline and Android dismissal. |
| `flutter.checkout.callback` | SDK result, channel handoff, Dart receipt, missing listener, merchant handler entry or synchronous exception. |
| `flutter.checkout.interrupted` | A later initialization or attempt found an unfinished checkpoint for the same key in another process. This cannot identify who or what terminated the previous process. |

The wrapper cannot observe every internal SDK redirect or JavaScript call. Android dispatch acceptance does not prove the app opened. iOS can open the app directly without a WebView navigation. A missing event alone cannot establish a crash, a user action or the payment outcome.

## Android recreation and interruptions

- Android keeps the last 64 unsaved signals for each of up to eight recent attempts in the current process. When the engine detaches, the payment Activity can still record signals. Listener registration and SDK initialization let a replacement engine drain those signals with the original checkout ID, local payment ID, event ID, sequence and timestamp.
- The Android buffer releases a signal when the Flutter outbox saves it. An upload that succeeds just before the process or engine exits can still be retried. Count distinct `event_id` values.
- `callback_buffered` means the Android delegate held a reply. `callback_resynced` means an existing Flutter resync retrieved it. Only `merchant_callback` confirms the wrapper entered a registered handler. The telemetry channel never retries or delivers payment results.
- Android updates an unfinished-attempt marker independently of the engine. A native completion clears the matching marker even if the merchant handler never runs. An unfinished marker from an earlier process can produce `previous_attempt` on next initialization. The marker is diagnostic only and cannot recover an in-flight payment.

The reused Lumberjack sender uses the native cache's analytics credentials and enablement, immediate delivery and the intermediate event format (`hive.events.lumberjack_intermediate`). It keeps up to 64 pending events per platform and merchant key for replay. Events can be lost if the process terminates before persistence, the cache never becomes available or no replacement engine reconnects before an unsaved signal is evicted. Raw URLs, UPI response strings, VPA, signatures and transaction references are excluded.
