package com.razorpay.flutter_customui;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.Dialog;
import android.graphics.Color;
import android.graphics.Typeface;
import android.util.Base64;
import android.view.Gravity;
import android.view.View;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;

import androidx.core.view.WindowCompat;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.Executor;

import static android.view.ViewGroup.LayoutParams.MATCH_PARENT;
import static android.view.ViewGroup.LayoutParams.WRAP_CONTENT;

/** A non-floating window handles system Back without adding a payment Activity. */
final class UpiLoader extends Dialog {
    interface Listener { void signal(String kind); }

    private final Listener listener;
    private final FrameLayout body;
    private final LinearLayout fallback;
    private AlertDialog confirmation;
    private WebView page;

    UpiLoader(Activity host, Listener listener) {
        super(host, android.R.style.Theme_Material_Light_NoActionBar);
        this.listener = listener;
        setOwnerActivity(host);
        setCanceledOnTouchOutside(false);
        getWindow().setWindowAnimations(0);
        int margin = Math.round(20 * host.getResources().getDisplayMetrics().density);
        LinearLayout screen = new LinearLayout(getContext());
        screen.setOrientation(LinearLayout.VERTICAL);
        screen.setBackgroundColor(Color.WHITE);
        screen.setFitsSystemWindows(true);
        screen.setGravity(Gravity.CENTER_HORIZONTAL);
        body = new FrameLayout(getContext());
        screen.addView(body, new LinearLayout.LayoutParams(MATCH_PARENT, 0, 1));

        fallback = new LinearLayout(getContext());
        fallback.setOrientation(LinearLayout.VERTICAL);
        fallback.setGravity(Gravity.CENTER);
        fallback.addView(new ProgressBar(getContext()));
        TextView message = new TextView(getContext());
        message.setText("Processing Payment");
        message.setGravity(Gravity.CENTER);
        message.setTextColor(0xff102a52);
        message.setTextSize(22);
        message.setTypeface(Typeface.DEFAULT_BOLD);
        message.setPadding(margin, margin, margin, margin);
        message.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        fallback.addView(message);
        body.addView(fallback, MATCH_PARENT, MATCH_PARENT);

        Button cancel = new Button(getContext(), null, android.R.attr.borderlessButtonStyle);
        cancel.setAllCaps(false);
        cancel.setText("Cancel");
        cancel.setTextColor(0xff195ec8);
        cancel.setOnClickListener(v -> showConfirmation(false));
        screen.addView(cancel, MATCH_PARENT, WRAP_CONTENT);
        screen.setPadding(0, 0, 0, margin);
        setContentView(screen);
        WindowCompat.getInsetsController(getWindow(), screen).setAppearanceLightStatusBars(true);
    }

    // Both hardware Back and predictive Back reach the dialog's cancellation path.
    @Override public void cancel() {
        showConfirmation(true);
    }

    private void showConfirmation(boolean fromBack) {
        Activity host = getOwnerActivity();
        if (!isShowing() || host == null || host.isFinishing() || host.isDestroyed()
                || (confirmation != null && confirmation.isShowing())) return;
        confirmation = RazorpayPaymentActivity.cancellationDialog(host, (dialog, which) -> {
            // A terminal payment result or Activity detach may already have won.
            if (isShowing() && confirmation == dialog) listener.signal("cancel");
        });
        confirmation.show();
        if (fromBack) listener.signal("back");
    }

    // The native screen is usable immediately. Neither a missing asset nor a
    // failed WebView provider can prevent payment creation or cancellation.
    void load(Executor executor, String asset, boolean displayLogo) {
        executor.execute(() -> {
            try (InputStream stream = getContext().getAssets().open(asset);
                 InputStreamReader reader = new InputStreamReader(stream, StandardCharsets.UTF_8)) {
                StringBuilder html = new StringBuilder();
                char[] buffer = new char[4096];
                int count;
                while ((count = reader.read(buffer)) != -1) html.append(buffer, 0, count);
                String logo = displayLogo ? readLogo(asset) : "";
                String source = html.toString()
                        .replace("{{branding}}", logo.isEmpty() ? "no-logo" : "")
                        .replace("{{logo}}", logo);
                body.post(() -> attachPage(source));
            } catch (IOException ignored) {
                // Keep the native screen.
            }
        });
    }

    private String readLogo(String asset) {
        String path = asset.replace("upi_loader.html", "upi_loader.png");
        try (InputStream stream = getContext().getAssets().open(path)) {
            ByteArrayOutputStream bytes = new ByteArrayOutputStream();
            byte[] buffer = new byte[4096];
            int count;
            while ((count = stream.read(buffer)) != -1) bytes.write(buffer, 0, count);
            return Base64.encodeToString(bytes.toByteArray(), Base64.NO_WRAP);
        } catch (IOException ignored) {
            return "";
        }
    }

    private void attachPage(String html) {
        if (!isShowing()) return;
        try {
            page = new WebView(getContext());
            WebSettings settings = page.getSettings();
            settings.setJavaScriptEnabled(false);
            settings.setAllowFileAccess(false);
            settings.setAllowContentAccess(false);
            settings.setBlockNetworkLoads(true);
            page.setAlpha(0);
            page.setWebViewClient(new WebViewClient() {
                @Override public void onPageFinished(WebView view, String url) {
                    if (page != view) return;
                    view.setAlpha(1);
                    fallback.setVisibility(View.INVISIBLE);
                }

                @Override public boolean onRenderProcessGone(WebView view, RenderProcessGoneDetail detail) {
                    if (page == view) removePage();
                    return true;
                }
            });
            body.addView(page, MATCH_PARENT, MATCH_PARENT);
            page.loadDataWithBaseURL(null, html, "text/html", "UTF-8", null);
        } catch (RuntimeException | LinkageError unavailable) {
            removePage();
        }
    }

    private void removePage() {
        WebView old = page;
        page = null;
        fallback.setVisibility(View.VISIBLE);
        if (old != null) {
            body.removeView(old);
            old.destroy();
        }
    }

    @Override public void dismiss() {
        if (confirmation != null) {
            confirmation.dismiss();
            confirmation = null;
        }
        removePage();
        super.dismiss();
    }
}
