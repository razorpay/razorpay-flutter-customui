package com.razorpay.flutter_customui_example;

import androidx.annotation.NonNull;

import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugins.GeneratedPluginRegistrant;

public class MainActivity extends FlutterActivity {
    @Override
    public void configureFlutterEngine(@NonNull FlutterEngine flutterEngine) {
        // Registers every plugin in pubspec (razorpay_flutter_customui and razorpay_flutter_otp_assist).
        // Registering RazorpayPlugin by hand instead would leave OTP Assist unattached to the engine.
        GeneratedPluginRegistrant.registerWith(flutterEngine);
    }
}
