import UIKit
import Flutter

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
        GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    }

    override func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey : Any] = [:]) -> Bool {
        // Let plugins handle the URL first (e.g. Amazon Pay's amzn-<bundle id>:// redirect).
        // Without calling super, FlutterAppDelegate never forwards openURL to plugins.
        if super.application(app, open: url, options: options) {
            return true
        }
        Self.forwardCredCallback(url)
        return true
    }

    static func forwardCredCallback(_ url: URL) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
            NotificationCenter.default.post(name: NSNotification.Name(rawValue: "CRED_CALLBACK_NOTIFICATION"),
                                            object: nil, userInfo: ["response": url.absoluteString])
        }
    }
}

class SceneDelegate: FlutterSceneDelegate {
    override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        super.scene(scene, openURLContexts: contexts)
        // The example's CRED return scheme is separate from the Amazon Pay plugin.
        for context in contexts where context.url.scheme?.lowercased() == "fluttercustomui" {
            AppDelegate.forwardCredCallback(context.url)
        }
    }
}
