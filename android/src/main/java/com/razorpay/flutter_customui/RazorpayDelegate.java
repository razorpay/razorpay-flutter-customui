package com.razorpay.flutter_customui;

import static com.razorpay.flutter_customui.Constants.PAYMENT_DATA;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import android.view.View;
import android.webkit.WebView;
import android.widget.RelativeLayout;
import android.widget.Toast;
import androidx.annotation.RequiresApi;
import com.google.gson.Gson;
// compileOnly import — works at compile time, null-safe at runtime if merchant
// has not added the amazonpay-wallet-paylater runtime dependency.
import com.razorpay.AmazonPayAuthCodeCallback;
import com.razorpay.ApplicationDetails;
import com.razorpay.PaymentData;
//import com.razorpay.PaymentMethodsCallback;

import com.razorpay.PaymentMethodsCallback;
import com.razorpay.PaymentResultWithDataListener;
import com.razorpay.Razorpay;
import com.razorpay.RecommendedInstrumentsCallback;
import com.razorpay.RazorpayWebViewClient;
import com.razorpay.RzpUpiSupportedAppsCallback;
import com.razorpay.SubscriptionAmountCallback;
import com.razorpay.ValidateVpaCallback;
import com.razorpay.ValidationListener;
import io.flutter.plugin.common.MethodChannel.Result;
import io.flutter.plugin.common.PluginRegistry.ActivityResultListener;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import org.json.JSONException;
import org.json.JSONObject;

public class RazorpayDelegate implements ActivityResultListener {

    private Activity activity;
    private Result pendingResult;
    // Payment callbacks outlive the host Activity and must never share a slot
    // with getPaymentMethods or other asynchronous SDK calls.
    static final class Checkout {
        Result result;
        CheckoutTelemetry telemetry;
        void log(String event, String stage) {
            if (telemetry != null) telemetry.event(event, stage);
        }
        Map<Object, Object> pendingReply;
    }

    private final Checkout checkout;
    private Razorpay razorpay;
    private String key;

    private static final int CODE_PAYMENT_SUCCESS = 0;
    private static final int CODE_PAYMENT_ERROR = 1;

    // Payment error codes for communicating with plugin
    private static final int NETWORK_ERROR = 2;
    private static final int INVALID_OPTIONS = 3;
    private static final int PAYMENT_CANCELLED = 0;
    private static final int TLS_ERROR = 6;
    private static final int UNKNOWN_ERROR = 100;

    public RazorpayDelegate(Activity activity) {
        this(activity, new Checkout());
    }

    RazorpayDelegate(Activity activity, Checkout checkout) {
        this.activity = activity;
        this.checkout = checkout;
    }

    void init(String key, Result result) {
        this.key = key;
        this.pendingResult = result;
        razorpay = new Razorpay(activity, key);
    }

    void submit(final JSONObject payload, Result result) {
        if (checkout.result != null) {
            // A second tap must not start a second payment or complete the first.
            OtpAssistBridge.disarm();
            result.success(null);
            return;
        }
        Object trace = payload.remove(CheckoutTelemetry.ARG);
        String id = trace instanceof String ? (String) trace : null;
        Object checkoutId = payload.remove(CheckoutTelemetry.CHECKOUT);
        if (checkout.telemetry != null)
            checkout.telemetry.begin(id, checkoutId instanceof String ? (String) checkoutId : null, payload);
        checkout.result = result;
        Intent intent = new Intent(activity, RazorpayPaymentActivity.class);
        intent.putExtra(Constants.OPTIONS, payload.toString());
        if (id != null) intent.putExtra(CheckoutTelemetry.ARG, id);
        intent.putExtra("FRAMEWORK", "flutter");
        try {
            activity.startActivityForResult(intent, RazorpayPaymentActivity.RZP_REQUEST_CODE);
        } catch (RuntimeException e) {
            OtpAssistBridge.disarm();
            onPaymentError(UNKNOWN_ERROR, "Could not open checkout.", new JSONObject());
        }
    }

    void callNativeIntent(String value, Result result) {
        this.pendingResult = result;
        razorpay.callNativeIntent(value);
    }

