package com.razorpay.flutter_customui;

import android.content.Context;
import android.content.pm.PackageManager;
import android.net.ConnectivityManager;
import android.net.NetworkInfo;
import android.os.Build;
import android.telephony.TelephonyManager;

import org.json.JSONException;
import org.json.JSONObject;

import java.util.HashMap;
import java.util.Locale;
import java.util.Map;
import java.util.Scanner;

/** Reads the selected app's shortcode from Custom UI's bundled mapping. */
final class UpiContext {
    private final Context context;
    private volatile JSONObject apps;

    UpiContext(Context context) {
        this.context = context;
    }

    // Read the response cached by CustomUI. Never write to the SDK's preferences.
    String settings() {
        try {
            String raw = context.getSharedPreferences("rzp_preference_private", Context.MODE_PRIVATE)
                    .getString("rzp_config_json", null);
            if (raw == null) return null;
            JSONObject cached = new JSONObject(raw);
            JSONObject flags = cached.optJSONObject("flutter_upi");
            if (flags == null) return null;
            JSONObject result = new JSONObject().put("flutter_upi", flags);
            JSONObject analytics = cached.optJSONObject("analytics");
            JSONObject lumberjack = analytics == null ? null : analytics.optJSONObject("lumberjack");
            if (lumberjack != null) {
                JSONObject fields = new JSONObject(lumberjack,
                        new String[]{"key", "sdk_identifier", "isLumberjackEnabled"});
                result.put("analytics", new JSONObject().put("lumberjack", fields));
            }
            return result.toString();
        } catch (JSONException | ClassCastException invalid) {
            return null;
        }
    }

    // Runs off the platform thread. Missing or unknown mappings keep submit on the SDK.
    Map<String, String> describe(String selected) {
        Map<String, String> values = new HashMap<>();
        String pkg = context.getPackageName();
        values.put("package_name", pkg);
        try {
            values.put("app_version", context.getPackageManager().getPackageInfo(pkg, 0).versionName);
        } catch (PackageManager.NameNotFoundException ignored) {
            // Version unavailable.
        }
        values.put("os_version", Build.VERSION.RELEASE);
        values.put("device_manufacturer", Build.MANUFACTURER);
        values.put("device_model", Build.MODEL);
        Locale locale = Locale.getDefault();
        values.put("locale", locale.getLanguage() + "-" + locale.getCountry());
        network(values);

        if (selected != null && !selected.isEmpty()) {
            if (apps == null) apps = loadApps();
            if (supports(selected)) values.put("app", apps.optString(selected));
        }
        return values;
    }

    boolean supports(String selected) {
        return apps != null && selected != null && !apps.optString(selected).isEmpty();
    }

    private JSONObject loadApps() {
        int id = context.getResources().getIdentifier("rzp_config_customui", "raw", context.getPackageName());
        if (id == 0) return new JSONObject();
        try (Scanner scanner = new Scanner(context.getResources().openRawResource(id), "UTF-8")) {
            return new JSONObject(scanner.useDelimiter("\\A").next())
                    .getJSONObject("upi").getJSONObject("intentAppCodes");
        } catch (RuntimeException | JSONException unavailable) {
            return new JSONObject();
        }
    }

    @SuppressWarnings("deprecation")
    private void network(Map<String, String> values) {
        values.put("data_network_type", "unknown");
        values.put("cellular_network_type", "NA");
        try {
            ConnectivityManager manager = (ConnectivityManager)
                    context.getSystemService(Context.CONNECTIVITY_SERVICE);
            NetworkInfo info = manager == null ? null : manager.getActiveNetworkInfo();
            if (info == null || !info.isConnected()) return;
            switch (info.getType()) {
                case ConnectivityManager.TYPE_WIFI:
                    values.put("data_network_type", "wifi");
                    break;
                case ConnectivityManager.TYPE_BLUETOOTH:
                    values.put("data_network_type", "bluetooth");
                    break;
                case ConnectivityManager.TYPE_MOBILE:
                    values.put("data_network_type", "cellular");
                    values.put("cellular_network_type", generation(info.getSubtype()));
                    break;
            }
        } catch (SecurityException ignored) {
            // Respect the app's permissions.
        }
    }

    private static String generation(int subtype) {
        switch (subtype) {
            case TelephonyManager.NETWORK_TYPE_GPRS:
            case TelephonyManager.NETWORK_TYPE_EDGE:
            case TelephonyManager.NETWORK_TYPE_CDMA:
            case TelephonyManager.NETWORK_TYPE_1xRTT:
            case TelephonyManager.NETWORK_TYPE_IDEN:
                return "2G";
            case TelephonyManager.NETWORK_TYPE_UMTS:
            case TelephonyManager.NETWORK_TYPE_EVDO_0:
            case TelephonyManager.NETWORK_TYPE_EVDO_A:
            case TelephonyManager.NETWORK_TYPE_HSDPA:
            case TelephonyManager.NETWORK_TYPE_HSUPA:
            case TelephonyManager.NETWORK_TYPE_HSPA:
            case TelephonyManager.NETWORK_TYPE_EVDO_B:
            case TelephonyManager.NETWORK_TYPE_EHRPD:
            case TelephonyManager.NETWORK_TYPE_HSPAP:
                return "3G";
            case TelephonyManager.NETWORK_TYPE_LTE:
                return "LTE";
            case TelephonyManager.NETWORK_TYPE_NR:
                return "5G";
            default:
                return "NA";
        }
    }
}
