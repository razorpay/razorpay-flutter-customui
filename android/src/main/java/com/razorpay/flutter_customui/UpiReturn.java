package com.razorpay.flutter_customui;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;

import com.razorpay.PaymentData;
import com.razorpay.Razorpay;
import org.json.JSONObject;
import java.lang.reflect.Method;
import java.util.Locale;

/** One regular UPI Intent handoff. Never manufacture a PSP response or transaction ID. */
final class UpiReturn {
    // CustomUI's BaseConstants.UPI_REQUEST_CODE. Ignore other SDKs, OTP and mandates.
    static final int REQUEST = 99;
    static final long GRACE_MS = 1000;
    private static final String LAUNCH = "flutter.upi.launch";
    private static final String RETURN = "flutter.upi.activity_result";
    private static final String FORWARD = "flutter.upi.sdk_forward";
    private static final String RECOVERY = "flutter.upi.recovery";
    private static final String STATE = "rzp.flutter.upi.return";
    private final RazorpayPaymentActivity activity;
    private final Razorpay sdk;
    private final String id;
    private final String selected;
    private final boolean recreated;
    private final Handler timers = new Handler(Looper.getMainLooper());
    private String previous, payment;
    private boolean dispatched, away, resultSeen, forwarded, polling, done;
    private long launchedAt, pausedAt;
    private int recreations, resumeGeneration;
    private boolean launchObserved;

    static boolean regular(JSONObject options) {
        return "upi".equals(options.optString("method")) &&
                "intent".equals(options.optString("_[flow]")) &&
                "INR".equals(options.optString("currency", "INR")) &&
                !options.has("recurring") && !options.has("subscription_id") &&
                !options.has("mandate") && !options.has("provider") && !options.has("token") &&
                !options.has("_[provider]") && !options.has("upi_global") &&
                !options.has("global") && !options.has("_[upi_global]") &&
                !options.has("vpa") && !options.has("upi");
    }

    UpiReturn(RazorpayPaymentActivity activity, Razorpay sdk, String id, JSONObject options, Bundle saved) {
        this.activity = activity;
        this.sdk = sdk;
        this.id = id;
        selected = options.optString("upi_app_package_name");
        Bundle state = saved == null ? null : saved.getBundle(STATE);
        recreated = saved != null;
        previous = currentPayment();
        if (state != null) {
            payment = state.getString("payment");
            dispatched = state.getBoolean("dispatched");
            away = state.getBoolean("away");
            pausedAt = state.getLong("paused");
            launchedAt = state.getLong("launch");
            resultSeen = state.getBoolean("received");
            forwarded = state.getBoolean("forwarded");
            polling = state.getBoolean("polling");
            recreations = state.getInt("recreations") + 1;
        }
        lifecycle(recreated ? "recreated" : "created");
        if (!recreated) timers.postDelayed(() -> {
            if (!done && !launchObserved && !resultSeen && !activity.isFinishing())
                CheckoutTelemetry.emit(id, LAUNCH, "no_dispatch_observed");
        }, 10000);
    }

    private String currentPayment() {
        try {
            String value = CheckoutTelemetry.sdk(activity).getString("razorpay_payment_id", null);
            return value != null && value.matches("pay_[A-Za-z0-9]{1,60}") ? value : null;
        } catch (RuntimeException ignored) { return null; }
    }

    void save(Bundle out) {
        Bundle state = new Bundle();
        state.putString("payment", payment);
        state.putBoolean("dispatched", dispatched);
        state.putBoolean("away", away);
        state.putLong("paused", pausedAt);
        state.putLong("launch", launchedAt);
        state.putBoolean("received", resultSeen);
        state.putBoolean("forwarded", forwarded);
        state.putBoolean("polling", polling);
        state.putInt("recreations", recreations);
        out.putBundle(STATE, state);
        lifecycle("save_instance_state");
    }

    void lifecycle(String stage) {
        if (!done) CheckoutTelemetry.emit(id, "flutter.checkout.lifecycle", stage,
                "activity_recreated", recreated, "recreation_count", recreations,
                "changing_configurations", activity.isChangingConfigurations(),
                "finishing", activity.isFinishing(), "result_received", resultSeen,
                "payment_id", payment);
    }

