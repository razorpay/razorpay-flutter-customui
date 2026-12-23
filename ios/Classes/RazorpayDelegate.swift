import Flutter
import Razorpay
import WebKit

class RazorpayDelegate: NSObject {  

    var pendingResult: FlutterResult!
    private var razorpay: RazorpayCheckout?
    private var isPaymentInProgress = false
    var navController: UINavigationController?
    var webView: WKWebView?
    var parentVC = UIViewController()

    // Separate result for Amazon Pay linking — avoids race conditions with
    // the shared pendingResult which can be overwritten by concurrent utility calls.
    var amazonPayResult: FlutterResult?

    /// Nil when the app has not added the razorpay-applepay-pod pod. Kept across payments.
    private lazy var applePayPlugin: ApplePayPlugin? = RazorpayDelegate.makeApplePayPlugin()

    /// Scene-aware key window. `UIApplication.shared.keyWindow` is nil on iOS 13+ for many apps.
    private static func keyWindow() -> UIWindow? {
        if #available(iOS 13.0, *) {
            for scene in UIApplication.shared.connectedScenes {
                guard let windowScene = scene as? UIWindowScene else { continue }
                if let w = windowScene.windows.first(where: { $0.isKeyWindow }) {
                    return w
                }
            }
            if let windowScene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene }).first {
                return windowScene.windows.first
            }
        }
        return UIApplication.shared.keyWindow
    }

    private static func topViewControllerForPresentation() -> UIViewController? {
        guard var vc = keyWindow()?.rootViewController else { return nil }
        while let presented = vc.presentedViewController {
            vc = presented
        }
        return vc
    }

    public func submit(options: Dictionary<String, Any>, result: @escaping FlutterResult) {
        guard !isPaymentInProgress else {
            result(["error": "Payment already in progress"] as NSDictionary)
            return
        }
        isPaymentInProgress = true
        pendingResult = result
        let key = options["key"] as? String ?? ""
        let isApplePay = Self.isApplePayPayment(options)

        if isApplePay {
            guard applePayPlugin != nil else {
                let message = "Apple Pay is not available: add the razorpay-applepay-pod pod to your Podfile."
                onPaymentError(0, description: message,
                               andData: ["error": ["code": "DEVICE_NOT_SUPPORTED", "description": message]])
                return
            }
            // A checkout set up by an earlier initilizeSDK may lack the plugin; start one that has it.
            if razorpay?.applePay == nil {
                razorpay = nil
            }
        }

        self.initilizeSDK(withKey: key, result: result, forApplePay: isApplePay)

        var tempOptions = options
        if let isCredPayment = tempOptions["provider"] as? String, isCredPayment == "cred" {
            tempOptions["app_present"] = 0
        }
        // Apple Pay sends these options to create/ajax as they are; FRAMEWORK is only for the webview flow.
        if !isApplePay {
            tempOptions["FRAMEWORK"] = "flutter"
        }
        tempOptions.removeValue(forKey: "key")

        // `initilizeSDK` creates `navController` inside `DispatchQueue.main.async`, so
        // authorize+present must run *after* that work (and use a real window, not
        // deprecated `keyWindow` which is often nil).
        DispatchQueue.main.async { [self] in
            self.razorpay?.authorize(tempOptions)
            // Apple Pay shows its own sheet; the webview screen would sit empty behind it.
            if !isApplePay, let navCtrl = self.navController {
                navCtrl.modalPresentationStyle = .fullScreen
                Self.topViewControllerForPresentation()?.present(navCtrl, animated: true, completion: nil)
            }
        }
    }

    public func payWithCred(options: Dictionary<String, Any>, result: @escaping FlutterResult) {
        guard !isPaymentInProgress else {
            result(["error": "Payment already in progress"] as NSDictionary)
            return
        }
        isPaymentInProgress = true
        self.pendingResult = result
        let key = options["key"] as? String ?? ""
        self.initilizeSDK(withKey: key, result: result)

        var tempOptions = options
        tempOptions["app_present"] = 1
        tempOptions.removeValue(forKey: "key")

        DispatchQueue.main.async { [self] in
            if let navCtrl = self.navController {
                navCtrl.modalPresentationStyle = .fullScreen
                Self.topViewControllerForPresentation()?.present(navCtrl, animated: true, completion: nil)
            }
            self.razorpay?.payWithCred(
                withOptions: tempOptions,
                withSuccessCallback: { onSuccess in
                    self.pendingResult(onSuccess)
                    self.isPaymentInProgress = false
                },
                andFailureCallback: { onFailure in
                    self.pendingResult(onFailure)
                    self.isPaymentInProgress = false
                })
        }
    }
    
    public func changeApiKey(key: String, result: @escaping FlutterResult) {
        self.razorpay?.changeApiKey(key)
    }
    
    public func getBankLogoUrl(value: String, result: @escaping FlutterResult) {
        self.pendingResult = result
        let bankLogo = self.razorpay?.getBankLogo(havingBankCode: value)
        self.pendingResult(bankLogo?.absoluteString)
    }
    
    public func getCardNetwork(value: String, result: @escaping FlutterResult) {
        self.pendingResult = result
        let cardNetwork = self.razorpay?.getCardNetwork(fromCardNumber: value)
        self.pendingResult(cardNetwork)
    }
    
    public func getPaymentMethods(result: @escaping FlutterResult) {
        self.pendingResult = result
        RazorpayCheckout.getPaymentMethods(withOptions: nil, withSuccessCallback: { successResponse in
            self.pendingResult(successResponse  as NSDictionary)
        }, andFailureCallback: { errorResponse in
            self.pendingResult(errorResponse)
        })
    }
    
    public func getRecommendedInstruments(options: [String: Any], result: @escaping FlutterResult) {
        self.pendingResult = result
        RazorpayCheckout.getRecommendedInstruments(withOptions: options, withSuccessCallback: { successResponse in
            self.pendingResult(successResponse as NSDictionary)
        }, andFailureCallback: { errorResponse in
            self.pendingResult(errorResponse)
        })
    }

    public func getAppsWhichSupportUpi(result: @escaping FlutterResult) {
        self.pendingResult = result
        RazorpayCheckout.getAppsWhichSupportUpi(handler: { [weak self] supportedApps in
            self?.pendingResult(supportedApps)
        })
    }
    
    public func isCredAppAvailable(result: @escaping FlutterResult) {
        self.pendingResult = result
        let credURIScheme = "credpay://" // This will open CRED URL.
        if let urlString = credURIScheme.addingPercentEncoding(withAllowedCharacters: NSCharacterSet.urlQueryAllowed) {
            if let credURL = URL(string: urlString) {
                if UIApplication.shared.canOpenURL(credURL) {
                    self.pendingResult(true)
                }
            }
        }
        self.pendingResult(false)
    }
    
    public func getSubscriptionAmount(subscriptionId: String, result: @escaping FlutterResult) {
        self.pendingResult = result
        RazorpayCheckout.getSubscriptionAmount(havingSubscriptionId: subscriptionId, withSuccessCallback: { [weak self] successResponse in
            self?.pendingResult(successResponse)
        }, andFailureCallback: { [weak self] errorResponse in
            self?.pendingResult(errorResponse)
        })
    }
    
    public func getWalletLogoUrl(value: String, result: @escaping FlutterResult) {
        self.pendingResult = result
        let walletLogoUrl = self.razorpay?.getWalletLogo(havingWalletName: value)
        pendingResult(walletLogoUrl?.absoluteString)
    }
    
    public func getCardNetworkLength(network: String, result: @escaping FlutterResult) {
        self.pendingResult = result
        let cardNetworkLenght = self.razorpay?.getCardNetworkLength(ofNetwork: network)
        pendingResult(cardNetworkLenght)
    }
    
    public func isValidCardNumber(value: String, result: @escaping FlutterResult) {
        self.pendingResult = result
        pendingResult(self.razorpay?.isCardValid(value))
    }
    
    public func isValidVpa(value: String, result: @escaping FlutterResult) {
        self.pendingResult = result
        self.razorpay?.isValidVpa(value, withSuccessCallback: { successResponse in
           self.pendingResult(successResponse  as NSDictionary)
        }, withFailure: { errorResponse in
            self.pendingResult(errorResponse)
        })
    }
    
    private func close() {
        isPaymentInProgress = false
        razorpay?.close()
        if (self.webView != nil) {
            webView?.stopLoading()
        }

        webView = nil
        razorpay = nil

        if (self.navController != nil) {
            DispatchQueue.main.async {
                self.navController?.dismiss(animated: true, completion: nil)
            }
        }
    }
}

