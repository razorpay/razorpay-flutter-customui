package com.razorpay.flutter_customui;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.DialogInterface;
import android.content.Intent;
import android.os.Bundle;
import android.util.Log;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.WebBackForwardList;
import android.webkit.WebHistoryItem;
import android.webkit.WebView;
import android.widget.RelativeLayout;
import androidx.core.graphics.Insets;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowInsetsCompat;
import com.razorpay.PaymentData;
import com.razorpay.PaymentResultWithDataListener;
import com.razorpay.Razorpay;
import com.razorpay.RazorpayWebChromeClient;
import com.razorpay.RazorpayWebViewClient;
import org.json.JSONObject;

public class RazorpayPaymentActivity
    extends Activity
    implements PaymentResultWithDataListener
{

    private Razorpay razorpay;
    private WebView webview;
    private UpiReturn upi;
    private String trace;
    private boolean callbackSent;
    private static final String CANCEL = "flutter.checkout.cancel";
    private static final String CALLBACK = "flutter.checkout.callback";
    private static final String TAG =
        RazorpayPaymentActivity.class.getSimpleName();
    private JSONObject payload;
    private boolean paymentSubmitted;
    private boolean paymentAlreadySubmitted;
    private String key;
    public static final int RZP_REQUEST_CODE = 62442;
    public static final int RZP_RESULT_CODE = 62443;
    public static final int RZP_USER_BACK_PRESSED_ERROR_CODE = 5;
    public static final int RZP_UNKNOWN_ERROR_CODE = 6;

    @Override
    public void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        Log.d("flutter","onCreate triggered");
        if (savedInstanceState != null) {
            String optionsString = savedInstanceState.getString(
                Constants.OPTIONS
            );
            if (optionsString != null) {
                try {
                    payload = new JSONObject(optionsString);
                } catch (Exception e) {
                    Log.e(TAG, "Error parsing saved state", e);
                }
            }
        }

        if (payload == null) {
            Bundle extras = this.getIntent().getExtras();
            if (extras == null) {
                returnErrorCallback(
                    RZP_UNKNOWN_ERROR_CODE,
                    "Payment options missing.",
                    new PaymentData()
                );
                return;
            }
            String optionsString = extras.getString(Constants.OPTIONS);
            try {
                payload = new JSONObject(optionsString);
            } catch (Exception e) {
                Log.e(TAG, "Error parsing options", e);
                returnErrorCallback(
                    RZP_UNKNOWN_ERROR_CODE,
                    "Invalid payment options.",
                    new PaymentData()
                );
                return;
            }
        }

        paymentAlreadySubmitted =
            savedInstanceState != null &&
            savedInstanceState.getBoolean("paymentSubmitted", false);
        paymentSubmitted = paymentAlreadySubmitted;
        key = getAndRemoveKeyFromOptions(payload);
        if (key == null && savedInstanceState != null) {
            key = savedInstanceState.getString(Constants.KEY_ID);
        }
        initRazorpay();
        trace = getIntent().getStringExtra(CheckoutTelemetry.ARG);
        if (UpiReturn.regular(payload)) {
            upi = new UpiReturn(this, razorpay, trace, payload, savedInstanceState);
        }
        try {
            createWebView();
            if (trace != null) razorpay.setWebviewClient(new CheckoutWebViewClient(razorpay, trace));
        } catch (RuntimeException error) {
            CheckoutTelemetry.emit(trace, "flutter.checkout.webview_error", "creation_failed");
            throw error;
        }
        if (paymentAlreadySubmitted) {
            // External payment apps resume via onActivityResult. Never resubmit
            // an existing transaction or consume a new OTP request on recreation.
            if (isCardPayment() && !restoreCardPage()) {
                returnErrorCallback(
                    RZP_UNKNOWN_ERROR_CODE,
                    "Checkout could not be restored. Check payment status before retrying.",
                    new PaymentData()
                );
            }
            return;
        }
        OtpAssistBridge.attach(this, razorpay, webview);
        sendRequest();
    }

    @Override
    protected void onSaveInstanceState(Bundle outState) {
        Log.d("flutter","onSaveInstanceState triggered");
        super.onSaveInstanceState(outState);
        if (upi != null) upi.save(outState);
        outState.putString(Constants.KEY_ID, key);
        if (paymentSubmitted && isCardPayment()) {
            // No card number or CVV is needed to resume an existing page.
            outState.putString(Constants.OPTIONS, "{\"method\":\"card\"}");
        } else if (payload != null) {
            outState.putString(Constants.OPTIONS, payload.toString());
        }
        outState.putBoolean("paymentSubmitted", paymentSubmitted);
    }

    private boolean isCardPayment() {
        return payload != null && "card".equalsIgnoreCase(payload.optString("method"));
    }

    @Override
    public Object onRetainNonConfigurationInstance() {
        // Keep navigation history in memory only. Never retain an Activity or
        // WebView, or write bank pages to Android's persisted instance state.
        if (!paymentSubmitted || !isCardPayment() || webview == null) return null;
        Bundle history = new Bundle();
        try {
            WebBackForwardList pages = webview.saveState(history);
            WebHistoryItem current = pages == null ? null : pages.getCurrentItem();
            // Never restore the SDK's initial auto-posting HTML document.
            if (current == null || current.getUrl() == null ||
                !current.getUrl().startsWith("https://") ||
                (current.getOriginalUrl() != null && current.getOriginalUrl().startsWith("data:"))) {
                return null;
            }
            return history;
        } catch (RuntimeException e) {
            return null;
        }
    }

    private boolean restoreCardPage() {
        Object history = getLastNonConfigurationInstance();
        if (!(history instanceof Bundle)) return false;
        try {
            // The SDK normally installs these clients during submit().
            webview.setWebViewClient(new RazorpayWebViewClient(razorpay));
            webview.setWebChromeClient(new RazorpayWebChromeClient(razorpay));
            return webview.restoreState((Bundle) history) != null;
        } catch (RuntimeException e) {
            return false;
        }
    }

    private String getAndRemoveKeyFromOptions(JSONObject payload) {
        try {
            if (payload.has(Constants.KEY_ID)) {
                String key = payload.getString(Constants.KEY_ID);
                payload.remove(Constants.KEY_ID);
                return key;
            }
        } catch (Exception e) {}
        return null;
    }

    private void initRazorpay() {
        if (key == null) {
            razorpay = new Razorpay(this);
        } else {
            razorpay = new Razorpay(this, key);
        }
    }

    private void createWebView() {
        /**
         * Creating webview and adding it to rootview
         */
        ViewGroup rootview = (ViewGroup) this.findViewById(
            android.R.id.content
        );
        webview = new WebView(this);
        webview.setScrollContainer(false);
        RelativeLayout.LayoutParams params = new RelativeLayout.LayoutParams(
            RelativeLayout.LayoutParams.FILL_PARENT,
            RelativeLayout.LayoutParams.FILL_PARENT
        );
        webview.setLayoutParams(params);
        rootview.addView(webview);
        razorpay.setWebView(webview);
        fitContentToSystemBars(rootview);
    }

    /**
     * Keeps checkout inside the area not covered by the status bar, navigation bar or keyboard.
     * On Android 15+ apps targeting SDK 35+ are drawn edge-to-edge, so without this the WebView
     * and the SDK's UPI sheets (added to the same content view) end up behind the navigation bar.
     * Insets come from the system, so this works for any navigation bar size or mode.
     */
    private void fitContentToSystemBars(View content) {
        ViewCompat.setOnApplyWindowInsetsListener(content, (view, insets) -> {
            Insets bars = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() | WindowInsetsCompat.Type.displayCutout()
            );
            Insets ime = insets.getInsets(WindowInsetsCompat.Type.ime());
            view.setPadding(bars.left, bars.top, bars.right, Math.max(bars.bottom, ime.bottom));
            return WindowInsetsCompat.CONSUMED;
        });
        ViewCompat.requestApplyInsets(content);
    }

    private void sendRequest() {
        paymentSubmitted = true;
        try {
            razorpay.submit(payload, RazorpayPaymentActivity.this);
        } catch (Exception e) {
            Log.e(TAG, "Failed to submit.", e);
            returnErrorCallback(
                RZP_UNKNOWN_ERROR_CODE,
                "Failed to submit.",
                new PaymentData()
            );
        }
    }

    @Override
    public void onBackPressed() {
        CheckoutTelemetry.emit(trace, CANCEL, "back_requested");
        final long shown = android.os.SystemClock.elapsedRealtime();
        AlertDialog dialog = new AlertDialog.Builder(this)
            .setMessage(Constants.BACK_ALERT_MESSAGE)
            .setPositiveButton(
                "No",
                new DialogInterface.OnClickListener() {
                    public void onClick(DialogInterface arg0, int arg1) {
                        CheckoutTelemetry.emit(trace, CANCEL, "cancel_declined", "dialog_duration_ms",
                                android.os.SystemClock.elapsedRealtime() - shown);
                    }
                }
            )
            .setNegativeButton(
                "Yes",
                new DialogInterface.OnClickListener() {
                    public void onClick(DialogInterface arg0, int arg1) {
                        CheckoutTelemetry.emit(trace, CANCEL, "cancel_confirmed", "dialog_duration_ms",
                                android.os.SystemClock.elapsedRealtime() - shown);
                        if (upi != null) upi.complete("cancelled");
                        if (razorpay != null) {
                            razorpay.onBackPressed();
                        } else {
                            returnErrorCallback(
                                RZP_USER_BACK_PRESSED_ERROR_CODE,
                                "User pressed back button",
                                new PaymentData()
                            );
                        }
                    }
                }
            )
            .setOnCancelListener(d -> CheckoutTelemetry.emit(trace, CANCEL, "dialog_dismissed"))
            .create();
        dialog.setOnShowListener(d -> CheckoutTelemetry.emit(trace, CANCEL, "dialog_shown"));
        dialog.show();
    }

    @Override public void startActivityForResult(Intent intent, int requestCode, Bundle options) {
        if (upi == null || requestCode != UpiReturn.REQUEST || intent == null) {
            super.startActivityForResult(intent, requestCode, options);
            return;
        }
        upi.launching(intent);
        try {
            super.startActivityForResult(intent, requestCode, options);
        } catch (RuntimeException error) {
            upi.launchFailed(error);
            throw error;
        }
        upi.launched();
    }

    @Override protected void onPause() {
        if (upi != null) upi.pause();
        super.onPause();
    }

    @Override protected void onResume() {
        super.onResume();
        if (upi != null) upi.resume();
    }

    @Override protected void onStop() {
        if (upi != null) upi.lifecycle("stopped");
        super.onStop();
    }

    /* callback for permission requested from android */
    @Override
    public void onRequestPermissionsResult(
        int requestCode,
        String[] permissions,
        int[] grantResults
    ) {
        if (razorpay != null) {
            razorpay.onRequestPermissionsResult(
                requestCode,
                permissions,
                grantResults
            );
        }
    }

    @Override
    protected void onActivityResult(
        int requestCode,
        int resultCode,
        Intent data
    ) {
        super.onActivityResult(requestCode, resultCode, data);
        // SMS consent result (incl. cancellation with null data) goes to the OTP Assist session.
        if (OtpAssistBridge.onActivityResult(this, requestCode, resultCode, data)) {
            return;
        }
        if (razorpay != null) {
            if (upi != null && requestCode == UpiReturn.REQUEST) {
                upi.receive(resultCode, data);
                return;
            }
            if (paymentAlreadySubmitted && data == null) {
                try {
                    java.lang.reflect.Method m = razorpay.getClass().getMethod(
                        "onActivityResult", int.class, int.class, Intent.class, boolean.class
                    );
                    m.invoke(razorpay, requestCode, resultCode, data, true);
                } catch (NoSuchMethodException e) {
                    razorpay.onActivityResult(requestCode, resultCode, data);
                } catch (Exception e) {
                    Log.e(TAG, "Reflection call to onActivityResult failed", e);
                    razorpay.onActivityResult(requestCode, resultCode, data);
                }
            } else {
                razorpay.onActivityResult(requestCode, resultCode, data);
            }
        }
    }

    @Override
    public void onPaymentSuccess(
        String razorpayPaymentId,
        PaymentData paymentData
    ) {
        if (upi != null) upi.complete("success");
        CheckoutTelemetry.emit(trace, CALLBACK, "sdk_success", "payment_id", razorpayPaymentId);
        returnSuccessCallback(razorpayPaymentId, paymentData);
    }

    @Override
    public void onPaymentError(
        int errorCode,
        String errorDescription,
        PaymentData paymentData
    ) {
        if (upi != null) upi.complete("error");
        CheckoutTelemetry.emit(trace, CALLBACK, "sdk_error", "error_code", errorCode);
        returnErrorCallback(errorCode, errorDescription, paymentData);
    }

    private void returnSuccessCallback(
        String razorpayPaymentId,
        PaymentData paymentData
    ) {
        if (alreadyFinished()) return;
        Intent returnIntent = new Intent();
        returnIntent.putExtra(Constants.IS_SUCCESS, true);
        returnIntent.putExtra(Constants.PAYMENT_ID, razorpayPaymentId);
        returnIntent.putExtra(
            Constants.PAYMENT_DATA,
            paymentData.getData().toString()
        );
        if (trace != null) returnIntent.putExtra(CheckoutTelemetry.ARG, trace);
        this.setResult(RZP_RESULT_CODE, returnIntent);
        this.finish();
    }

    private void returnErrorCallback(
        int errorCode,
        String errorDescription,
        PaymentData paymentData
    ) {
        if (alreadyFinished()) return;
        Intent returnIntent = new Intent();
        returnIntent.putExtra(Constants.IS_SUCCESS, false);
        returnIntent.putExtra(Constants.ERROR_CODE, errorCode);
        returnIntent.putExtra(Constants.ERROR_MESSAGE, errorDescription);
        returnIntent.putExtra(
            Constants.PAYMENT_DATA,
            paymentData.getData().toString()
        );
        if (trace != null) returnIntent.putExtra(CheckoutTelemetry.ARG, trace);
        this.setResult(RZP_RESULT_CODE, returnIntent);
        this.finish();
    }

    private boolean alreadyFinished() {
        if (trace == null) return false;
        CheckoutTelemetry.emit(trace, CALLBACK, callbackSent ? "duplicate_callback" : "activity_finished");
        if (callbackSent) return true;
        callbackSent = true;
        return false;
    }

    @Override
    protected void onDestroy() {
        if (upi != null) upi.destroy();
        OtpAssistBridge.release(this);
        super.onDestroy();
    }
}
