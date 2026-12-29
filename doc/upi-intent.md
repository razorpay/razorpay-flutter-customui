# Flutter UPI Intent verification

The package still accepts `initilizeSDK(key)`, `submit(options)` and the existing payment listeners. The Android and iOS SDKs keep their own settings. Neither SDK needs a change.

## Choosing the route

- The native SDK fetches settings as usual. Flutter reads the cached response on initialization for analytics replay and again for each eligible submission. There is no extra settings request, credential or merchant build flag.
- Android reads `rzp_config_json` from `rzp_preference_private` in SharedPreferences. iOS reads `rzp_remote_config` from standard UserDefaults. Check these internal storage names when updating either SDK. The plugin never writes to the native settings cache.
- Missing or unreadable settings, including a first launch before the SDK saves a response, keep the existing checkout. A later submission picks up the updated cache. The plugin freezes the selected settings for the duration of each payment.
- Each target contains only an exact, case-sensitive merchant key ID. Every app using that key is eligible on a platform where the feature is enabled. Entries containing old app or platform restrictions are ignored. Use regular domestic UPI with `method=upi`, `_[flow]=intent` and a recognized `upi_app_package_name`. Unknown selections, other methods, Collect, mandates, international and provider-specific flows stay on the existing path.

## Rollout and rollback

- Merge only the top-level `flutter_upi` object into **both** `android_customui` and `ios_customui`. Keep each tenant's existing `analytics.lumberjack` settings and unrelated fields. The example below uses a fictional merchant and starts disabled.
- Set the approved key ID, enable the route and publish a new revision per tenant. Verify each native cache and check the next eligible payment. Keep the blocks in sync since the iOS SDK can use the Android tenant as a fallback.
- To roll back everywhere, publish `enabled: false` in both tenants. The change takes effect on each device after a successful native cache refresh. There is no independent Flutter expiry. Offline devices or failed refreshes can retain the previous selection. Confirm the updated revision and a new native checkout on both platforms.

```json
{
  "flutter_upi": {
    "enabled": false,
    "targets": [
      {"key_id": "rzp_test_cinema"}
    ],
    "app_checks": true,
    "recovery": true,
    "immediate": true,
    "analytics": {"enabled": false, "use_v2_table": true}
  }
}
```

| Setting | What happens when off |
| --- | --- |
| `enabled` | New submissions use the existing native checkout after refresh. The installed package and any active payment stay unchanged. |
| `app_checks` | Skip the extra installed-app check. Still validate the UPI URI, target the selected app and handle launch failure. |
| `recovery` | Android waits for the activity result. A recreated screen keeps a way to cancel. iOS still checks on return. |
| `immediate` | Batch events for either destination. Flush on pause, merchant callback or ten pending events. |
| `analytics.enabled` | Skip event capture and upload. When enabled, the plugin can reuse `analytics.lumberjack.key` and `sdk_identifier` from the tenant response. A global `isLumberjackEnabled: false` disables delivery. |
| `analytics.use_v2_table` | Send Flutter UPI events to `hive.events.lumberjack_intermediate`. Only boolean `false` selects this route. The default is `hive.events.checkout_custom_v2`. |

## Switching analytics destinations

- For an issue limited to the V2 pipeline, set `flutter_upi.analytics.use_v2_table` to `false` and publish a new settings revision. Keep analytics enabled. Set it back to `true` to restore V2. Leave the native SDK's separate `analytics.lumberjack` settings alone.
- New attempts use the selection after a successful settings refresh. An active attempt keeps its selection through Android recovery. The next replay formats pending events using the settings for that replay. Delivered events stay in their original table.
- Both formats go to Lumberjack `/v1/track`. Intermediate omits the V2 routing fields. A timeout or 429 leaves events queued without an automatic switch. For endpoint throttling, turn off `immediate` to batch uploads or disable analytics.
- Verify `flutter.upi.*` events in the selected table on Android and iOS. For intermediate, filter on `event_name` and read `merchant_key`, `os`, `checkout_id`, `local_payment_id` and `event_id` from `properties`. Use `properties.event_id` to deduplicate across retries and both tables if an acknowledgement was lost.