//MARK: Initial Setup:
extension RazorpayDelegate {
    
    private func configureWebView() {
        let configuration = WKWebViewConfiguration()
        self.webView = WKWebView(frame: parentVC.view.frame, configuration: configuration)
        self.webView?.navigationDelegate = self
        self.webView?.isOpaque = false
        self.webView?.backgroundColor = UIColor.white
    }
    
    public func initilizeSDK(withKey key: String, result: @escaping FlutterResult, forApplePay: Bool = false) {
            
        guard self.razorpay == nil else { return }
        
        pendingResult = result
        self.configureWebView()
        if let unwrappedWebView = self.webView {
            // Each init starts a new analytics session, so init once with the plugin this checkout
            // needs. The SDK keeps a plugin attached by an earlier init, so an app can link both
            // Amazon Pay and Apple Pay.
            //
            // If the app links the razorpay-apay-wallet-paylater pod, init through the Amazon-aware
            // initializer. It sets the plugin on BOTH SDK layers: the wrapper's `amazonPlugin`
            // (used for linking) and the inner RazorpayCustom `amazonPay` (used by decidePolicyFor
            // to hand amazon.in navigations to the Amazon SDK). Setting only the wrapper's
            // `amazonPlugin` after a plain init leaves the inner one nil, so the Amazon page loads
            // inside the webview and the user is never returned to checkout.
            if !forApplePay, let amazonPlugin = Self.makeAmazonPlugin() {
                // initiate(key_id:) must run before authorization, otherwise Razorpay's
                // backend returns "Required fields in state missing" after linking.
                amazonPlugin.initiate(key_id: key)
                self.razorpay = RazorpayCheckout.initWithKey(key, andDelegate: self, withPaymentWebView: unwrappedWebView, amazonPlugin: amazonPlugin)
                // Apple Pay's canMakePayment needs the key even when Amazon Pay sets up this checkout.
                applePayPlugin?.initiate(key_id: key)
            } else if let applePayPlugin = applePayPlugin {
                self.razorpay = RazorpayCheckout.initWithKey(key, andDelegate: self, withPaymentWebView: unwrappedWebView, ApplePay: applePayPlugin)
            } else {
                self.razorpay = RazorpayCheckout.initWithKey(key, andDelegate: self, withPaymentWebView: unwrappedWebView)
            }

            DispatchQueue.main.async {
                let cancelButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(self.handleCancelTap(sender:)))
                
                self.parentVC.view.addSubview(unwrappedWebView)
                
                if self.parentVC.navigationController?.navigationBar != nil {
                    self.navController = self.parentVC.navigationController
                } else {
                    self.navController = UINavigationController(rootViewController: self.parentVC)
                }
                
                self.parentVC.title = "Authorize Payment"
                self.parentVC.navigationItem.leftBarButtonItem = cancelButtonItem
                
                self.parentVC.view.autoresizingMask = [.flexibleLeftMargin,
                    .flexibleRightMargin,
                    .flexibleBottomMargin,
                    .flexibleTopMargin,
                    .flexibleHeight,
                    .flexibleWidth
                ]
                
                unwrappedWebView.autoresizingMask = [.flexibleLeftMargin,
                    .flexibleRightMargin,
                    .flexibleBottomMargin,
                    .flexibleTopMargin,
                    .flexibleHeight,
                    .flexibleWidth
                ]
            }
        }
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.handleIntentCallback(_:)), name:NSNotification.Name(rawValue: "CRED_CALLBACK_NOTIFICATION"), object: nil)
    }
}

