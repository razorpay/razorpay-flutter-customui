package com.razorpay.flutter_customui;

import static org.junit.Assert.*;
import static org.mockito.Mockito.*;
import static org.robolectric.Shadows.shadowOf;

import android.app.Activity;
import android.app.AlertDialog;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;
import android.content.Intent;
import android.os.Looper;
import android.os.Bundle;

import com.razorpay.razorpay_flutter_otp_assist.OtpAssistWebView;

import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;

import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.RuntimeEnvironment;
import org.robolectric.annotation.Config;
import org.robolectric.shadows.ShadowDialog;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = 34)
public class UpiBridgeTest {
    private static final String APP = "com.google.android.apps.nbu.paisa.user";
    private static final String LINK = "upi://pay?pa=test%40upi&tr=123";
    private final MethodChannel channel = mock(MethodChannel.class);
    private final MethodChannel recovery = mock(MethodChannel.class);
    private final RazorpayDelegate.Checkout checkout = new RazorpayDelegate.Checkout();
    private UpiBridge bridge;
    private Activity host;
    private String id = "local123";

    @Before public void setup() throws Exception {
        host = Robolectric.buildActivity(Activity.class).setup().get();
        bridge = new UpiBridge(RuntimeEnvironment.getApplication(), channel, checkout, recovery, "missing.html");
        bridge.attach(host);
        Map<?, ?> context = (Map<?, ?>) call("context", Map.of("app", APP));
        assertEquals("google_pay", context.get("app"));
    }

    @Test public void readsOnlyUpiSettingsFromCustomUiWithoutChangingPreferences() throws Exception {
        android.content.SharedPreferences prefs = host.getSharedPreferences("rzp_preference_private", 0);
        assertNull(call("settings", Map.of()));
        prefs.edit().putString("rzp_config_json", "{").commit();
        assertNull(call("settings", Map.of()));
        String cached = "{\"flutter_upi\":{\"enabled\":true},\"other\":1,"
                + "\"analytics\":{\"lumberjack\":{\"sdk_identifier\":\"example\",\"other\":1}}}";
        prefs.edit().putString("rzp_config_json", cached).commit();
        String raw = (String) call("settings", Map.of());
        org.json.JSONObject result = new org.json.JSONObject(raw);
        assertTrue(result.getJSONObject("flutter_upi").getBoolean("enabled"));
        assertEquals("example", result.getJSONObject("analytics").getJSONObject("lumberjack")
                .getString("sdk_identifier"));
        assertFalse(raw.contains("other"));
        assertEquals(cached, prefs.getString("rzp_config_json", null));
        prefs.edit().remove("rzp_config_json").commit();
        assertNull(call("settings", Map.of()));
    }

    @After public void tearDown() {
        bridge.dispose();
        OtpAssistWebView.release();
    }

    private UpiLoader loader() {
        return (UpiLoader) ShadowDialog.getLatestDialog();
    }

    private Button button(View view, String title) {
        if (view.getVisibility() != View.VISIBLE) return null;
        if (view instanceof Button && title.contentEquals(((Button) view).getText())) return (Button) view;
        if (view instanceof ViewGroup) {
            ViewGroup parent = (ViewGroup) view;
            for (int i = 0; i < parent.getChildCount(); i++) {
                Button match = button(parent.getChildAt(i), title);
                if (match != null) return match;
            }
        }
        return null;
    }

    private void tap(String title) {
        Button action = button(loader().getWindow().getDecorView(), title);
        assertNotNull(title, action);
        action.performClick();
    }

    private AlertDialog confirmation() {
        AlertDialog dialog = (AlertDialog) ShadowDialog.getLatestDialog();
        assertTrue(dialog.isShowing());
        assertEquals(Constants.BACK_ALERT_MESSAGE, shadowOf(dialog).getMessage().toString());
        assertEquals("No", dialog.getButton(AlertDialog.BUTTON_POSITIVE).getText().toString());
        assertEquals("Yes", dialog.getButton(AlertDialog.BUTTON_NEGATIVE).getText().toString());
        return dialog;
    }

