package com.razorpay.flutter_customui;

import android.app.Activity;
import android.app.Application;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.os.Bundle;
import android.os.SystemClock;

import java.util.BitSet;
import java.util.HashMap;
import java.util.Map;
import java.util.LinkedHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/** Engine-scoped UPI handoff. Only Dart decides the payment outcome. */
final class UpiBridge implements MethodChannel.MethodCallHandler, Application.ActivityLifecycleCallbacks,
        ActivityPluginBinding.OnSaveInstanceStateListener {
    private static final String ATTEMPT = "local_payment_id";
    private static final int FIRST_CODE = 0xa000;
    private static final int CODE_COUNT = 0x1000;
    private static int nextCode;
    // Only the destroyed engine can transfer ownership. No Activity, engine,
    // URL or callback is retained. A saved Bundle alone cannot revive a payment.
    private static final String STATE = "com.razorpay.flutter_customui.upi.attempt";
    private static final long MAX_AGE_MS = 15 * 60 * 1000L;
    private static final Map<String, Handoff> detached = new LinkedHashMap<>();
    private static final class Handoff {
        final Map<String, Object> data;
        final int code;
        final boolean displayLogo;
        final long started = SystemClock.elapsedRealtime();

        Handoff(Map<String, Object> data, int code, boolean displayLogo) {
            this.displayLogo = displayLogo;
            this.data = data;
            this.code = code;
        }
    }

    private final MethodChannel recoveryChannel;
    private Handoff handoff;
    private boolean restoring;
    private boolean resumed;
    private boolean dartReady;
    private boolean restoreSent;
    private final BitSet issued = new BitSet();
    private final Context context;
    private final UpiContext metadata;
    private final MethodChannel channel;
    private final RazorpayDelegate.Checkout checkout;
    private final ExecutorService storage = Executors.newSingleThreadExecutor();
    private Activity host;
    private final String loaderAsset;
    private UpiLoader loader;
    private boolean displayLogo;
    private String attempt;
    private boolean recovery;
    private boolean checking;
    private boolean cancelled;
    private boolean away;
    private int requestCode = -1;

    UpiBridge(Context context, MethodChannel channel, RazorpayDelegate.Checkout checkout,
              MethodChannel recoveryChannel, String loaderAsset) {
        this.loaderAsset = loaderAsset;
        this.recoveryChannel = recoveryChannel;
        this.context = context;
        this.channel = channel;
        this.checkout = checkout;
        metadata = new UpiContext(context);
        channel.setMethodCallHandler(this);
    }

    void attach(Activity activity) {
        host = activity;
        if (attempt != null) {
            observe();
            // Without recovery, expose Cancel while still waiting for the real result.
            if (restoring) return;
            if (!cancelled) showLoader();
            signal("recreated");
        }
    }

    void detach() {
        if (host == null) return;
        resumed = false;
        if (attempt != null && !restoring) signal("destroyed");
        hide();
        host.getApplication().unregisterActivityLifecycleCallbacks(this);
        host = null;
    }

    @Override public void onSaveInstanceState(Bundle state) {
        if (handoff != null && !cancelled) state.putString(STATE, attempt);
    }

    @Override public void onRestoreInstanceState(Bundle state) {
        if (state == null || active() || host == null || checkout.result != null) return;
        String id = state.getString(STATE);
        Handoff saved = detached.remove(id);
        if (saved == null || SystemClock.elapsedRealtime() - saved.started > MAX_AGE_MS) return;
        handoff = saved;
        displayLogo = saved.displayLogo;
        attempt = id;
        requestCode = saved.code;
        issued.set(requestCode - FIRST_CODE);
        recovery = checking = restoring = true;
        observe();
    }

    void dispose() {
        if (handoff != null && !cancelled) {
            if (detached.size() >= 8) detached.remove(detached.keySet().iterator().next());
            detached.put(attempt, handoff);
        }
        handoff = null;
        attempt = null;
        detach();
        channel.setMethodCallHandler(null);
        storage.shutdown();
    }

    boolean active() {
        return attempt != null;
    }

    @Override public void onMethodCall(MethodCall call, MethodChannel.Result reply) {
        switch (call.method) {
            case "recoveryReady":
                dartReady = true;
                reply.success(restoring);
                sendRestoreIfReady();
                return;
            case "read":
            case "write":
            case "settings":
            case "context":
                // Flutter Result methods may be called on any thread. Serialize commits
                // so a payment ID has reached disk before the external launch.
                storage.execute(() -> background(call, reply));
                return;
            case "show":
                String id = call.argument(ATTEMPT);
                if (active() || checkout.result != null || host == null || id == null || id.isEmpty()) {
                    reply.success(false);
                    return;
                }
                OtpAssistBridge.disarm();
                attempt = id;
                displayLogo = !Boolean.FALSE.equals(call.argument("display_logo"));
                recovery = Boolean.TRUE.equals(call.argument("recovery"));
                observe();
                if (!showLoader()) {
                    finish();
                    reply.success(false);
                    return;
                }
                reply.success(true);
                return;
        }
        if (!active() || !attempt.equals(call.argument(ATTEMPT))) {
            reply.success(false);
            return;
        }
        switch (call.method) {
            case "checking":
                checking = true;
                if (restoring) {
                    restoring = false;
                    if (host != null && resumed && loader == null) showLoader();
                }
                reply.success(true);
                break;
            case "dismiss":
                finish();
                reply.success(true);
                break;
            case "open":
                boolean launched = open(call.argument("app"), call.argument("intent_url"),
                        Boolean.TRUE.equals(call.argument("app_checks")));
                Map<String, Object> session = call.argument("session");
                if (launched && recovery && session != null) {
                    handoff = new Handoff(session, requestCode, displayLogo);
                }
                reply.success(launched);
                break;
            default:
                reply.notImplemented();
        }
    }

    private void background(MethodCall call, MethodChannel.Result reply) {
        try {
            if ("settings".equals(call.method)) {
                reply.success(metadata.settings());
                return;
            }
            if ("context".equals(call.method)) {
                reply.success(metadata.describe(call.argument("app")));
                return;
            }
            SharedPreferences prefs = context.getSharedPreferences("razorpay_flutter_upi", Context.MODE_PRIVATE);
            String key = call.argument("key");
            if ("read".equals(call.method)) {
                reply.success(prefs.getString(key, null));
            } else {
                reply.success(prefs.edit().putString(key, call.argument("value")).commit());
            }
        } catch (RuntimeException unavailable) {
            reply.error("UNAVAILABLE", "UPI context or storage unavailable", null);
        }
    }

    private void observe() {
        host.getApplication().registerActivityLifecycleCallbacks(this);
    }

    private void finish() {
        if (host != null) host.getApplication().unregisterActivityLifecycleCallbacks(this);
        attempt = null;
        handoff = null;
        restoring = restoreSent = false;
        requestCode = -1;
        checking = cancelled = away = false;
        hide();
    }

    private void hide() {
        if (loader != null) loader.dismiss();
        loader = null;
    }

    private boolean showLoader() {
        if (host.isFinishing() || host.isDestroyed()) return false;
        UpiLoader screen = new UpiLoader(host, kind -> {
            if (cancelled || !active()) return;
            if ("cancel".equals(kind)) cancelled = true;
            signal(kind);
            if (cancelled) hide();
        });
        try {
            screen.show();
        } catch (android.view.WindowManager.BadTokenException unavailable) {
            return false;
        }
        loader = screen;
        screen.load(storage, loaderAsset, displayLogo);
        return true;
    }

    private boolean open(String app, String url, boolean checks) {
        if (requestCode != -1 || cancelled || checking || host == null || host.isFinishing()
                || host.isDestroyed() || !metadata.supports(app) || url == null) return false;
        try {
            Uri link = Uri.parse(url);
            if (!"upi".equalsIgnoreCase(link.getScheme()) || !"pay".equalsIgnoreCase(link.getEncodedAuthority())
                    || !(link.getPath().isEmpty() || "/".equals(link.getPath()))
                    || link.getFragment() != null || link.getQueryParameters("pa").size() != 1
                    || link.getQueryParameter("pa").trim().isEmpty()) return false;
            Intent intent = new Intent(Intent.ACTION_VIEW, link).setPackage(app);
            if (checks && intent.resolveActivity(host.getPackageManager()) == null) return false;
            // Rotate request codes across engines. Never give a stale result the
            // current attempt ID, even if the customer has already retried.
            requestCode = FIRST_CODE + (nextCode++ % CODE_COUNT);
            issued.set(requestCode - FIRST_CODE);
            host.startActivityForResult(intent, requestCode);
            return true;
        } catch (RuntimeException unavailable) {
            return false;
        }
    }

    boolean onActivityResult(int code) {
        if (code < FIRST_CODE || code >= FIRST_CODE + CODE_COUNT || !issued.get(code - FIRST_CODE)) {
            return false;
        }
        if (active() && code == requestCode && !cancelled && !restoring) signal("result");
        // Never forward an external UPI result (including a late one) to the legacy SDK.
        return true;
    }

    private void signal(String kind) {
        Map<String, String> event = new HashMap<>();
        event.put(ATTEMPT, attempt);
        event.put("kind", kind);
        channel.invokeMethod("signal", event);
    }

    @Override public void onActivityPaused(Activity activity) {
        if (activity == host && active()) {
            resumed = false;
            if (restoring) return;
            if (requestCode != -1) away = true;
            signal("paused");
        }
    }

    // Both orders occur on Android. Wait for the replacement engine to
    // install its receiver, and for the host to actually return to foreground.
    private void sendRestoreIfReady() {
        if (!restoring || !resumed || !dartReady || restoreSent || handoff == null) return;
        restoreSent = true;
        Map<String, Object> data = new HashMap<>(handoff.data);
        data.put(ATTEMPT, attempt);
        recoveryChannel.invokeMethod("restore", data);
    }

    @Override public void onActivityResumed(Activity activity) {
        if (activity != host || !active() || cancelled) return;
        resumed = true;
        if (restoring) {
            // Only show Cancel after Dart binds this specific attempt and
            // acknowledges it with "checking".
            sendRestoreIfReady();
            return;
        }
        if (loader == null) showLoader();
        if (away) {
            away = false;
            signal("resumed");
        }
    }

    @Override public void onActivityDestroyed(Activity activity) {
        if (activity == host) detach();
    }

    @Override public void onActivityCreated(Activity activity, Bundle state) {}
    @Override public void onActivityStarted(Activity activity) {}
    @Override public void onActivityStopped(Activity activity) {}
    @Override public void onActivitySaveInstanceState(Activity activity, Bundle state) {}
}
