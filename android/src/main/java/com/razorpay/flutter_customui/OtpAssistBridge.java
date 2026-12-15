package com.razorpay.flutter_customui;

import android.app.Activity;
import android.content.Intent;
import android.util.Log;
import android.webkit.WebView;

import java.lang.ref.WeakReference;
import java.lang.reflect.Method;

/**
 * Optional bridge to the razorpay_flutter_otp_assist package's native singleton
 * (com.razorpay.razorpay_flutter_otp_assist.OtpAssistWebView).
 *
 * Both plugins run in the same Android process, so the WebView stays native: the merchant calls
 * RazorpayOtpAssist.startSmsListener() from Dart to arm the next payment, and this class hands
 * the WebView, Activity and Razorpay SDK object to the singleton once the WebView exists.
 *
 * The package is optional: when it is not on the classpath every method is a silent no-op, and
 * merely installing it never activates assistance (it needs the Dart arm call).
 */
final class OtpAssistBridge {
    private static final String TAG = "OtpAssistBridge";
    private static final String CLASS = "com.razorpay.razorpay_flutter_otp_assist.OtpAssistWebView";

    private static final Class<?> BRIDGE = lookup();
    // The plugin has a single session. Activity callbacks run on the main thread.
    private static WeakReference<Activity> owner = new WeakReference<>(null);

    private OtpAssistBridge() {}

    private static Class<?> lookup() {
        try {
            return Class.forName(CLASS);
        } catch (Throwable t) {
            return null;
        }
    }

    /** Record the owner only if this WebView started assistance. */
    static void attach(Activity activity, Object razorpay, WebView webView) {
        boolean started = Boolean.TRUE.equals(call("attach",
                new Class<?>[]{Activity.class, Object.class, WebView.class},
                activity, razorpay, webView));
        if (started) owner = new WeakReference<>(activity);
    }

    /** Forwards an activity result (SMS consent, including cancellation with null data). */
    static boolean onActivityResult(Activity activity, int requestCode, int resultCode, Intent data) {
        if (owner.get() != activity) return false;
        return Boolean.TRUE.equals(call("onActivityResult",
                new Class<?>[]{int.class, int.class, Intent.class},
                requestCode, resultCode, data));
    }

    /** Drop only the pending request when validation prevents checkout from starting. */
    static void disarm() {
        call("disarm", new Class<?>[0]);
    }

    /** A previous checkout can be destroyed after the merchant has already retried. */
    static void release(Activity activity) {
        if (owner.get() != activity) return;
        owner.clear();
        // arm() already reset the previous session. Leave the next request intact.
        if (!Boolean.TRUE.equals(call("isArmed", new Class<?>[0]))) {
            call("release", new Class<?>[0]);
        }
    }

    private static Object call(String name, Class<?>[] types, Object... args) {
        if (BRIDGE == null) return null;
        try {
            Method m = BRIDGE.getMethod(name, types);
            return m.invoke(null, args);
        } catch (Throwable t) {
            Log.w(TAG, name + " failed", t);
            return null;
        }
    }
}