    void changeApiKey(String value, Result result) {
        this.pendingResult = result;
        razorpay.changeApiKey(value);
    }

    String getBankLogoUrl(String value) {
        return razorpay.getBankLogoUrl(value);
    }

    String getCardNetwork(String value) {
        return razorpay.getCardNetwork(value);
    }

    int getCardNetworkLength(String value) {
        return razorpay.getCardNetworkLength(value);
    }

    void getPaymentMethods(final Result result) {
        pendingResult = result;
        if (razorpay == null) {
            init(this.key, result);
        }
        razorpay.getPaymentMethods(
            new PaymentMethodsCallback() {
                @Override
                public void onPaymentMethodsReceived(String s) {
                    if (pendingResult != null) {
                        HashMap<String, Object> hMapData = new Gson().fromJson(
                            s,
                            HashMap.class
                        );
                        pendingResult.success(hMapData);
                        pendingResult = null;
                    }
                }

                @Override
                public void onError(String s) {
                    if (pendingResult != null) {
                        pendingResult.error(s, "", null);
                        pendingResult = null;
                    }
                }
            }
        );
    }

    void getRecommendedInstruments(Map<String, Object> options, final Result result) {
        this.pendingResult = result;
        if (razorpay == null) {
            init(this.key, result);
        }
        JSONObject optionsJson;
        try {
            optionsJson = new JSONObject(options);
        } catch (Exception e) {
            result.error("INVALID_OPTIONS", e.getMessage(), null);
            return;
        }
        razorpay.getRecommendedInstruments(
            optionsJson,
            new RecommendedInstrumentsCallback() {
                @Override
                public void onRecommendedInstrumentsReceived(JSONObject recommendedInstruments) {
                    if (pendingResult != null) {
                        HashMap<String, Object> hMapData = new Gson().fromJson(
                            recommendedInstruments.toString(),
                            HashMap.class
                        );
                        pendingResult.success(hMapData);
                        pendingResult = null;
                    }
                }

                @Override
                public void onError(String s) {
                    if (pendingResult != null) {
                        pendingResult.error(s, "", null);
                        pendingResult = null;
                    }
                }
            }
        );
    }

    void getAppsWhichSupportUpi(Result result) {
        this.pendingResult = result;
        Razorpay.getAppsWhichSupportUpi(
            activity,
            new RzpUpiSupportedAppsCallback() {
                @Override
                public void onReceiveUpiSupportedApps(
                    List<ApplicationDetails> list
                ) {
                    if (pendingResult != null) {
                        HashMap<Object, Object> hMap = new HashMap<>();
                        for (int i = 0; i < list.size(); i++) {
                            hMap.put(
                                list.get(i).getPackageName(),
                                list.get(i).getAppName()
                            );
                        }
                        pendingResult.success(hMap);
                        pendingResult = null;
                    }
                }
            }
        );
    }

    void getSubscriptionAmount(String value, Result result) {
        this.pendingResult = result;
        razorpay.getSubscriptionAmount(
            value,
            new SubscriptionAmountCallback() {
                @Override
                public void onSubscriptionAmountReceived(long l) {
                    if (pendingResult != null) {
                        pendingResult.success(l);
                        pendingResult = null;
                    }
                }

                @Override
                public void onError(String s) {
                    if (pendingResult != null) {
                        pendingResult.error(s, "", null);
                        pendingResult = null;
                    }
                }
            }
        );
    }

    void getWalletLogoUrl(String value, Result result) {
        this.pendingResult = result;
        if (pendingResult != null) {
            pendingResult.success(razorpay.getWalletLogoUrl(value));
            pendingResult = null;
        }
    }

    void isValidCardNumber(String value, Result result) {
        this.pendingResult = result;
        if (pendingResult != null) {
            pendingResult.success(razorpay.isValidCardNumber(value));
            pendingResult = null;
        }
    }

