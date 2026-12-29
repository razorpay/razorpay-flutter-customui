import CoreLocation
import CoreTelephony
import Flutter
import Network
import UIKit

final class UPIChannel: NSObject {
    private let channel: FlutterMethodChannel
    private weak var registrar: NSObject?
    private var attempt: UPIHandoff?
    private var loader: UPILoader?
    private let loaderAsset: String

    init(registrar: FlutterPluginRegistrar) {
        loaderAsset = registrar.lookupKey(forAsset: "assets/upi_loader.html", fromPackage: "razorpay_flutter_customui")
        channel = FlutterMethodChannel(name: "razorpay_flutter_customui/upi",
                                       binaryMessenger: registrar.messenger())
        self.registrar = registrar as? NSObject
        super.init()
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self = self else { return result(false) }
            self.handle(call, result: result)
        }
    }

    func detach() {
        channel.setMethodCallHandler(nil)
        dismiss()
    }

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any] else { return result(false) }
        switch call.method {
        case "settings":
            return result(UPISettingsCache.read())
        case "context":
            return context(selection: args["app"] as? String ?? "", result: result)
        case "read", "write":
            guard let key = args["key"] as? String, !key.isEmpty else { return result(false) }
            let name = "com.razorpay.flutter.upi." + key
            if call.method == "read" { return result(UserDefaults.standard.string(forKey: name)) }
            UserDefaults.standard.set(args["value"] as? String, forKey: name)
            return result(true)
        default: break
        }

        guard let id = args["local_payment_id"] as? String, !id.isEmpty else { return result(false) }
        if call.method == "show" {
            guard attempt == nil, let window = hostWindow(),
                  var presenter = window.rootViewController else { return result(false) }
            while let next = presenter.presentedViewController { presenter = next }
            guard !(presenter is UIAlertController), !presenter.isBeingDismissed,
                  presenter.viewIfLoaded?.window === window else { return result(false) }
            let handoff = UPIHandoff(id: id)
            attempt = handoff
            loader = UPILoader(presenter: presenter, asset: loaderAsset,
                               displayLogo: args["display_logo"] as? Bool ?? true)
            loader?.signal = { [weak self] kind in
                guard self?.attempt === handoff else { return }
                if kind == "cancel" { handoff.cancel() }
                self?.signal(kind)
            }
            observe(window)
            return result(true)
        }
        guard let handoff = attempt, handoff.id == id else { return result(false) }
        switch call.method {
        case "checking":
            // Keep the original Custom Checkout page in place while Dart polls.
            result(true)
        case "dismiss":
            dismiss()
            result(true)
        case "open":
            let application = UIApplication.shared
            guard let selection = args["app"] as? String, let app = UPIApp(selection),
                  let intent = args["intent_url"] as? String,
                  let url = app.destination(intent, check: args["app_checks"] as? Bool ?? true,
                                            canOpen: application.canOpenURL),
                  loader?.window != nil, handoff.requestOpen() else { return result(false) }
            application.open(url, options: [:]) { [weak self] success in
                guard let self = self, self.attempt === handoff else { return result(false) }
                result(success)
                if handoff.opened(success) { self.signal("active") }
            }
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func hostWindow() -> UIWindow? {
        // Older Flutter registrars predate viewController.
        if let registrar = registrar, registrar.responds(to: NSSelectorFromString("viewController")),
           let viewController = registrar.value(forKey: "viewController") as? UIViewController {
            return viewController.viewIfLoaded?.window
        }
        if #available(iOS 13.0, *) {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .filter { $0.activationState == .foregroundActive }
            guard scenes.count == 1 else { return nil }
            return scenes.first?.windows.first { $0.isKeyWindow }
        }
        return UIApplication.shared.keyWindow
    }

    private func observe(_ window: UIWindow) {
        let center = NotificationCenter.default
        if #available(iOS 13.0, *), let scene = window.windowScene {
            center.addObserver(self, selector: #selector(pause), name: UIScene.willDeactivateNotification, object: scene)
            center.addObserver(self, selector: #selector(activate), name: UIScene.didActivateNotification, object: scene)
        } else {
            center.addObserver(self, selector: #selector(pause), name: UIApplication.willResignActiveNotification, object: nil)
            center.addObserver(self, selector: #selector(activate), name: UIApplication.didBecomeActiveNotification, object: nil)
        }
    }

    @objc private func pause() {
        if attempt?.pause() == true { signal("paused") }
    }

    @objc private func activate() {
        if attempt?.activate() == true { signal("active") }
    }

    private func signal(_ kind: String) {
        guard let id = attempt?.id else { return }
        channel.invokeMethod("signal", arguments: ["local_payment_id": id, "kind": kind])
    }

    private func dismiss() {
        NotificationCenter.default.removeObserver(self)
        loader?.dismiss()
        loader = nil
        attempt = nil
    }

    private func context(selection: String, result: @escaping FlutterResult) {
        let info = Bundle.main.infoDictionary ?? [:]
        var fields = [
            "package_name": Bundle.main.bundleIdentifier ?? "",
            "app_name": info["CFBundleName"] as? String ?? info["CFBundleDisplayName"] as? String ?? "",
            "app_version": info["CFBundleShortVersionString"] as? String ?? "",
            "os_version": UIDevice.current.systemVersion,
            "device_manufacturer": "Apple",
            "device_model": UIDevice.current.model,
            "locale": Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
        ]
        // Initialization and unknown selections need only the app metadata.
        guard let app = UPIApp(selection) else { return result(fields) }
        fields["app"] = app.shortcode
        fields["cellular_network_type"] = cellularType()
        fields["data_network_type"] = "unknown"
        // Only use an already-authorized cached fix. Never prompt or wait.
        let location = CLLocationManager()
        let status: CLAuthorizationStatus
        if #available(iOS 14.0, *) { status = location.authorizationStatus }
        else { status = CLLocationManager.authorizationStatus() }
        if (status == .authorizedWhenInUse || status == .authorizedAlways),
           let coordinate = location.location?.coordinate {
            fields["location"] = "\(coordinate.latitude),\(coordinate.longitude)"
        }
        if #available(iOS 12.0, *) {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                monitor.pathUpdateHandler = nil
                monitor.cancel()
                if path.status == .satisfied {
                    if path.usesInterfaceType(.wifi) { fields["data_network_type"] = "wifi" }
                    if path.usesInterfaceType(.cellular) { fields["data_network_type"] = "cellular" }
                }
                result(fields)
            }
            monitor.start(queue: .main)
        } else {
            result(fields)
        }
    }

    private func cellularType() -> String {
        let info = CTTelephonyNetworkInfo()
        let radio: String?
        if #available(iOS 12.0, *) {
            radio = info.serviceCurrentRadioAccessTechnology?.values.first
        } else {
            radio = info.currentRadioAccessTechnology
        }
        switch radio {
        case CTRadioAccessTechnologyGPRS?, CTRadioAccessTechnologyEdge?, CTRadioAccessTechnologyCDMA1x?: return "2G"
        case CTRadioAccessTechnologyWCDMA?, CTRadioAccessTechnologyHSDPA?, CTRadioAccessTechnologyHSUPA?,
             CTRadioAccessTechnologyCDMAEVDORev0?, CTRadioAccessTechnologyCDMAEVDORevA?,
             CTRadioAccessTechnologyCDMAEVDORevB?, CTRadioAccessTechnologyeHRPD?: return "3G"
        case CTRadioAccessTechnologyLTE?: return "4G"
        default: return "N.A"
        }
    }
}
