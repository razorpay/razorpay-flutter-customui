package com.razorpay.flutter_customui;

import static org.junit.Assert.*;
import static org.mockito.Mockito.*;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.view.ViewGroup;
import android.webkit.WebView;
import com.razorpay.OtpAssist;
import com.razorpay.PaymentData;
import com.razorpay.Razorpay;
import com.razorpay.PaymentResultWithDataListener;
import com.razorpay.razorpay_flutter_otp_assist.OtpAssistWebView;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel.Result;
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
public class OtpLifecycleTest {
    private MockedConstruction<Razorpay> sdk;
    private final OtpAssist assist = mock(OtpAssist.class);

    @Before public void setUp() {
        OtpAssistWebView.release();
        sdk = mockConstruction(Razorpay.class, (rzp, context) -> rzp.otpAssist = assist);
    }

    @After public void tearDown() {
        OtpAssistWebView.release();
        sdk.close();
    }

    private ActivityController<RazorpayPaymentActivity> open() {
        Intent intent = new Intent(RuntimeEnvironment.getApplication(), RazorpayPaymentActivity.class);
        intent.putExtra(Constants.OPTIONS, "{\"key\":\"rzp_test_dummy\",\"method\":\"card\"}");
        return Robolectric.buildActivity(RazorpayPaymentActivity.class, intent).setup();
    }

    @Test public void failedAssistStillSubmits() throws Exception {
        doThrow(new IllegalStateException()).when(assist).startSmsListener(any(WebView.class));
        OtpAssistWebView.arm();
        var checkout = open();
        verify(sdk.constructed().get(0)).submit(any(JSONObject.class), same(checkout.get()));
        assertFalse(checkout.get().isFinishing());
    }

    @Test public void unarmedRetry() throws Exception {
        OtpAssistWebView.arm();
        open().pause().stop().destroy();
        var retry = open();
        verify(assist, times(1)).startSmsListener(any(WebView.class));
        verify(assist).reset();
        verify(sdk.constructed().get(1)).submit(any(JSONObject.class), same(retry.get()));
    }

    @Test public void validationDisarms() {
        OtpAssistWebView.arm();
        Result reply = mock(Result.class);
        new RazorpayPlugin().onMethodCall(new MethodCall("disarmOtpAssist", null), reply);
        verify(reply).success(null);
        assertFalse(OtpAssistWebView.isArmed());
        open();
        verifyNoInteractions(assist);
    }

    @Test public void cancellationLeavesCheckoutOpen() {
        OtpAssistWebView.arm();
        var checkout = open();
        checkout.get().onActivityResult(990, Activity.RESULT_CANCELED, null);
        verify(assist).onActivityResultReceived(990, Activity.RESULT_CANCELED, null);
        assertFalse(checkout.get().isFinishing());
        checkout.get().onActivityResult(42, Activity.RESULT_CANCELED, null);
        verify(sdk.constructed().get(0)).onActivityResult(42, Activity.RESULT_CANCELED, null);
    }

    private WebView webView(Activity activity) {
        ViewGroup content = activity.findViewById(android.R.id.content);
        return (WebView) content.getChildAt(0);
    }

    @Test public void noRestorablePageReportsUnknownStatusWithoutReplay() throws Exception {
        var checkout = open();
        Bundle state = new Bundle();
        checkout.pause().saveInstanceState(state).stop().destroy();
        var restored = Robolectric.buildActivity(RazorpayPaymentActivity.class).create(state);
        assertTrue(restored.get().isFinishing());
        Intent result = Shadows.shadowOf(restored.get()).getResultIntent();
        assertFalse(result.getBooleanExtra(Constants.IS_SUCCESS, true));
        assertTrue(result.getStringExtra(Constants.ERROR_MESSAGE).contains("Check payment status"));
        verify(sdk.constructed().get(1), never()).submit(
            any(JSONObject.class), any(PaymentResultWithDataListener.class));
    }