    void isValidVpa(String value, Result result) {
        this.pendingResult = result;
        razorpay.isValidVpa(
            value,
            new ValidateVpaCallback() {
                @Override
                public void onResponse(JSONObject jsonObject) {
                    if (pendingResult != null) {
                        HashMap<String, Object> hMapData = new Gson().fromJson(
                            jsonObject.toString(),
                            HashMap.class
                        );
                        pendingResult.success(hMapData);
                        pendingResult = null;
                    }
                }

                @Override
                public void onFailure() {
                    if (pendingResult != null) {
                        pendingResult.error("error", "", null);
                        pendingResult = null;
                    }
                }
            }
        );
    }

    private void sendReply(HashMap<Object, Object> data) {
        checkout.log("flutter.checkout.callback",
                checkout.result == null ? "callback_buffered" : "channel_response_sent");
        Result result = checkout.result;
        checkout.result = null;
        if (result != null) {
            checkout.pendingReply = null;
            if (checkout.telemetry != null) checkout.telemetry.end();
            result.success(data);
        } else {
            checkout.pendingReply = data;
        }
    }

    public void resync(Result result) {
        if (checkout.pendingReply != null) {
            checkout.log("flutter.checkout.callback", "callback_resynced");
            if (checkout.telemetry != null) checkout.telemetry.end();
        }
        result.success(checkout.pendingReply);
        checkout.pendingReply = null;
    }

    public void setPaymentID(String value, Result result) {
        this.pendingResult = result;
        razorpay.setPaymentID(value);
        // Send success response after setting payment ID
        if (pendingResult != null) {
            pendingResult.success(null);
            pendingResult = null;
        }
    }

    public void onPaymentSuccess(
        String razorpayPaymentId,
        JSONObject paymentData
    ) {
        try {
            HashMap<Object, Object> reply = new HashMap<>();
            reply.put("type", CODE_PAYMENT_SUCCESS);

            HashMap<Object, Object> data = new HashMap<>();
            data.put("razorpay_payment_id", razorpayPaymentId);
            if (paymentData.has("razorpay_order_id")) {
                data.put(
                    "razorpay_order_id",
                    paymentData.get("razorpay_order_id")
                );
            }
            if (paymentData.has("razorpay_subscription_id")) {
                data.put(
                    "razorpay_signature",
                    paymentData.get("razorpay_subscription_id")
                );
            }
            if (paymentData.has("razorpay_signature")) {
                data.put(
                    "razorpay_signature",
                    paymentData.optString("razorpay_signature")
                );
            }
            reply.put("data", data);
            sendReply(reply);
        } catch (JSONException e) {
            // Handle JSON exception
        }
    }

    public void onPaymentError(
        int code,
        String description,
        JSONObject paymentDataJson
    ) {
        HashMap<Object, Object> reply = new HashMap<>();
        reply.put("type", CODE_PAYMENT_ERROR);

        HashMap<Object, Object> data = new HashMap<>();
        data.put("code", translateRzpPaymentError(code));
        data.put("message", description);

        reply.put("data", data);

        sendReply(reply);
    }

    @Override
    public boolean onActivityResult(
        int requestCode,
        int resultCode,
        Intent data
    ) {
        if (requestCode == RazorpayPaymentActivity.RZP_REQUEST_CODE) {
            if (checkout.telemetry != null && data != null)
                checkout.telemetry.returned(data.getStringExtra(CheckoutTelemetry.ARG));
            checkout.log("flutter.checkout.callback", "host_result_received");
            if (resultCode == RazorpayPaymentActivity.RZP_RESULT_CODE && data != null) {
                onLocalActivityResult(requestCode, resultCode, data);
            } else {
                onPaymentError(
                    UNKNOWN_ERROR,
                    "Checkout closed without a result. Check payment status before retrying.",
                    new JSONObject()
                );
            }
        } else if (razorpay != null && razorpay.amazonPayWallet != null) {
            razorpay.onActivityResult(requestCode, resultCode, data);
        }
        return true;
    }