//MARK: Helper Methods:
extension RazorpayDelegate {
    
    @objc func handleIntentCallback(_ notification: NSNotification) {
            if let dict = notification.userInfo {
                if let uriScheme = dict["response"] as? String {
                    DispatchQueue.main.async {
                        do {
                            try self.razorpay?.publishUri(with: uriScheme)
                        } catch {
                            // Non-fatal: log so failures are visible during debugging.
                            NSLog("[RazorpayFlutter] publishUri failed for UPI intent callback: %@", error.localizedDescription)
                        }
                }
            }
        }
    }
    
    @objc
    func handleCancelTap(sender: UIBarButtonItem) {
        let alertController = UIAlertController(title: "Alert!", message: "Are you sure you want to cancel the transaction ?", preferredStyle: .alert)
        let yesAction = UIAlertAction(title: "Yes, Cancel", style: .destructive) { cancelAction in
            self.razorpay?.userCancelledPayment()
            self.pendingResult(["error": "Payment cancelled by user"] as NSDictionary)
            self.close()
        }
        let stayOn = UIAlertAction(title: "No", style: .default, handler: nil)
        alertController.addAction(yesAction)
        alertController.addAction(stayOn)
        self.parentVC.present(alertController, animated: true, completion: nil)
    }
}

extension RazorpayDelegate: WKNavigationDelegate {