## Following one payment

1. Dart freezes the settings and assigns a new `local_payment_id` per tap under the checkout ID. The platform plugin shows a full-screen loader with Cancel. Dart sends one JSON request to `/v1/payments/create/ajax`. Creation times out after 15 seconds. Once sent, there is no automatic retry or native resubmission.
2. The plugin saves the payment ID and attempt metadata before opening the selected app. The UPI URL stays in memory. Returning from the app only triggers verification. An empty, failed or repeated result cannot decide the payment.
3. Dart checks status up to 20 times, with 500 ms between pending responses and a 20-second overall polling limit. Confirmed cancellation wins if no terminal outcome has been accepted yet. Dart requests backend cancellation once when an ID is available, including when creation finishes late.
4. Android receives the original envelope and iOS receives the original flat response shape. Same-engine recreation keeps the in-memory attempt. A fresh engine never resubmits stored attempts. After process death or an unconfirmed result, the merchant must reconcile the order before retrying.
5. Analytics saves up to 64 sanitized events per merchant and platform. Retries retain event IDs and timestamps.

## What the customer sees

- A local HTML page displays the payment status on Android and iOS. The page contains no payment form, JavaScript or remote resources. Pass `display_logo: false` to hide the Razorpay logo.
- Both platforms keep the initial Custom Checkout “Processing Payment” page visible while Dart verifies the payment. Returning from UPI does not reload the page. iOS shows the system Cancel item on the left of the “Authorize Payment” bar.
- Native progress text and Cancel are available immediately. Creation and polling do not wait for the page to render. If the asset or renderer is unavailable, the native screen remains usable.
- Cancel and Android Back open the original native confirmation dialog over the loader. No leaves the payment running. Yes on Android or Yes, Cancel on iOS confirms cancellation through Flutter. A terminal payment result closes the entire screen, including any open confirmation.

## Android return after Activity destruction

- With recovery enabled, the Android plugin saves the attempt ID in the Activity state after a successful dispatch. If the engine is destroyed, the plugin keeps a matching handoff in the same process for up to 15 minutes from dispatch. It keeps at most eight outstanding handoffs.
- On return, the plugin waits for the Activity to resume and the Dart handler to register. Dart verifies the stored identifiers and original recovery setting, then checks the existing payment. It never creates another payment or launches the UPI app again.
- The payment loader appears once the restored attempt can receive Cancel. Confirming cancellation closes the dialog, requests backend cancellation once and ignores a late status response for callback purposes. The merchant must still reconcile any late authorization.
- The replacement engine keeps the result until the same merchant key initializes and the corresponding listener is available. Register listeners at app startup for immediate delivery. In the example, the payment page registers them when it opens. A new submission discards any undelivered result.
- This path needs the original Android process and saved Activity state. It does not restore navigation or replay arbitrary records from disk.

## Local checks

- Run `flutter test` for fake network and channel tests, including the switch change during handoff in `test/upi/submit_test.dart`.
- Run the Android example's Gradle tasks `:app:testDebugUnitTest :app:assembleDebug` for Robolectric coverage and the debug build.
- Run `cat ios/Classes/UPIHandoff.swift test/upi/ios/handoff.swift | swift -` and `cat ios/Classes/UPISettingsCache.swift test/upi/ios/settings.swift | swift -` for the standalone Swift checks.
- With the example's CocoaPods installed, Xcode can build the Runner workspace for an arm64 simulator and an unsigned device. The example's older simulator exclusions conflict with the arm64 Amazon Pay binaries. For verification on Xcode 27 use command-line overrides `ARCHS=arm64 EXCLUDED_ARCHS="" ONLY_ACTIVE_ARCH=YES IPHONEOS_DEPLOYMENT_TARGET=15.0 CODE_SIGNING_ALLOWED=NO`. The package deployment target remains unchanged.

Use the same candidate for the native and Flutter device passes. Verify Amazon Pay on iOS, an interrupted Android return, a confirmed cancellation, late authorization reconciliation, app selection and backend callback fields. Check the settings response and actual ingestion for both destinations separately from local test results.
