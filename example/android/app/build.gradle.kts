plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.razorpay.flutter_customui_example"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    kotlinOptions { jvmTarget = "17" }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.razorpay.flutter_customui_example"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}



dependencies {
    // Same native SDK razorpay_flutter_customui drives the payment WebView with.
    implementation("com.razorpay:customui:3.9.22")
    implementation("androidx.core:core-ktx:1.9.0")
    // OTP Assist arrives through the razorpay_flutter_otp_assist plugin (its OtpAssistWebView bridge).
    // otp-assist's layouts need AppCompat resources.
    implementation("androidx.appcompat:appcompat:1.6.1")
}

flutter {
    source = "../.."
}