    // Required for Amazon Pay wallet / PayLater on iOS: the SDK intercepts amazon.in navigations
    // here and hands them to the Amazon Pay SDK. All other navigations are allowed as before.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let razorpay = self.razorpay else {
            decisionHandler(.allow)
            return
        }
        razorpay.webView(webView, decidePolicyFor: navigationAction, handler: decisionHandler)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        self.razorpay?.webView(webView, didCommit: navigation)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        self.razorpay?.webView(webView, didFinish: navigation)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.razorpay?.webView(webView, didFail: navigation, withError: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.razorpay?.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }
}

extension RazorpayDelegate: RazorpayPaymentCompletionProtocol {

    func onPaymentSuccess(_ payment_id: String, andData response: [AnyHashable : Any]) {
        pendingResult(response as NSDictionary)
        self.close()
    }

    func onPaymentError(_ code: Int32, description str: String, andData response: [AnyHashable : Any]) {
        // The SDK often reports the reason only via `code`/`description` with an empty `response`
        // (e.g. "UPI App is/are not Available"). Add them when absent so Dart receives the reason;
        // existing keys are left untouched.
        var errorResponse = response
        if errorResponse["code"] == nil {
            errorResponse["code"] = Int(code)
        }
        if errorResponse["description"] == nil {
            errorResponse["description"] = str
        }
        pendingResult(errorResponse as NSDictionary)
        self.close()
    }
}

// MARK: - Amazon Pay Link-n-Pay
extension RazorpayDelegate {

    public func amazonPayStartAuthorization(customerId: String, result: @escaping FlutterResult) {
        // Store in dedicated property — NOT pendingResult — to avoid race conditions
        // with concurrent utility calls (getPaymentMethods, isValidVpa, etc.)
        guard let rzp = self.razorpay else {
            result(["type": "error", "data": ["code": -1, "message": "SDK not initialized. Call initilizeSDK first."]])
            return
        }

        let pluginSelector = NSSelectorFromString("amazonPlugin")
        guard rzp.responds(to: pluginSelector),
              let amazonModule = rzp.perform(pluginSelector)?.takeUnretainedValue() as? NSObject else {
            result(["type": "error", "data": [
                "code": -2,
                "message": "Amazon Pay plugin not available. Add razorpay-apay-wallet-paylater pod."
            ]])
            return
        }

        self.amazonPayResult = result

        let sel = NSSelectorFromString("startAuthorizationWithCustomerId:amazonAuthorizationDelegate:")
        if amazonModule.responds(to: sel) {
            amazonModule.perform(sel, with: customerId, with: self)
        } else {
            result(["type": "error", "data": [
                "code": -3,
                "message": "startAuthorizationWithCustomerId:amazonAuthorizationDelegate: not found"
            ]])
            self.amazonPayResult = nil
        }
    }

    /// AmazonAuthorizationDelegate — called on linking success.
    /// Matches: func onLinkingSuccessful() in RazorpayPublicProtocols.swift
    /// `dynamic` ensures the selector is always registered in the ObjC runtime.
    @objc dynamic func onLinkingSuccessful() {
        let reply: [String: Any] = [
            "type": "success",
            "data": ["status": "linked"]
        ]
        amazonPayResult?(reply)
        amazonPayResult = nil
    }

