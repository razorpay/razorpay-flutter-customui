import Flutter
import UIKit
import Foundation

/// This channel never receives checkout options, raw URLs or UPI app responses.
final class CheckoutTelemetry {
    static let argument = "__rzp_flutter_trace"
    private static let process = UUID().uuidString
    private static let storage = DispatchQueue(label: "com.razorpay.flutter.telemetry")
    private let channel: FlutterMethodChannel
    private var observers = [NSObjectProtocol]()
    private var attempt: String?
    private var backgrounded: TimeInterval?
    private var navigationSeen = false
    private var lastBackground: TimeInterval = 0
    private var dialogAt: TimeInterval?

    init(messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "razorpay_flutter_customui/telemetry", binaryMessenger: messenger)
        channel.setMethodCallHandler { call, result in
            if call.method == "settings" {
                let defaults = UserDefaults.standard
                let config = defaults.dictionary(forKey: "rzp_remote_config")
                guard let analytics = config?["analytics"] as? [String: Any],
                      let lj = analytics["lumberjack"] as? [String: Any] else { return result(nil) }
                var fields = lj.filter { ["key", "sdk_identifier", "isLumberjackEnabled"].contains($0.key) }
                fields["process"] = CheckoutTelemetry.process
                fields["os_version"] = UIDevice.current.systemVersion
                fields["device_manufacturer"] = "Apple"
                fields["app_version"] = Bundle.main.infoDictionary?["CFBundleShortVersionString"]
                fields["config_version"] = defaults.string(forKey: "RZP_BUTLER_CURRENT_SETTING_VERSION")
                return result(fields)
            }
            guard let args = call.arguments as? [String: Any], let key = args["key"] as? String,
                  call.method == "read" || call.method == "write" else { return result(FlutterMethodNotImplemented) }
            let name = "com.razorpay.flutter.telemetry." + key
            CheckoutTelemetry.storage.async {
                if call.method == "read" { return result(UserDefaults.standard.string(forKey: name)) }
                UserDefaults.standard.set(args["value"] as? String, forKey: name)
                result(true)
            }
        }
    }

    func begin(_ id: String?) {
        end()
        guard let id = id else { return }
        attempt = id
        emit("flutter.checkout.lifecycle", "created")
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self = self, self.attempt == id, !self.navigationSeen,
                  self.lastBackground == 0 else { return }
            self.emit("flutter.upi.launch", "no_navigation_observed")
        }
        let signals: [(Notification.Name, String)] = [
            (UIApplication.willResignActiveNotification, "paused"),
            (UIApplication.didEnterBackgroundNotification, "backgrounded"),
            (UIApplication.willEnterForegroundNotification, "foregrounded"),
            (UIApplication.didBecomeActiveNotification, "active")
        ]
        for (name, stage) in signals {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in
                guard let self = self, self.attempt == id else { return }
                self.emit("flutter.checkout.lifecycle", stage)
                if stage == "backgrounded" {
                    self.lastBackground = ProcessInfo.processInfo.systemUptime
                    self.backgrounded = self.lastBackground
                } else if stage == "active", let at = self.backgrounded {
                    self.backgrounded = nil
                    self.emit("flutter.upi.activity_result", "activation_received", [
                        "background_duration_ms": Int((ProcessInfo.processInfo.systemUptime - at) * 1000)
                    ])
                }
            })
        }
    }

    func end() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        attempt = nil
        backgrounded = nil
        dialogAt = nil
        navigationSeen = false
        lastBackground = 0
    }

    deinit {
        end()
        channel.setMethodCallHandler(nil)
    }

    func emit(_ event: String, _ stage: String, _ fields: [String: Any] = [:]) {
        guard let id = attempt else { return }
        var data = fields
        data["id"] = id
        data["event"] = event
        data["stage"] = stage
        if Thread.isMainThread {
            channel.invokeMethod("event", arguments: data)
        } else {
            let payload = data
            DispatchQueue.main.async { [weak self] in self?.channel.invokeMethod("event", arguments: payload) }
        }
    }

    func cancel(_ stage: String) {
        var fields: [String: Any] = [:]
        if stage == "dialog_shown" { dialogAt = ProcessInfo.processInfo.systemUptime }
        if let at = dialogAt { fields["dialog_duration_ms"] = Int((ProcessInfo.processInfo.systemUptime - at) * 1000) }
        emit("flutter.checkout.cancel", stage, fields)
    }

    func navigation(_ url: URL?) {
        // The SDK can open an app directly without a WKNavigationAction.
        // A navigation seen here is never a claim that iOS accepted a launch.
        guard attempt != nil, !navigationSeen, let url = url,
              let scheme = url.scheme?.lowercased(),
              scheme == "upi" || url.host == "upi" || ["tez","phonepe","paytmmp"].contains(scheme)
        else { return }
        guard scheme != "https", scheme != "http" else { return }
        navigationSeen = true
        let id = attempt
        let started = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, self.attempt == id, self.lastBackground < started else { return }
            self.emit("flutter.upi.launch", "no_background_observed")
        }
        emit("flutter.upi.launch", "navigation_observed", ["intent_url_present": true,
             "intent_scheme": scheme == "upi" ? "upi" : "other"])
    }

    func webError(_ error: Error) {
        let e = error as NSError
        var stage = "navigation_failed"
        if e.domain == NSURLErrorDomain {
            switch e.code {
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: stage = "dns_resolution_failed"
            case NSURLErrorTimedOut: stage = "connection_timeout"
            case NSURLErrorCannotConnectToHost, NSURLErrorNotConnectedToInternet: stage = "connection_failed"
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid: stage = "ssl_error"
            case NSURLErrorCancelled: stage = "navigation_cancelled"
            default: break
            }
        }
        var fields: [String: Any] = ["error_code": e.code]
        if let host = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.host,
           host == "razorpay.com" || host.hasSuffix(".razorpay.com") {
            fields["hostname"] = host
        }
        emit("flutter.checkout.webview_error", stage, fields)
    }
}