    @Test public void recreationRestoresBankPageWithoutSubmittingAgain() throws Exception {
        OtpAssistWebView.arm();
        var checkout = open();
        WebView original = webView(checkout.get());
        Shadows.shadowOf(original).pushEntryToHistory("https://bank.example/otp");
        checkout.recreate();
        assertFalse(checkout.get().isFinishing());
        WebView restored = webView(checkout.get());
        assertEquals("https://bank.example/otp", restored.getUrl());
        verify(sdk.constructed().get(1), never()).submit(
            any(JSONObject.class), any(PaymentResultWithDataListener.class));
        checkout.get().onActivityResult(990, Activity.RESULT_CANCELED, null);
        assertFalse(checkout.get().isFinishing());
        assertEquals("https://bank.example/otp", restored.getUrl());
        verify(assist, times(1)).startSmsListener(any(WebView.class));
        checkout.get().onPaymentSuccess("pay_test", new PaymentData());
        Intent result = Shadows.shadowOf(checkout.get()).getResultIntent();
        assertEquals("pay_test", result.getStringExtra(Constants.PAYMENT_ID));
    }

    @Test public void neverRestoresInlinePaymentForm() throws Exception {
        var checkout = open();
        Shadows.shadowOf(webView(checkout.get())).pushEntryToHistory("data:text/html,form");
        checkout.recreate();
        assertTrue(checkout.get().isFinishing());
        verify(sdk.constructed().get(1), never()).submit(
            any(JSONObject.class), any(PaymentResultWithDataListener.class));
    }

    @Test public void externalPaymentStillResumesThroughActivityResult() throws Exception {
        Intent intent = new Intent(RuntimeEnvironment.getApplication(), RazorpayPaymentActivity.class);
        intent.putExtra(Constants.OPTIONS, "{\"key\":\"rzp_test_dummy\",\"method\":\"upi\"}");
        var checkout = Robolectric.buildActivity(RazorpayPaymentActivity.class, intent).setup();
        checkout.recreate();
        checkout.recreate();
        assertFalse(checkout.get().isFinishing());
        checkout.get().onActivityResult(123, Activity.RESULT_OK, null);
        Razorpay resumed = sdk.constructed().get(2);
        verify(resumed, never()).submit(any(JSONObject.class), any(PaymentResultWithDataListener.class));
        verify(resumed).onActivityResult(123, Activity.RESULT_OK, null, true);
    }

    @Test public void oldActivityCannotClearNextRequest() {
        OtpAssistWebView.arm();
        var first = open();
        OtpAssistWebView.arm();
        first.pause().stop().destroy();
        assertTrue(OtpAssistWebView.isArmed());
    }

    @Test public void oldActivityCannotClearNextSession() {
        OtpAssistWebView.arm();
        var first = open();
        OtpAssistWebView.arm();
        var second = open();
        first.pause().stop().destroy();
        second.get().onActivityResult(990, Activity.RESULT_CANCELED, null);
        verify(assist).onActivityResultReceived(990, Activity.RESULT_CANCELED, null);
    }

    @Test public void missingActivityResultDoesNotBlockNextPayment() {
        Activity host = Robolectric.buildActivity(Activity.class).setup().get();
        RazorpayDelegate delegate = new RazorpayDelegate(host);
        Result original = mock(Result.class);
        delegate.submit(new JSONObject(), original);
        delegate.onActivityResult(RazorpayPaymentActivity.RZP_REQUEST_CODE, Activity.RESULT_CANCELED, null);
        verify(original).success(anyMap());
        Result retry = mock(Result.class);
        delegate.submit(new JSONObject(), retry);
        delegate.onPaymentSuccess("pay_retry", new JSONObject());
        verify(retry).success(anyMap());
    }

    @Test public void duplicateSubmitAndHostRecreationPreserveOriginalResult() {
        Activity host = Robolectric.buildActivity(Activity.class).setup().get();
        RazorpayDelegate.Checkout checkout = new RazorpayDelegate.Checkout();
        RazorpayDelegate first = new RazorpayDelegate(host, checkout);
        Result original = mock(Result.class);
        Result duplicate = mock(Result.class);
        first.submit(new JSONObject(), original);
        first.submit(new JSONObject(), duplicate);
        verify(duplicate).success(null);
        verifyNoInteractions(original);
        RazorpayDelegate reattached = new RazorpayDelegate(host, checkout);
        reattached.onPaymentSuccess("pay_test", new JSONObject());
        verify(original).success(anyMap());
        verifyNoMoreInteractions(duplicate);
    }
}
