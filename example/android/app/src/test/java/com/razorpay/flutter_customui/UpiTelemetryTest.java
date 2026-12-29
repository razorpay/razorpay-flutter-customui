package com.razorpay.flutter_customui;

import static org.junit.Assert.*;
import static org.mockito.Mockito.*;

import android.app.Activity;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.os.Looper;
import com.razorpay.Razorpay;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.StandardMethodCodec;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;
import org.json.JSONObject;
import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.MockedConstruction;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.RuntimeEnvironment;
import org.robolectric.Shadows;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.annotation.Config;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = 34)
public class UpiTelemetryTest {
    private static final int UPI = 99;
    private static final String OPTIONS = "{\"key\":\"rzp_test_dummy\",\"method\":\"upi\","
            + "\"_[flow]\":\"intent\",\"upi_app_package_name\":\"test.bank\"}";
    private final List<Map<?, ?>> events = new ArrayList<>();
    private MockedConstruction<Razorpay> sdk;
    private SharedPreferences prefs;
    private CheckoutTelemetry channel;
    private ActivityController<RazorpayPaymentActivity> checkout;

    private BinaryMessenger messenger;

    @Before public void setUp() throws Exception {
        sdk = mockConstruction(Razorpay.class);
        var context = RuntimeEnvironment.getApplication();
        prefs = CheckoutTelemetry.sdk(context);
        prefs.edit().clear().commit();
        messenger = mock(BinaryMessenger.class);
        doAnswer(invocation -> {
            ByteBuffer bytes = invocation.getArgument(1);
            bytes.flip();
            events.add((Map<?, ?>) StandardMethodCodec.INSTANCE.decodeMethodCall(bytes).arguments);
            return null;
        }).when(messenger).send(anyString(), any(ByteBuffer.class), isNull());
        channel = new CheckoutTelemetry(context, messenger);
        channel.begin("trace", "checkout", new JSONObject(OPTIONS));
        Intent intent = new Intent(context, RazorpayPaymentActivity.class)
                .putExtra(Constants.OPTIONS, OPTIONS).putExtra(CheckoutTelemetry.ARG, "trace");
        checkout = Robolectric.buildActivity(RazorpayPaymentActivity.class, intent).setup();
    }

    @After public void tearDown() {
        channel.dispose();
        sdk.close();
    }

    private Razorpay current() {
        return sdk.constructed().get(sdk.constructed().size() - 1);
    }

    private void dispatch() {
        checkout.get().startActivityForResult(new Intent(Intent.ACTION_VIEW,
                Uri.parse("upi://pay?pa=private@bank")).setPackage("test.bank"), UPI);
    }

    private void launch() {
        prefs.edit().putString("razorpay_payment_id", "pay_current").commit();
        dispatch();
    }

    private void disable() {
        prefs.edit().putString("rzp_config_json",
                "{\"flutter_customui\":{\"force_backend_polling\":false}}").commit();
    }

    private void waitForResult() {
        Shadows.shadowOf(Looper.getMainLooper()).idleFor(UpiReturn.GRACE_MS + 10, TimeUnit.MILLISECONDS);
    }

    private Map<?, ?> event(String stage) {
        return events.stream().filter(e -> stage.equals(e.get("stage"))).findFirst()
                .orElseThrow(() -> new AssertionError(stage + " missing from " + events));
    }

    @Test public void resultClassifiedBeforeDefaultRecoveryWithoutRawData() {
        launch();
        Intent data = new Intent().putExtra("response", "Status=SUCCESS&txnId=privateReference");
        checkout.get().onActivityResult(UPI, Activity.RESULT_OK, data);
        verify(current()).onActivityResult(UPI, Activity.RESULT_OK, null, true);
        assertEquals(true, event("launch_requested").get("intent_url_present"));
        assertEquals("test.bank", event("launch_requested").get("target_package"));
        assertEquals("success", event("activity_result_received").get("response_classification"));
        assertTrue(events.indexOf(event("activity_result_received")) < events.indexOf(event("recovery")));
        assertEquals(true, event("recovery").get("response_modified"));
        assertFalse(events.toString().contains("private"));
        assertTrue(data.getStringExtra("response").contains("privateReference"));
    }