    private void answer(int which) {
        AlertDialog dialog = confirmation();
        dialog.getButton(which).performClick();
        shadowOf(Looper.getMainLooper()).idle();
        assertFalse(dialog.isShowing());
    }

    @Test public void noKeepsTheLoaderWhileCheckingEvenWithoutTheAsset() throws Exception {
        assertEquals(true, call("show", Map.of("display_logo", false)));
        UpiLoader screen = loader();
        tap("Cancel");
        AlertDialog first = confirmation();
        call("checking", Map.of());
        assertSame(first, confirmation());
        answer(AlertDialog.BUTTON_POSITIVE);
        assertTrue(screen.isShowing());
        screen.onBackPressed();
        answer(AlertDialog.BUTTON_POSITIVE);
        assertTrue(screen.isShowing());
        verify(channel, never()).invokeMethod("signal", event("cancel"));
        call("dismiss", Map.of());
        assertFalse(screen.isShowing());
    }

    @Test public void terminalResultDismissesConfirmationAndIgnoresQueuedYes() throws Exception {
        assertEquals(true, call("show", Map.of()));
        UpiLoader screen = loader();
        tap("Cancel");
        AlertDialog alert = confirmation();
        screen.onBackPressed();
        assertSame(alert, confirmation());
        alert.getButton(AlertDialog.BUTTON_NEGATIVE).performClick();
        call("dismiss", Map.of());
        shadowOf(Looper.getMainLooper()).idle();
        assertFalse(alert.isShowing());
        assertFalse(screen.isShowing());
        verify(channel, never()).invokeMethod("signal", event("cancel"));
    }

    @Test public void detachClosesConfirmationWithoutCancelling() throws Exception {
        assertEquals(true, call("show", Map.of()));
        tap("Cancel");
        AlertDialog alert = confirmation();
        bridge.detach();
        assertFalse(alert.isShowing());
        verify(channel, never()).invokeMethod("signal", event("cancel"));
    }

    private Object call(String method, Map<String, ?> args) throws Exception {
        Map<String, Object> input = new HashMap<>(args);
        input.put("local_payment_id", id);
        CompletableFuture<Object> response = new CompletableFuture<>();
        bridge.onMethodCall(new MethodCall(method, input), new MethodChannel.Result() {
            @Override public void success(Object value) { response.complete(value); }
            @Override public void error(String code, String message, Object data) {
                response.completeExceptionally(new AssertionError(code));
            }
            @Override public void notImplemented() {
                response.completeExceptionally(new AssertionError(method));
            }
        });
        return response.get(3, TimeUnit.SECONDS);
    }

    private Map<String, String> event(String kind) {
        return Map.of("local_payment_id", id, "kind", kind);
    }

    private Object open(boolean checks, String url) throws Exception {
        return call("open", Map.of("app", APP, "app_checks", checks, "intent_url", url));
    }

    private int launch() throws Exception {
        assertEquals(true, call("show", Map.of("recovery", true)));
        assertEquals(true, open(false, LINK));
        var started = shadowOf(host).getNextStartedActivityForResult();
        assertEquals(Intent.ACTION_VIEW, started.intent.getAction());
        assertEquals(APP, started.intent.getPackage());
        assertEquals(LINK, started.intent.getDataString());
        return started.requestCode;
    }

    @Test public void resultAndResumeAfterRecreationNeverRelaunch() throws Exception {
        OtpAssistWebView.arm();
        int code = launch();
        assertFalse(OtpAssistWebView.isArmed());
        bridge.onActivityResumed(host);
        verify(channel, never()).invokeMethod("signal", event("resumed"));
        bridge.onActivityPaused(host);
        bridge.detach();
        host = Robolectric.buildActivity(Activity.class).setup().get();
        bridge.attach(host);
        verify(channel).invokeMethod("signal", event("paused"));
        verify(channel).invokeMethod("signal", event("destroyed"));
        verify(channel).invokeMethod("signal", event("recreated"));
        assertTrue(loader().isShowing());
        assertTrue(bridge.onActivityResult(code)); // Data and result code intentionally unused.
        verify(channel).invokeMethod("signal", event("result"));
        bridge.onActivityResumed(host);
        bridge.onActivityResumed(host);
        verify(channel).invokeMethod("signal", event("resumed"));
        assertFalse(bridge.onActivityResult(RazorpayPaymentActivity.RZP_REQUEST_CODE));
        assertEquals(false, open(false, LINK));
        assertNull(shadowOf(host).getNextStartedActivityForResult());
    }

