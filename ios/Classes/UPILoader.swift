import UIKit
import WebKit

/// The local page is presentation only. Native controls and the payment
/// lifecycle stay usable while it loads, or if the web process goes away.
final class UPILoader: UIView, WKNavigationDelegate {
    private weak var presenter: UIViewController?
    private weak var confirmation: UIAlertController?
    private let fallback = UIStackView()
    private let body = UIView()
    private var page: WKWebView?
    private lazy var cancelItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self,
                                                  action: #selector(showConfirmation))
    var signal: ((String) -> Void)?

    init(presenter: UIViewController, asset: String, displayLogo: Bool) {
        super.init(frame: presenter.view.bounds)
        self.presenter = presenter
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        accessibilityViewIsModal = true
        backgroundColor = .white
        if #available(iOS 13.0, *) { overrideUserInterfaceStyle = .light }
        let message = UILabel()
        message.text = "Processing Payment"
        message.font = .preferredFont(forTextStyle: .title2)
        message.adjustsFontForContentSizeCategory = true
        message.textAlignment = .center
        message.numberOfLines = 0
        message.textColor = UIColor(red: 0.06, green: 0.16, blue: 0.32, alpha: 1)
        let bar = UINavigationBar()
        let item = UINavigationItem(title: "Authorize Payment")
        item.leftBarButtonItem = cancelItem
        bar.setItems([item], animated: false)
        bar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        let spinner = UIActivityIndicatorView(style: .gray)
        spinner.startAnimating()
        fallback.axis = .vertical
        fallback.spacing = 16
        fallback.addArrangedSubview(spinner)
        fallback.addArrangedSubview(message)
        fallback.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(fallback)
        let stack = UIStackView(arrangedSubviews: [bar, body])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let boundsGuide: UILayoutGuide
        if #available(iOS 11.0, *) {
            boundsGuide = safeAreaLayoutGuide
        } else {
            boundsGuide = layoutMarginsGuide
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: boundsGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: boundsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: boundsGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: boundsGuide.bottomAnchor),
            fallback.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            fallback.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 24),
            fallback.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -24)
        ])
        // Keep the loader below UIKit's modal presentation layer.
        presenter.view.addSubview(self)
        load(asset: asset, displayLogo: displayLogo)
    }

    required init?(coder: NSCoder) { return nil }

    private func load(asset: String, displayLogo: Bool) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let url = Bundle.main.url(forResource: asset, withExtension: nil),
                  let html = try? String(contentsOf: url, encoding: .utf8) else { return }
            let logoURL = url.deletingPathExtension().appendingPathExtension("png")
            let logo = displayLogo ? (try? Data(contentsOf: logoURL))?.base64EncodedString() : nil
            let template = html
                .replacingOccurrences(of: "{{branding}}", with: logo == nil ? "no-logo" : "")
                .replacingOccurrences(of: "{{logo}}", with: logo ?? "")
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.window != nil else { return }
                let config = WKWebViewConfiguration()
                config.preferences.javaScriptEnabled = false
                config.websiteDataStore = .nonPersistent()
                let page = WKWebView(frame: self.body.bounds, configuration: config)
                page.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                page.navigationDelegate = self
                page.alpha = 0
                if #available(iOS 11.0, *) { page.scrollView.contentInsetAdjustmentBehavior = .never }
                self.body.addSubview(page)
                self.page = page
                page.loadHTMLString(template, baseURL: nil)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.alpha = 1
        fallback.isHidden = true
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.removeFromSuperview()
        page = nil
        fallback.isHidden = false
    }

    @objc private func showConfirmation() {
        guard let presenter = presenter, window != nil, cancelItem.isEnabled,
              confirmation == nil, presenter.presentedViewController == nil else { return }
        let alert = RazorpayDelegate.cancellationAlert { [weak self] in
            guard let self = self, self.window != nil, self.cancelItem.isEnabled else { return }
            self.cancelItem.isEnabled = false
            self.signal?("cancel")
        }
        confirmation = alert
        presenter.present(alert, animated: true)
        signal?("back")
    }

    func dismiss() {
        signal = nil
        confirmation?.dismiss(animated: false)
        removeFromSuperview()
    }
}