    @Test public void nullIntentStillRequestsVerification() {
        launch();
        checkout.get().onActivityResult(UPI, Activity.RESULT_CANCELED, null);
        verify(current()).onActivityResult(UPI, Activity.RESULT_CANCELED, null, true);
        assertEquals("null_intent", event("activity_result_received").get("response_classification"));
    }

    @Test public void emptyResponseBeforeGraceEndsWins() {
        launch();
        checkout.pause().resume();
        checkout.get().onActivityResult(UPI, Activity.RESULT_OK, new Intent().putExtra("response", ""));
        waitForResult();
        verify(current()).onActivityResult(UPI, Activity.RESULT_OK, null, true);
        verify(current(), never()).onActivityResult(UPI, Activity.RESULT_CANCELED, null, true);
        assertEquals("empty_response", event("activity_result_received").get("response_classification"));
    }

    @Test public void missingThenLateResultDoesNotDoubleForward() {
        launch();
        checkout.pause().resume();
        waitForResult();
        checkout.get().onActivityResult(UPI, Activity.RESULT_OK, new Intent());
        verify(current()).onActivityResult(UPI, Activity.RESULT_CANCELED, null, true);
        verify(current(), never()).onActivityResult(eq(UPI), eq(Activity.RESULT_OK), any(), anyBoolean());
        verify(current(), never()).onActivityResult(anyInt(), anyInt(), any());
        event("foreground_without_result");
        event("late_result");
    }

    @Test public void recreatedCheckoutRestoresHandoffWithoutResubmitting() throws Exception {
        launch();
        checkout.recreate();
        waitForResult();
        verify(current(), never()).submit(any(JSONObject.class), any(RazorpayPaymentActivity.class));
        verify(current()).onActivityResult(UPI, Activity.RESULT_CANCELED, null, true);
        event("recreated");
    }

    @Test public void switchOffPreservesOriginalResultAndStillLogs() {
        launch();
        disable();
        checkout.pause().resume();
        waitForResult();
        Intent data = new Intent().putExtra("response", "Status=FAILURE");
        checkout.get().onActivityResult(UPI, Activity.RESULT_OK, data);
        verify(current(), never()).onActivityResult(anyInt(), anyInt(), any(), anyBoolean());
        verify(current()).onActivityResult(UPI, Activity.RESULT_OK, data);
        assertEquals(false, event("original").get("response_modified"));
        assertEquals("failure", event("activity_result_received").get("response_classification"));
    }

    @Test public void malformedConfigDefaultsOn() {
        prefs.edit().putString("rzp_config_json", "bad").commit();
        assertTrue(CheckoutTelemetry.forcePolling(checkout.get()));
    }

    @Test public void absentPaymentDoesNotForcePolling() {
        dispatch();
        checkout.get().onActivityResult(UPI, Activity.RESULT_CANCELED, null);
        verify(current()).onActivityResult(UPI, Activity.RESULT_CANCELED, null);
    }

    @Test public void changedPaymentAndOtherRequestsAreNeverForced() {
        launch();
        prefs.edit().putString("razorpay_payment_id", "pay_other").commit();
        checkout.get().onActivityResult(45, Activity.RESULT_OK, null);
        checkout.get().onActivityResult(UPI, Activity.RESULT_OK, null);
        verify(current()).onActivityResult(45, Activity.RESULT_OK, null);
        verify(current(), never()).onActivityResult(UPI, Activity.RESULT_OK, null);
        event("payment_changed");
        assertTrue(checkout.get().isFinishing());
        verify(current(), never()).onActivityResult(anyInt(), anyInt(), any(), anyBoolean());
    }

