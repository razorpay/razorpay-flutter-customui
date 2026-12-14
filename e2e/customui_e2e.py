#!/usr/bin/env python3
"""Emulator E2E for razorpay_flutter_customui + razorpay_flutter_otp_assist.

Drives the host app in ./host_app (the real Custom UI plugin + the otp-assist package) on an Android
emulator. Two groups of scenarios:

  Real payment Activity (RazorpayPaymentActivity, dummy key, so it ends in an API error but still creates
  the real payment WebView and runs the real OtpAssistBridge):
    real_payment_armed      Dart startSmsListener() then submit -> bridge attaches, then releases on close
    real_payment_not_armed  submit without arming            -> bridge does nothing
    real_payment_one_shot   armed payment, then a plain one  -> only the first is assisted

  Mock bank OTP page consumed THROUGH the plugin's own OtpAssistBridge (shared with the otp-assist repo):
    flutter_armed_fill      Dart arms from a Flutter button -> SMS -> Allow -> OTP in the text field
    armed_fill / armed_deny / not_armed   (native-armed variants; deny = null-data cancellation)

Needs: an emulator with Google Play services and the otp-assist repo checked out next to this one
(or OTP_ASSIST_REPO=<path>).

  customui_e2e.py -d emulator-5556 [--skip-install] [scenario ...]
"""
import argparse, importlib.util, os, re, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
OTP_REPO = os.environ.get("OTP_ASSIST_REPO") or os.path.normpath(HERE + "/../../razorpay-flutter-otp-assist")
spec = importlib.util.spec_from_file_location("sms_e2e", OTP_REPO + "/example/e2e/sms_e2e.py")
sms = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sms)

PKG = "com.razorpay.e2e.e2e_harness"
sms.PKG = PKG
sms.ACT = PKG + "/com.razorpay.flutter_customui.SandboxOtpActivity"
sms.FLUTTER_BUTTON = "Mock bank OTP page (see the OTP fill)"


def count(pattern):
    return len(re.findall(pattern, sms.logs()))


def result_shown():
    for n in sms.ui_nodes():
        d = n.get("content-desc") or ""
        if d.startswith("RESULT "):
            return d
    return None


def launch_home():
    sms.adb("shell", "am", "force-stop", PKG)
    sms.reset_ui()
    sms.adb("logcat", "-c")
    sms.adb("shell", "am", "start", "-n", f"{PKG}/.MainActivity")


def focus():
    out = sms.adb("shell", "dumpsys", "window")
    m = re.search(r"mCurrentFocus=.*", out)
    return m.group(0) if m else ""


def payment_launched():
    # The system logs the launch of the real payment Activity (a stale dumpsys entry would not).
    return "RazorpayPaymentActivity" in sms.adb("logcat", "-d", "-s", "ActivityTaskManager:I")


def pay(label):
    """Tap a Flutter pay button, wait for the real RazorpayPaymentActivity to launch and then close.
    Native signals only: the SDK's init-time API error also reaches Dart as an event, so Dart output
    cannot tell us when a payment finished."""
    assert sms.tap_until(label, payment_launched), f"tapping {label!r} never launched the payment Activity"
    closed = sms.wait_for(lambda: "MainActivity" in focus() and "RazorpayPaymentActivity" not in focus(), 60)
    assert closed is not None, "payment Activity never closed"
    time.sleep(1)


def scenario_real_payment_armed():
    launch_home()
    pay("Pay (armed)")
    assert count(r"assistance started on payment WebView") == 1, "bridge did not attach on the real payment WebView"
    assert count(r"RzpOtpAssistWebView: released") == 1, "session was not released on checkout teardown"


def scenario_real_payment_not_armed():
    launch_home()
    pay("Pay (not armed)")
    assert count(r"assistance started") == 0, "assistance started although it was never armed"


def scenario_real_payment_one_shot():
    launch_home()
    pay("Pay (armed)")
    sms.adb("shell", "input", "keyevent", "KEYCODE_HOME")
    sms.adb("shell", "am", "start", "-n", f"{PKG}/.MainActivity")
    time.sleep(2)
    pay("Pay (not armed)")
    assert count(r"assistance started") == 1, "the arm request leaked into the next payment"


MINE = {f.__name__[9:]: f for f in (
    scenario_real_payment_armed, scenario_real_payment_not_armed, scenario_real_payment_one_shot)}
SHARED = ["flutter_armed_fill", "armed_fill", "armed_deny", "not_armed"]
ALL = list(MINE) + SHARED


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-d", "--device", required=True)
    ap.add_argument("--skip-install", action="store_true")
    ap.add_argument("--key", default=os.environ.get("RZP_KEY"), help="Razorpay test key id baked into the app (or env RZP_KEY); default is an invalid placeholder -> HTTP 401")
    ap.add_argument("--manual-sms", action="store_true", help="physical device: you send the SMS (the script prompts)")
    ap.add_argument("scenarios", nargs="*", default=ALL)
    a = ap.parse_args()
    sms.dev = a.device
    sms.MANUAL = a.manual_sms
    if not a.skip_install:
        proj = HERE + "/host_app"
        r = subprocess.run(["flutter", "build", "apk", "--debug"] + ([f"--dart-define=RZP_KEY={a.key}"] if a.key else []), cwd=proj, capture_output=True, text=True)
        assert r.returncode == 0, r.stdout[-2000:] + r.stderr[-2000:]
        sms.adb("install", "-r", proj + "/build/app/outputs/flutter-apk/app-debug.apk")
    failed = 0
    for name in a.scenarios:
        fn = MINE.get(name) or sms.SCENARIOS[name]
        try:
            fn()
            print(f"PASS  {name}")
        except AssertionError as e:
            failed += 1
            sms.shot(name)
            print(f"FAIL  {name}: {e}\n--- logs ---\n{sms.logs()[-1500:]}")
        finally:
            sms.adb("shell", "am", "force-stop", PKG)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