    void onLocalActivityResult(int requestCode, int resultCode, Intent data) {
        String paymentDataString = data.getStringExtra(PAYMENT_DATA);
        JSONObject paymentData = new JSONObject();
        try {
            paymentData = new JSONObject(paymentDataString);
        } catch (Exception e) {}
        if (data.getBooleanExtra(Constants.IS_SUCCESS, false)) {
            String payment_id = data.getStringExtra(Constants.PAYMENT_ID);
            onPaymentSuccess(payment_id, paymentData);
        } else {
            int errorCode = data.getIntExtra(Constants.ERROR_CODE, 0);
            String errorMessage = data.getStringExtra(Constants.ERROR_MESSAGE);
            onPaymentError(errorCode, errorMessage, paymentData);
        }
    }

    private static int translateRzpPaymentError(int errorCode) {
        switch (errorCode) {
            case Razorpay.NETWORK_ERROR:
                return NETWORK_ERROR;
            case Razorpay.INVALID_OPTIONS:
                return INVALID_OPTIONS;
            case Razorpay.PAYMENT_CANCELED:
                return PAYMENT_CANCELLED;
            case Razorpay.TLS_ERROR:
                return TLS_ERROR;
            default:
                return UNKNOWN_ERROR;
        }
    }

    public void onNewIntent(Intent intent) {}

    // ── Amazon Pay Link-n-Pay ─────────────────────────────────────────────────

    /**
     * Initiates Amazon Pay account linking.
     *
     * Uses a local Result reference (NOT this.pendingResult) to avoid
     * overwriting any in-flight payment or utility call on the shared result.
     */
    public void amazonPayStartAuthorization(String customerId, Result result) {
        final Result localResult = result;
        HashMap<Object, Object> reply = new HashMap<>();

        if (razorpay == null) {
            reply.put("type", "error");
            HashMap<Object, Object> data = new HashMap<>();
            data.put("code", -1);
            data.put(
                "message",
                "SDK not initialized. Call initilizeSDK first."
            );
            reply.put("data", data);
            localResult.success(reply);
            return;
        }

        try {
            if (razorpay.amazonPayWallet == null) {
                reply.put("type", "error");
                HashMap<Object, Object> data = new HashMap<>();
                data.put("code", -1);
                data.put(
                    "message",
                    "Amazon Pay plugin not available. Add 'com.razorpay:amazonpay-wallet-paylater' to your app/build.gradle."
                );
                reply.put("data", data);
                localResult.success(reply);
                return;
            }

            razorpay.amazonPayWallet.startAuthorization(
                activity,
                customerId,
                new AmazonPayAuthCodeCallback() {
                    @Override
                    public void onLinkingSuccessful() {
                        pendingResult = null;
                        HashMap<Object, Object> successReply = new HashMap<>();
                        successReply.put("type", "success");
                        HashMap<Object, Object> data = new HashMap<>();
                        data.put("customerId", customerId);
                        data.put("status", "linked");
                        successReply.put("data", data);
                        new Handler(Looper.getMainLooper()).post(() ->
                            localResult.success(successReply)
                        );
                    }

                    @Override
                    public void onLinkingError(
                        int errorCode,
                        String errorMessage
                    ) {
                        pendingResult = null;
                        HashMap<Object, Object> errorReply = new HashMap<>();
                        errorReply.put("type", "error");
                        HashMap<Object, Object> data = new HashMap<>();
                        data.put("code", errorCode);
                        data.put("message", errorMessage);
                        errorReply.put("data", data);
                        new Handler(Looper.getMainLooper()).post(() ->
                            localResult.success(errorReply)
                        );
                    }
                }
            );
        } catch (Throwable t) {
            reply.put("type", "error");
            HashMap<Object, Object> data = new HashMap<>();
            data.put("code", -1);
            data.put("message", "Amazon Pay error: " + t.getMessage());
            reply.put("data", data);
            localResult.success(reply);
        }
    }

    /**
     * Returns true if the Amazon Pay plugin is available (non-null) at runtime.
     */
    public void isAmazonPayAvailable(Result result) {
        try {
            boolean available =
                razorpay != null && razorpay.amazonPayWallet != null;
            result.success(available);
        } catch (Throwable t) {
            result.success(false);
        }
    }
}