    @Test public void foregroundAloneCannotPollAndRecurringIsExcluded() throws Exception {
        checkout.pause().resume();
        waitForResult();
        verify(current(), never()).onActivityResult(anyInt(), anyInt(), any(), anyBoolean());
        assertFalse(UpiReturn.regular(new JSONObject(OPTIONS).put("recurring", 1)));
        assertFalse(UpiReturn.regular(new JSONObject(OPTIONS).put("_[flow]", "collect")));
    }

    @Test public void originalRecreationFallbackStillRunsWithSwitchOff() {
        launch();
        disable();
        checkout.recreate();
        checkout.get().onActivityResult(UPI, Activity.RESULT_CANCELED, null);
        verify(current()).onActivityResult(UPI, Activity.RESULT_CANCELED, null, true);
        assertEquals(false, event("recovery").get("response_modified"));
    }

    @Test public void failedVerificationRequestReturnsErrorOnce() {
        launch();
        doThrow(new IllegalStateException()).when(current())
                .onActivityResult(UPI, Activity.RESULT_OK, null, true);
        checkout.get().onActivityResult(UPI, Activity.RESULT_OK, new Intent());
        event("polling_request_failed");
        assertTrue(checkout.get().isFinishing());
        assertFalse(Shadows.shadowOf(checkout.get()).getResultIntent().getBooleanExtra(Constants.IS_SUCCESS, true));
        verify(current(), never()).onActivityResult(anyInt(), anyInt(), any());
    }

    @Test public void failedLaunchDoesNotStartPollingAndNeverLogsMessage() throws Exception {
        UpiReturn handler = new UpiReturn(checkout.get(), current(), "trace", new JSONObject(OPTIONS), null);
        prefs.edit().putString("razorpay_payment_id", "pay_new").commit();
        handler.launching(new Intent(Intent.ACTION_VIEW));
        handler.launchFailed(new android.content.ActivityNotFoundException("private"));
        handler.pause();
        handler.resume();
        waitForResult();
        assertEquals("activity_not_found", event("dispatch_failed").get("exception_type"));
        assertFalse(events.toString().contains("private"));
        verify(current(), never()).onActivityResult(anyInt(), anyInt(), any(), anyBoolean());
    }

    @Test public void cancelDialogDistinguishesDismissalAndConfirmation() {
        checkout.get().onBackPressed();
        Shadows.shadowOf(Looper.getMainLooper()).idle();
        event("dialog_shown");
        org.robolectric.shadows.ShadowAlertDialog.getLatestAlertDialog().cancel();
        Shadows.shadowOf(Looper.getMainLooper()).idle();
        event("dialog_dismissed");
        verify(current(), never()).onBackPressed();
        checkout.get().onBackPressed();
        org.robolectric.shadows.ShadowAlertDialog.getLatestAlertDialog()
                .getButton(android.app.AlertDialog.BUTTON_NEGATIVE).performClick();
        Shadows.shadowOf(Looper.getMainLooper()).idle();
        event("cancel_confirmed");
        verify(current()).onBackPressed();
    }

    @Test public void httpErrorsOnlyReportTheMainFrameAndSafeHost() {
        var client = new CheckoutWebViewClient(current(), "trace");
        var request = mock(android.webkit.WebResourceRequest.class);
        var response = mock(android.webkit.WebResourceResponse.class);
        when(request.getUrl()).thenReturn(Uri.parse("https://api.razorpay.com/path?token=private"));
        when(response.getStatusCode()).thenReturn(503);
        client.onReceivedHttpError(null, request, response);
        when(request.isForMainFrame()).thenReturn(true);
        client.onReceivedHttpError(null, request, response);
        assertEquals(1, events.stream().filter(e -> "http_error".equals(e.get("stage"))).count());
        assertEquals(503, event("http_error").get("http_status"));
        assertEquals("api.razorpay.com", event("http_error").get("hostname"));
        assertFalse(events.toString().contains("private"));
    }