    /// AmazonAuthorizationDelegate — called on linking failure.
    /// Matches: func onLinkingFailed(_ code: String, description: String) in RazorpayPublicProtocols.swift
    @objc dynamic func onLinkingFailed(_ code: String, description: String) {
        let reply: [String: Any] = [
            "type": "error",
            "data": ["code": code, "message": description]
        ]
        amazonPayResult?(reply)
        amazonPayResult = nil
    }

    public func isAmazonPayAvailable(result: @escaping FlutterResult) {
        guard let rzp = self.razorpay else {
            result(false)
            return
        }
        let pluginSelector = NSSelectorFromString("amazonPlugin")
        if rzp.responds(to: pluginSelector),
           let plugin = rzp.perform(pluginSelector)?.takeUnretainedValue() {
            result(plugin is NSObject)
        } else {
            result(false)
        }
    }

    /// Returns the Amazon Pay plugin when the razorpay-apay-wallet-paylater pod is linked, else nil.
    /// AmazonWalletPaylater.pluginInstance() is non-@objc, so the entity is created by class name.
    static func makeAmazonPlugin() -> AmazonWalletPaylaterProtocol? {
        guard let entityCls = NSClassFromString("RazorpayApayWalletPaylater.WalletPaylaterEntity") as? NSObject.Type else {
            return nil
        }
        return entityCls.init() as? AmazonWalletPaylaterProtocol
    }

    /// Hands an `amzn-<bundle id>://` redirect to the Amazon Pay SDK, which dismisses its
    /// browser and fires the charge callback that loads the gateway redirect in the webview.
    /// Returns false for non-Amazon URLs or when the Amazon pod is not linked.
    static func handleAmazonPayRedirect(_ url: URL, sourceApplication: String?) -> Bool {
        guard url.scheme?.hasPrefix("amzn-") == true,
              let amazonPayCls = NSClassFromString("AmazonPay") as? NSObject.Type else {
            return false
        }
        let sharedSel = NSSelectorFromString("sharedInstance")
        let handleSel = NSSelectorFromString("handleRedirectURL:sourceApplication:")
        guard amazonPayCls.responds(to: sharedSel),
              let amazonPay = amazonPayCls.perform(sharedSel)?.takeUnretainedValue() as? NSObject,
              amazonPay.responds(to: handleSel) else {
            return false
        }
        // handleRedirectURL returns BOOL, so call through a typed IMP rather than perform(_:with:with:).
        typealias HandleRedirect = @convention(c) (AnyObject, Selector, NSURL, NSString) -> Bool
        let handle = unsafeBitCast(amazonPay.method(for: handleSel), to: HandleRedirect.self)
        return handle(amazonPay, handleSel, url as NSURL, (sourceApplication ?? "") as NSString)
    }
}

// MARK: - Apple Pay
extension RazorpayDelegate {

    /// Resolves true only when this merchant has Apple Pay enabled and Apple Wallet holds a card
    /// the merchant accepts. False when the pod is not linked or initilizeSDK has not run yet.
    public func applePayCanMakePayment(result: @escaping FlutterResult) {
        guard let applePayPlugin = applePayPlugin else {
            result(false)
            return
        }
        applePayPlugin.canMakePayment { canPay in
            DispatchQueue.main.async { result(canPay) }
        }
    }

    /// Returns the Apple Pay plugin when the razorpay-applepay-pod pod is linked, else nil.
    static func makeApplePayPlugin() -> ApplePayPlugin? {
        guard let entityCls = NSClassFromString("RazorpayApplePay.ApplePayEntity") as? NSObject.Type else {
            return nil
        }
        return entityCls.init() as? ApplePayPlugin
    }

    /// The same check the SDK's authorize() uses to route a payment to Apple Pay.
    static func isApplePayPayment(_ options: [String: Any]) -> Bool {
        let app = options["app"] as? [String: Any]
        return options["method"] as? String == "card" && app?["name"] as? String == "apple_pay"
    }
}