    void launching(Intent intent) {
        launchObserved = true;
        String candidate = currentPayment();
        payment = candidate != null && !candidate.equals(previous) ? candidate : null;
        launchedAt = SystemClock.elapsedRealtime();
        String scheme = intent.getScheme();
        String target = intent.getPackage();
        if (target == null && intent.getComponent() != null) target = intent.getComponent().getPackageName();
        boolean chooser = Intent.ACTION_CHOOSER.equals(intent.getAction());
        CheckoutTelemetry.emit(id, LAUNCH, "launch_requested",
                "intent_url_present", intent.getData() != null,
                "intent_scheme", "upi".equalsIgnoreCase(scheme) ? "upi" : "other",
                "is_chooser", chooser, "target_package", target,
                "package_matches_selection", target == null ? null : selected.equals(target),
                "payment_id", payment, "payment_id_available", payment != null);
    }

    void launched() {
        dispatched = true;
        CheckoutTelemetry.emit(id, LAUNCH, "dispatch_accepted", "payment_id", payment);
        timers.postDelayed(() -> {
            if (!done && !away && !resultSeen && !forwarded && pausedAt == 0)
                CheckoutTelemetry.emit(id, LAUNCH, "no_background_observed");
        }, 3000);
    }

    void launchFailed(RuntimeException error) {
        dispatched = false;
        CheckoutTelemetry.emit(id, LAUNCH, "dispatch_failed", "exception_type",
                error instanceof android.content.ActivityNotFoundException ? "activity_not_found" :
                error instanceof SecurityException ? "security" :
                error instanceof IllegalArgumentException ? "invalid_argument" : "other");
    }

    void pause() {
        lifecycle("paused");
        if (!dispatched || done || forwarded) return;
        away = true;
        pausedAt = SystemClock.elapsedRealtime();
        CheckoutTelemetry.emit(id, LAUNCH, "backgrounded_after_launch",
                "time_to_background_ms", pausedAt - launchedAt);
    }

    void resume() {
        lifecycle("resumed");
        if (!away || done) return;
        away = false;
        if (!dispatched || resultSeen || forwarded) return;
        int generation = ++resumeGeneration;
        long duration = SystemClock.elapsedRealtime() - pausedAt;
        timers.postDelayed(() -> {
            if (generation != resumeGeneration || done || away || resultSeen || forwarded || activity.isFinishing() || activity.isDestroyed()) return;
            boolean enabled = CheckoutTelemetry.forcePolling(activity);
            CheckoutTelemetry.emit(id, RETURN, "foreground_without_result",
                    "background_duration_ms", duration, "recovery_enabled", enabled);
            if (canRecover(enabled)) recover(Activity.RESULT_CANCELED, "foreground_without_result", false);
        }, GRACE_MS);
    }

    private boolean canRecover(boolean enabled) {
        // The native poller reads a global preference. Only request it for a fresh
        // payment ID witnessed at dispatch that is still current at return.
        return enabled && dispatched && payment != null && payment.equals(currentPayment());
    }