    @Test public void noBackgroundObservationAloneNeverPolls() {
        launch();
        Shadows.shadowOf(Looper.getMainLooper()).idleFor(4, TimeUnit.SECONDS);
        event("no_background_observed");
        verify(current(), never()).onActivityResult(anyInt(), anyInt(), any(), anyBoolean());
    }

    private void flushDisk() throws Exception {
        CheckoutTelemetry.disk.submit(() -> {}).get(3, TimeUnit.SECONDS);
        Shadows.shadowOf(Looper.getMainLooper()).idle();
    }

    @Test public void replaysOnlyUnpersistedSignalsForTheSameMerchant() throws Exception {
        channel.event("flutter.checkout.lifecycle", "old_signal");
        Map<?, ?> saved = event("old_signal");
        String rows = new org.json.JSONArray().put(new JSONObject().put("local_payment_id", "trace")
                .put("event_id", saved.get("eventId"))).toString();
        channel.onMethodCall(new io.flutter.plugin.common.MethodCall("write", Map.of(
                "key", "upi.wrapper.events.android.rzp_test_dummy", "value", rows)),
                mock(io.flutter.plugin.common.MethodChannel.Result.class));
        flushDisk();
        channel.dispose();
        Object detached = event("engine_detached").get("eventId");
        events.clear();
        CheckoutTelemetry.emit("trace", "flutter.upi.recovery", "polling_requested", "payment_id", "pay_current");
        channel = new CheckoutTelemetry(RuntimeEnvironment.getApplication(), messenger);
        channel.onMethodCall(new io.flutter.plugin.common.MethodCall("listen", Map.of("key", "rzp_test_other")),
                mock(io.flutter.plugin.common.MethodChannel.Result.class));
        assertTrue(events.isEmpty());
        channel.onMethodCall(new io.flutter.plugin.common.MethodCall("listen", Map.of("key", "rzp_test_dummy")),
                mock(io.flutter.plugin.common.MethodChannel.Result.class));
        assertFalse(events.stream().anyMatch(e -> "old_signal".equals(e.get("stage"))));
        assertEquals(detached, event("engine_detached").get("eventId"));
        assertEquals(true, event("engine_detached").get("replay"));
        assertEquals("pay_current", event("polling_requested").get("payment_id"));
        assertEquals("checkout", event("polling_requested").get("checkout"));
        assertEquals((int) event("engine_detached").get("sequence")+1, event("polling_requested").get("sequence"));
    }

    @Test public void completionWithoutEngineClearsOnlyMatchingCheckpoint() throws Exception {
        var storage = RuntimeEnvironment.getApplication().getSharedPreferences("razorpay_flutter_telemetry", 0);
        String key = "active.android.rzp_test_dummy";
        prefs.edit().putString("rzp_config_json", new JSONObject().put("analytics",
                new JSONObject().put("lumberjack", new JSONObject().put("key", "dummy")
                        .put("sdk_identifier", "wrapper"))).toString()).commit();
        channel.dispose();
        flushDisk();
        assertEquals("trace", new JSONObject(storage.getString(key, "")).getString("attempt"));
        CheckoutTelemetry.emit("trace", "flutter.checkout.callback", "sdk_error");
        CheckoutTelemetry.emit("trace", "flutter.checkout.lifecycle", "destroyed");
        flushDisk();
        assertFalse(storage.contains(key));
        channel.begin("second", "checkout", new JSONObject(OPTIONS));
        channel.event("flutter.checkout.lifecycle", "created");
        flushDisk();
        channel.begin("third", "checkout", new JSONObject(OPTIONS));
        channel.event("flutter.checkout.lifecycle", "created");
        CheckoutTelemetry.emit("second", "flutter.checkout.callback", "sdk_success");
        flushDisk();
        assertEquals("third", new JSONObject(storage.getString(key, "")).getString("attempt"));
    }
}
