package com.razorpay.flutter_customui;

import android.net.Uri;
import android.net.http.SslError;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.SslErrorHandler;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebView;
import com.razorpay.Razorpay;
import com.razorpay.RazorpayWebViewClient;

/** Preserve SDK decisions, including SSL rejection and renderer handling. */
final class CheckoutWebViewClient extends RazorpayWebViewClient {
    private final String id;
    private boolean forwarding;

    CheckoutWebViewClient(Razorpay sdk, String id) {
        super(sdk);
        this.id = id;
    }

    private void error(String stage, String url, String code, int value) {
        String host = null;
        try {
            String candidate = url == null ? null : Uri.parse(url).getHost();
            if (candidate != null && (candidate.equals("razorpay.com") ||
                    candidate.endsWith(".razorpay.com"))) host = candidate;
        } catch (RuntimeException ignored) { }
        CheckoutTelemetry.emit(id, "flutter.checkout.webview_error", stage,
                "hostname", host, code, value);
    }

    private String category(int code) {
        switch (code) {
            case ERROR_HOST_LOOKUP: return "dns_resolution_failed";
            case ERROR_CONNECT: return "connection_failed";
            case ERROR_TIMEOUT: return "connection_timeout";
            case ERROR_FAILED_SSL_HANDSHAKE: return "ssl_error";
            default: return "navigation_failed";
        }
    }

    @Override public void onReceivedError(WebView view, int code, String description, String url) {
        if (!forwarding) error(category(code), url, "error_code", code);
        super.onReceivedError(view, code, description, url);
    }

    @Override public void onReceivedError(WebView view, WebResourceRequest request, WebResourceError cause) {
        if (request.isForMainFrame()) {
            error(category(cause.getErrorCode()), request.getUrl().toString(), "error_code", cause.getErrorCode());
        }
        // The platform default can delegate to the older overload.
        forwarding = true;
        try { super.onReceivedError(view, request, cause); }
        finally { forwarding = false; }
    }

    @Override public void onReceivedHttpError(WebView view, WebResourceRequest request, WebResourceResponse response) {
        if (request.isForMainFrame()) error("http_error", request.getUrl().toString(), "http_status", response.getStatusCode());
        super.onReceivedHttpError(view, request, response);
    }

    @Override public void onReceivedSslError(WebView view, SslErrorHandler handler, SslError cause) {
        error("ssl_error", cause.getUrl(), "error_code", cause.getPrimaryError());
        super.onReceivedSslError(view, handler, cause);
    }

    @Override public boolean onRenderProcessGone(WebView view, RenderProcessGoneDetail detail) {
        CheckoutTelemetry.emit(id, "flutter.checkout.webview_error", "renderer_terminated",
                "renderer_crashed", detail.didCrash());
        return super.onRenderProcessGone(view, detail);
    }
}
