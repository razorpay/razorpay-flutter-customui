package com.razorpay.flutter_customui;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;

import org.json.JSONArray;
import org.json.JSONObject;

import java.util.LinkedHashMap;
import java.util.HashMap;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/** Engine-owned channel. Activities only carry an opaque attempt ID. */
final class CheckoutTelemetry implements MethodChannel.MethodCallHandler {
    static final String ARG = "__rzp_flutter_trace";
    static final String CHECKOUT = "__rzp_flutter_checkout";
    static final String PROCESS = UUID.randomUUID().toString();
    private static final Map<String, TelemetryAttempt> routes = new LinkedHashMap<>();
    private static final Handler main = new Handler(Looper.getMainLooper());
    static final ExecutorService disk = Executors.newSingleThreadExecutor();
    private final Context context;
    private final MethodChannel channel;
    private String active;

    CheckoutTelemetry(Context context, BinaryMessenger messenger) {
        this.context = context;
        channel = new MethodChannel(messenger, "razorpay_flutter_customui/telemetry");
        channel.setMethodCallHandler(this);
    }

    private SharedPreferences storage() {
        return context.getSharedPreferences("razorpay_flutter_telemetry", Context.MODE_PRIVATE);
    }

    void begin(String id, String checkout, JSONObject options) {
        active = id;
        if (id == null) return;
        TelemetryAttempt attempt = new TelemetryAttempt(id, checkout, options, storage(), sdk(context));
        routes.put(id, attempt);
        if (routes.size() > 8) routes.remove(routes.keySet().iterator().next());
        attempt.connect(this);
    }

    // The Android result can reach the replacement host before Dart registers.
    void returned(String id) {
        if (id != null && routes.containsKey(id)) active = id;
    }

    void end() {
        active = null;
    }

    void dispose() {
        event("flutter.checkout.lifecycle", "engine_detached");
        for (TelemetryAttempt attempt : routes.values()) attempt.disconnect(this);
        end();
        channel.setMethodCallHandler(null);
    }

    void event(String event, String stage, Object... fields) {
        if ("callback_resynced".equals(stage)) {
            TelemetryAttempt attempt = routes.get(active);
            if (attempt != null) attempt.connect(this);
        }
        emit(active, event, stage, fields);
    }

    static void emit(String id, String event, String stage, Object... pairs) {
        if (id == null) return;
        if (Looper.myLooper() != Looper.getMainLooper()) {
            main.post(() -> emit(id, event, stage, pairs));
            return;
        }
        TelemetryAttempt attempt = routes.get(id);
        if (attempt == null) return;
        Map<String, Object> data = new HashMap<>();
        data.put("id", id);
        data.put("event", event);
        data.put("stage", stage);
        for (int i = 0; i + 1 < pairs.length; i += 2) data.put((String) pairs[i], pairs[i+1]);
        attempt.record(data);
    }

    void send(Map<String, Object> data) {
        try {
            channel.invokeMethod("event", data);
        } catch (RuntimeException unavailable) {
            // A detached Flutter engine must not change payment handling.
        }
    }

    static SharedPreferences sdk(Context context) {
        return context.getSharedPreferences("rzp_preference_private", Context.MODE_PRIVATE);
    }

    static boolean forcePolling(Context context) {
        try {
            JSONObject config = new JSONObject(sdk(context).getString("rzp_config_json", "{}"));
            JSONObject flags = config.optJSONObject("flutter_customui");
            return flags == null || !Boolean.FALSE.equals(flags.opt("force_backend_polling"));
        } catch (Exception unavailable) {
            return true;
        }
    }

    @Override public void onMethodCall(MethodCall call, MethodChannel.Result result) {
        if ("listen".equals(call.method)) {
            String key = call.argument("key");
            for (TelemetryAttempt attempt : routes.values()) {
                if (attempt.id.equals(active) || (key != null && key.equals(attempt.merchant)))
                    attempt.connect(this);
            }
            result.success(null);
            return;
        }
        disk.execute(() -> {
            try {
                if ("settings".equals(call.method)) {
                    SharedPreferences prefs = sdk(context);
                    JSONObject config = new JSONObject(prefs.getString("rzp_config_json", "{}"));
                    JSONObject lj = config.getJSONObject("analytics").getJSONObject("lumberjack");
                    Map<String, Object> fields = new HashMap<>();
                    fields.put("key", lj.optString("key", ""));
                    fields.put("sdk_identifier", lj.optString("sdk_identifier", ""));
                    fields.put("isLumberjackEnabled", lj.optBoolean("isLumberjackEnabled", true));
                    fields.put("config_version", prefs.getString("rzp_config_version", ""));
                    fields.put("os_version", Build.VERSION.RELEASE);
                    fields.put("device_manufacturer", Build.MANUFACTURER);
                    fields.put("app_version", context.getPackageManager()
                            .getPackageInfo(context.getPackageName(), 0).versionName);
                    fields.put("process", PROCESS);
                    result.success(fields);
                    return;
                }
                SharedPreferences prefs = storage();
                String key = call.argument("key");
                if ("read".equals(call.method)) result.success(prefs.getString(key, null));
                else if ("clearInterrupted".equals(call.method)) {
                    String expected = call.argument("value");
                    if (key.startsWith("active.android.") && expected != null
                            && expected.equals(prefs.getString(key, null))) prefs.edit().remove(key).commit();
                    result.success(null);
                } else if ("write".equals(call.method)) {
                    String value = call.argument("value");
                    boolean saved = prefs.edit().putString(key, value).commit();
                    if (saved && value != null && key.startsWith("upi.wrapper.events.android.")
                            && !key.endsWith(".uuid")) {
                        JSONArray rows = new JSONArray(value);
                        for (int i = 0; i < rows.length(); i++) {
                            JSONObject row = rows.getJSONObject(i);
                            String id = row.optString("local_payment_id");
                            String eventId = row.optString("event_id");
                            main.post(() -> {
                                TelemetryAttempt attempt = routes.get(id);
                                if (attempt != null) attempt.persisted(eventId);
                            });
                        }
                    }
                    result.success(saved);
                } else result.notImplemented();
            } catch (Exception unavailable) {
                result.success(null);
            }
        });
    }
}
