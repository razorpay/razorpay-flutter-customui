package com.razorpay.flutter_customui;

import android.content.SharedPreferences;
import android.os.SystemClock;

import org.json.JSONObject;

import java.lang.ref.WeakReference;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;

/** In-process handoff between engines. Never retains an Activity, Result or payment payload. */
final class TelemetryAttempt {
    final String id;
    final String merchant;
    private final String checkout;
    private final String order;
    private final String app;
    private final long start = SystemClock.elapsedRealtime();
    private final SharedPreferences storage, settings;
    private final LinkedHashMap<String, Map<String, Object>> pending = new LinkedHashMap<>();
    private WeakReference<CheckoutTelemetry> owner = new WeakReference<>(null);
    private String payment;
    private int sequence;
    private boolean completed;

    TelemetryAttempt(String id, String checkout, JSONObject options, SharedPreferences storage, SharedPreferences settings) {
        this.id = id;
        this.checkout = checkout;
        this.storage = storage;
        this.settings = settings;
        merchant = safe(options, "key", "rzp_(test|live)_[a-zA-Z0-9_]+");
        order = safe(options, "order_id", "order_[a-zA-Z0-9]{1,60}");
        app = safe(options, "upi_app_package_name", "[a-zA-Z][a-zA-Z0-9._]{0,159}");
    }

    private static String safe(JSONObject options, String name, String pattern) {
        String value = options.optString(name, "");
        return value.matches(pattern) ? value : null;
    }

    void connect(CheckoutTelemetry channel) {
        if (owner.get() != null) return;
        owner = new WeakReference<>(channel);
        for (Map<String, Object> row : pending.values()) {
            Map<String, Object> copy = new HashMap<>(row);
            copy.put("replay", true);
            channel.send(copy);
        }
    }

    void disconnect(CheckoutTelemetry channel) {
        if (owner.get() == channel) owner.clear();
    }

    void persisted(String eventId) {
        pending.remove(eventId);
    }

    void record(Map<String, Object> data) {
        long now = System.currentTimeMillis();
        String eventId = UUID.randomUUID().toString();
        Object value = data.get("payment_id");
        if (value instanceof String && ((String) value).matches("pay_[a-zA-Z0-9]{1,60}"))
            payment = (String) value;
        data.put("payment_id", payment);
        data.put("merchant", merchant);
        data.put("checkout", checkout);
        data.put("order", order);
        data.put("app", app);
        data.put("at", now);
        data.put("elapsed", SystemClock.elapsedRealtime() - start);
        data.put("sequence", ++sequence);
        data.put("eventId", eventId);
        String stage = (String) data.get("stage");
        if (!completed && merchant != null && checkout != null) {
            completed = "sdk_error".equals(stage) || "sdk_success".equals(stage)
                    || "activity_finished".equals(stage) || "host_result_received".equals(stage)
                    || "channel_response_sent".equals(stage);
            checkpoint(stage, now, sequence, payment, completed);
        }
        // A channel send can race engine teardown. Keep each signal until the
        // existing Dart outbox has actually committed its stable ID.
        pending.put(eventId, data);
        if (pending.size() > 64) pending.remove(pending.keySet().iterator().next());
        CheckoutTelemetry channel = owner.get();
        if (channel != null) channel.send(data);
    }

    private void checkpoint(String stage, long at, int seq, String paymentId, boolean terminal) {
        CheckoutTelemetry.disk.execute(() -> {
            String key = "active.android." + merchant;
            try {
                if (terminal) {
                    String raw = storage.getString(key, null);
                    if (raw != null && id.equals(new JSONObject(raw).optString("attempt")))
                        storage.edit().remove(key).commit();
                    return;
                }
                JSONObject config = new JSONObject(settings.getString("rzp_config_json", "{}"));
                JSONObject logger = config.getJSONObject("analytics").getJSONObject("lumberjack");
                if (!logger.optBoolean("isLumberjackEnabled", true) || logger.optString("key").isEmpty()
                        || logger.optString("sdk_identifier").isEmpty()) return;
                JSONObject marker = new JSONObject().put("process", CheckoutTelemetry.PROCESS)
                        .put("checkout", checkout).put("attempt", id).put("order", order)
                        .put("app", app).put("payment", paymentId).put("stage", stage)
                        .put("sequence", seq).put("at", at);
                storage.edit().putString(key, marker.toString()).commit();
            } catch (Exception ignored) {
                // Diagnostics must never interfere with checkout.
            }
        });
    }
}