    void receive(int result, Intent data) {
        if (done) return;
        String classification = "null_intent";
        boolean response = false, status = false, txn = false, approval = false, uri = false;
        int count = -1;
        if (data != null) {
            try {
                uri = data.getData() != null;
                Bundle extras = data.getExtras();
                count = extras == null ? -1 : extras.size();
                String value = data.getStringExtra("response");
                String state = data.getStringExtra("Status");
                if (state == null) state = data.getStringExtra("status");
                if (value != null) {
                    for (String part : value.split("&", 64)) {
                        int pos = part.indexOf('=');
                        if (pos < 1 || pos == part.length()-1) continue;
                        String name = part.substring(0,pos);
                        if ("status".equalsIgnoreCase(name) && state == null) state = part.substring(pos+1);
                        if ("txnId".equalsIgnoreCase(name)) txn = true;
                        if ("approvalRefNo".equalsIgnoreCase(name)) approval = true;
                    }
                }
                response = value != null && !value.trim().isEmpty();
                status = state != null && !state.trim().isEmpty();
                txn |= data.hasExtra("txnId");
                approval |= data.hasExtra("ApprovalRefNo") || data.hasExtra("approvalRefNo");
                if (status) {
                    switch (state.trim().toLowerCase(Locale.ROOT)) {
                        case "success": classification = "success"; break;
                        case "failure": case "failed": case "fail": classification = "failure"; break;
                        case "submitted": classification = "submitted"; break;
                        case "pending": classification = "pending"; break;
                        default: classification = "unknown";
                    }
                } else if (count <= 0 && uri) classification = "uri_only";
                else if (count < 0) classification = "missing_extras";
                else if (count == 0) classification = "empty_extras";
                else if (data.hasExtra("response") && !response) classification = "empty_response";
                else if (response && !value.contains("=")) classification = "malformed_response";
                else classification = "missing_status";
            } catch (RuntimeException malformed) { classification = "malformed_response"; }
        }
        boolean enabled = CheckoutTelemetry.forcePolling(activity);
        CheckoutTelemetry.emit(id, RETURN, resultSeen ? "duplicate_result" :
                forwarded ? "late_result" : "activity_result_received",
                "request_code", REQUEST, "result_code", result, "intent_null", data == null,
                "recovery_enabled", enabled, "payment_id_available", payment != null,
                "extras_present", count >= 0, "extras_count", Math.max(count, 0),
                "response_present", response, "status_present", status,
                "txn_id_present", txn, "approval_ref_present", approval, "data_uri_present", uri,
                "activity_recreated", recreated, "response_classification", classification,
                "background_duration_ms", pausedAt == 0 ? 0 : SystemClock.elapsedRealtime()-pausedAt);
        resultSeen = true;
        if (forwarded && (polling || enabled)) {
            CheckoutTelemetry.emit(id, RECOVERY, "duplicate_suppressed");
            return;
        }
        boolean force = canRecover(enabled);
        if (enabled && dispatched && payment != null && !payment.equals(currentPayment())) {
            // Both the cancellation and polling paths use the SDK's shared ID.
            // Never apply this result to a different payment.
            CheckoutTelemetry.emit(id, RECOVERY, "payment_changed");
            verificationFailed();
            return;
        }
        if ((force || (recreated && data == null)) &&
                recover(result, force ? classification : "activity_recreated", data != null)) return;
        forwarded = true;
        CheckoutTelemetry.emit(id, FORWARD, "original", "response_modified", false,
                "activity_recreated", recreated,
                "forwarded_activity_recreated", false, "forwarded_data_null", data == null);
        try {
            sdk.onActivityResult(REQUEST, result, data);
        } catch (RuntimeException error) {
            CheckoutTelemetry.emit(id, FORWARD, "forward_exception");
            throw error;
        }
    }

    // Same optional overload as master. Never call the normal result handler
    // after the SDK has already entered recovery, even on an invocation failure.
    private boolean recover(int result, String reason, boolean droppedData) {
        Method method;
        try {
            method = sdk.getClass().getMethod("onActivityResult",
                    int.class, int.class, Intent.class, boolean.class);
        } catch (NoSuchMethodException | SecurityException unsupported) {
            CheckoutTelemetry.emit(id, RECOVERY, "polling_unavailable");
            return false;
        }
        forwarded = polling = true;
        CheckoutTelemetry.emit(id, RECOVERY, "polling_requested",
                "reason", reason, "payment_id", payment);
        CheckoutTelemetry.emit(id, FORWARD, "recovery", "forwarded_data_null", true,
                "response_modified", droppedData || !recreated, "modification_reason", reason,
                "activity_recreated", recreated, "forwarded_activity_recreated", true);
        try {
            method.invoke(sdk, REQUEST, result, null, true);
        } catch (ReflectiveOperationException | RuntimeException failure) {
            CheckoutTelemetry.emit(id, RECOVERY, "polling_request_failed");
            verificationFailed();
        }
        return true;
    }

    private void verificationFailed() {
        if (!done) activity.onPaymentError(RazorpayPaymentActivity.RZP_UNKNOWN_ERROR_CODE,
                "Could not verify payment. Check payment status before retrying.", new PaymentData());
    }

    void complete(String outcome) {
        if (polling && !done) CheckoutTelemetry.emit(id, RECOVERY, "recovery_outcome", "outcome", outcome);
        done = true;
        timers.removeCallbacksAndMessages(null);
    }

    void destroy() {
        lifecycle("destroyed");
        done = true;
        timers.removeCallbacksAndMessages(null);
    }
}