    @Test public void recoveryOffStillAllowsConfirmedCancelAfterRecreation() throws Exception {
        assertEquals(true, call("show", Map.of("recovery", false)));
        assertEquals(true, open(false, LINK));
        int code = shadowOf(host).getNextStartedActivityForResult().requestCode;
        bridge.onActivityPaused(host);
        bridge.detach();
        host = Robolectric.buildActivity(Activity.class).setup().get();
        bridge.attach(host);
        bridge.onActivityResumed(host);
        verify(channel, never()).invokeMethod("signal", event("result"));
        verify(channel, never()).invokeMethod("signal", event("cancel"));
        assertNull(shadowOf(host).getNextStartedActivityForResult());

        UpiLoader waiting = loader();
        assertTrue(waiting.isShowing());
        tap("Cancel");
        verify(channel, never()).invokeMethod("signal", event("cancel"));
        answer(AlertDialog.BUTTON_NEGATIVE);
        verify(channel).invokeMethod("signal", event("cancel"));
        assertTrue(bridge.onActivityResult(code));
        verify(channel, never()).invokeMethod("signal", event("result"));
    }

    @Test public void recoveryOffForwardsRealResultAfterRecreation() throws Exception {
        assertEquals(true, call("show", Map.of("recovery", false)));
        assertEquals(true, open(false, LINK));
        int code = shadowOf(host).getNextStartedActivityForResult().requestCode;
        bridge.detach();
        host = Robolectric.buildActivity(Activity.class).setup().get();
        bridge.attach(host);
        assertTrue(bridge.onActivityResult(code));
        verify(channel).invokeMethod("signal", event("result"));
        verify(channel, never()).invokeMethod("signal", event("cancel"));
    }

    @Test public void missingResultThenStaleResultOnNextAttempt() throws Exception {
        int oldCode = launch();
        bridge.onActivityPaused(host);
        bridge.onActivityResumed(host);
        verify(channel).invokeMethod("signal", event("resumed"));
        call("dismiss", Map.of());
        id = "local456";
        int next = launch();
        assertNotEquals(oldCode, next);
        assertTrue(bridge.onActivityResult(oldCode));
        verify(channel, never()).invokeMethod("signal", event("result"));
        assertTrue(bridge.onActivityResult(next));
        verify(channel).invokeMethod("signal", event("result"));
    }

    @Test public void noLaunchForUnknownAppBadLinkOrMissingHandler() throws Exception {
        assertEquals(true, call("show", Map.of()));
        assertEquals(false, open(false, "https://pay?pa=test%40upi"));
        assertEquals(false, open(false, "upi://pay?tr=123"));
        assertEquals(false, call("open", Map.of("app", "example.unknown", "intent_url", LINK)));
        assertEquals(false, open(true, LINK));
        assertNull(shadowOf(host).getNextStartedActivityForResult());
    }

    @Test public void backRequiresConfirmationAndStopsLateLaunch() throws Exception {
        assertEquals(true, call("show", Map.of()));
        loader().onBackPressed();
        shadowOf(Looper.getMainLooper()).idle();
        verify(channel).invokeMethod("signal", event("back"));
        verify(channel, never()).invokeMethod("signal", event("cancel"));
        answer(AlertDialog.BUTTON_NEGATIVE);
        verify(channel).invokeMethod("signal", event("cancel"));
        assertEquals(false, open(false, LINK));
    }

    @Test public void activeNativeCheckoutBlocksNewRoute() throws Exception {
        checkout.result = mock(MethodChannel.Result.class);
        assertEquals(false, call("show", Map.of()));
        assertFalse(bridge.active());
    }

