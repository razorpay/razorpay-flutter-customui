package com.razorpay.flutter_customui

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.ViewGroup
import android.webkit.WebView
import com.razorpay.Razorpay
import com.razorpay.razorpay_flutter_otp_assist.OtpAssistWebView

/**
 * SANDBOX that consumes OTP Assist THROUGH razorpay_flutter_customui: it lives in that plugin's
 * package so it can call the plugin's own [OtpAssistBridge] (the class RazorpayPaymentActivity uses),
 * which reaches OtpAssistWebView by reflection. It plays the role of RazorpayPaymentActivity (see e2e/sms_e2e.sh): creates a real `Razorpay` SDK object and a
 * WebView, then hands both to [OtpAssistWebView] exactly like Custom UI does. The WebView shows a
 * local mock "bank OTP page"; the activity logs the OTP field's value so a script can assert it.
 *
 * Launch:  am start -n .../.SandboxOtpActivity --ez arm true|false
 * Logs:    tag SandboxOtp  ->  STATE=..., FIELD_VALUE=...
 */
class SandboxOtpActivity : Activity() {
    private lateinit var webView: WebView
    private val main = Handler(Looper.getMainLooper())
    private var polling = true
    private var server: java.net.ServerSocket? = null

    /** Serves [PAGE] for any request on a loopback port (debug builds allow cleartext). */
    private fun startPageServer(): java.net.ServerSocket {
        val ss = java.net.ServerSocket(0, 8, java.net.InetAddress.getByName("127.0.0.1"))
        Thread {
            while (!ss.isClosed) {
                try {
                    ss.accept().use { c ->
                        c.getInputStream().bufferedReader().readLine() // request line; any path serves the page
                        val body = PAGE.toByteArray()
                        c.getOutputStream().run {
                            write(("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n" +
                                "Content-Length: ${body.size}\r\nConnection: close\r\n\r\n").toByteArray())
                            write(body); flush()
                        }
                    }
                } catch (_: Exception) { }
            }
        }.start()
        return ss
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Same call Dart's RazorpayOtpAssist.startSmsListener() ends in (via the plugin).
        if (intent.getBooleanExtra("arm", false)) OtpAssistWebView.arm()

        val razorpay = Razorpay(this, "rzp_test_dummy")
        webView = WebView(this).apply {
            settings.javaScriptEnabled = true
            webChromeClient = object : android.webkit.WebChromeClient() {
                override fun onConsoleMessage(m: android.webkit.ConsoleMessage): Boolean {
                    Log.d(TAG, "CONSOLE ${m.message()} (${m.sourceId()}:${m.lineNumber()})")
                    return true
                }
            }
            layoutParams = ViewGroup.LayoutParams(-1, -1)
        }
        (findViewById<ViewGroup>(android.R.id.content)).addView(webView)
        razorpay.setWebView(webView)
        // loadDataWithBaseURL leaves webView.url as about:blank, which the SDK treats as a foreign page
        // and would only store the SMS. A real http page whose URL contains "razorpay.com" is filled.
        server = startPageServer()
        webView.loadUrl("http://127.0.0.1:${server!!.localPort}/razorpay.com/mock-bank-otp")

        val started = OtpAssistBridge.attach(this, razorpay, webView)
        Log.d(TAG, "STATE=attach_returned_$started")
        poll()
    }

    private fun poll() {
        if (!polling) return
        webView.evaluateJavascript("(document.getElementById('otp')||{}).value") { v ->
            Log.d(TAG, "FIELD_VALUE=${v?.trim('"') ?: ""}")
        }
        webView.evaluateJavascript("typeof window.OTPElf") { v -> Log.d(TAG, "OTPELF=${v?.trim('"')} URL=${webView.url}") }
        main.postDelayed({ poll() }, 1000)
    }

    @Deprecated("SMS consent result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val handled = OtpAssistBridge.onActivityResult(requestCode, resultCode, data)
        Log.d(TAG, "STATE=consent_result code=$requestCode result=$resultCode handled=$handled")
    }

    override fun onDestroy() {
        polling = false
        server?.close()
        OtpAssistBridge.release()
        super.onDestroy()
    }

    companion object {
        private const val TAG = "SandboxOtp"

        /**
         * Mock bank OTP page. `OTPElf` is a locked stand-in for Razorpay's remote otpelf.js (which the
         * SDK injects on razorpay.com pages and which only targets real ACS pages): after the SMS
         * consent the SDK calls `OTPElf.showOTP(smsBody, sender)`; the stand-in logs the arguments and
         * writes the field, so the test asserts what the SDK handed to the page.
         */
        private const val PAGE = """<html><body style="font-size:28px">
            <h3>Mock bank OTP page</h3>
            <p>Enter the OTP sent to your phone</p>
            <input id="otp" name="otp" type="tel" maxlength="8" autocomplete="one-time-code"/>
            <button id="submit">Submit</button>
            <script>
              var standIn = {
                // The SDK passes the raw SMS body and the sender; otpelf.js extracts the code itself.
                showOTP: function (body, sender) {
                  console.log('SHOWOTP ' + JSON.stringify([body, sender]));
                  var m = String(body).match(/\b\d{4,8}\b/);
                  if (m) document.getElementById('otp').value = m[0];
                },
                submitOTP: function () { console.log('SUBMITOTP'); }
              };
              Object.defineProperty(window, 'OTPElf', {value: standIn, writable: false, configurable: false});
            </script></body></html>"""
    }
}
