package com.razorpay.flutter_customui;

import android.app.Activity;
import android.content.Intent;
import android.util.Log;
import android.webkit.WebView;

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

    private OtpAssistBridge() {}

    private static Class<?> lookup() {
        try {
            return Class.forName(CLASS);
        } catch (Throwable t) {
            return null;
        }
    }

    /** Consumes a pending request armed from Dart. True if assistance started on [webView]. */
    static boolean attach(Activity activity, Object razorpay, WebView webView) {
        return Boolean.TRUE.equals(call("attach",
                new Class<?>[]{Activity.class, Object.class, WebView.class},
                activity, razorpay, webView));
    }

    /** Forwards an activity result (SMS consent, including cancellation with null data). */
    static boolean onActivityResult(int requestCode, int resultCode, Intent data) {
        return Boolean.TRUE.equals(call("onActivityResult",
                new Class<?>[]{int.class, int.class, Intent.class},
                requestCode, resultCode, data));
    }

    /** Checkout teardown: resets the session and clears pending activation. */
    static void release() {
        call("release", new Class<?>[0]);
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