    private int dispatchCode;

    private Bundle replaceEngine(boolean enabled, boolean dispatch) throws Exception {
        assertEquals(true, call("show", Map.of("recovery", enabled)));
        if (dispatch) {
            assertEquals(true, call("open", Map.of("app", APP, "intent_url", LINK,
                    "session", Map.of("key_id", "rzp_test_demo"))));
            dispatchCode = shadowOf(host).getNextStartedActivityForResult().requestCode;
        }
        bridge.onActivityPaused(host);
        Bundle bundle = new Bundle();
        bridge.onSaveInstanceState(bundle);
        bridge.detach();
        bridge.dispose();
        bridge = new UpiBridge(RuntimeEnvironment.getApplication(), channel, checkout, recovery, "missing.html");
        host = Robolectric.buildActivity(Activity.class).setup().get();
        bridge.attach(host);
        bridge.onRestoreInstanceState(bundle);
        return bundle;
    }

    @Test public void newEngineResumesOnceWithoutActivityResult() throws Exception {
        Bundle bundle = replaceEngine(true, true);
        assertTrue(bridge.active());
        verifyNoInteractions(recovery);
        bridge.onActivityResumed(host);
        assertFalse(loader().isShowing());
        verifyNoInteractions(recovery);
        call("recoveryReady", Map.of());
        call("recoveryReady", Map.of());
        bridge.onActivityResumed(host);
        assertFalse(loader().isShowing());
        call("checking", Map.of());
        assertTrue(loader().isShowing());
        verify(recovery, times(1)).invokeMethod("restore",
                Map.of("key_id", "rzp_test_demo", "local_payment_id", id));
        assertNull(shadowOf(host).getNextStartedActivityForResult());
        assertEquals(false, open(false, LINK));
        call("dismiss", Map.of());
        bridge.onRestoreInstanceState(bundle);
        assertFalse(bridge.active());
    }

    @Test public void earlyResultBelongsToRestoredHandoff() throws Exception {
        replaceEngine(true, true);
        call("recoveryReady", Map.of());
        verifyNoInteractions(recovery);
        assertTrue(bridge.onActivityResult(dispatchCode));
        verify(channel, never()).invokeMethod("signal", event("result"));
        bridge.onActivityResumed(host);
        verify(recovery).invokeMethod("restore",
                Map.of("key_id", "rzp_test_demo", "local_payment_id", id));
        call("dismiss", Map.of());
    }

    @Test public void restoredCancelClosesDialogAndSignalsOnce() throws Exception {
        replaceEngine(true, true);
        bridge.onActivityResumed(host);
        call("recoveryReady", Map.of());
        call("checking", Map.of());
        UpiLoader loader = loader();
        tap("Cancel");
        verify(channel, never()).invokeMethod("signal", event("cancel"));
        answer(AlertDialog.BUTTON_NEGATIVE);
        assertFalse(loader.isShowing());
        bridge.onActivityResumed(host);
        assertTrue(bridge.onActivityResult(dispatchCode));
        verify(channel, times(1)).invokeMethod("signal", event("cancel"));
        verify(channel, never()).invokeMethod("signal", event("result"));
        call("dismiss", Map.of());
        assertFalse(bridge.active());
    }

    @Test public void noNewEngineRecoveryWhenSwitchedOff() throws Exception {
        replaceEngine(false, true);
        bridge.onActivityResumed(host);
        assertFalse(bridge.active());
        verifyNoInteractions(recovery);
    }

    @Test public void noNewEngineRecoveryBeforeDispatch() throws Exception {
        replaceEngine(true, false);
        bridge.onActivityResumed(host);
        assertFalse(bridge.active());
        verifyNoInteractions(recovery);
    }

    @Test public void preferencesCommitThenRemove() throws Exception {
        assertEquals(true, call("write", Map.of("key", "attempt", "value", "pay_123")));
        assertEquals("pay_123", call("read", Map.of("key", "attempt")));
        assertEquals(true, call("write", Map.of("key", "attempt")));
        assertNull(call("read", Map.of("key", "attempt")));
    }
}
