import Foundation

/// Regular UPI Intent only. Keep this list aligned with the native iOS
/// availableApps mapping. Unrecognized selections stay on the SDK route.
struct UPIApp {
    let shortcode: String
    private let prefix: String

    init?(_ selection: String) {
        let code = selection == "gpay" ? "google_pay" : selection
        switch code {
        case "google_pay": prefix = "tez://upi/pay"
        case "phonepe", "kotakbank": prefix = "\(code)://pay"
        case "paytm": prefix = "paytmmp://upi/pay"
        case "fampay": prefix = "in.fampay.app://upi/pay"
        case "mobikwik", "freecharge", "navi", "kiwi", "payzapp", "jupiter",
             "sbiyono", "whatsapp", "bobupi", "myjio", "omnicard", "shriramone",
             "indusmobile", "bhim", "popclubapp":
            prefix = "\(code)://upi/pay"
        default: return nil
        }
        shortcode = code
    }

    func destination(_ intent: String, check: Bool, canOpen: (URL) -> Bool) -> URL? {
        // Validate decoded items without rewriting the signed query.
        let parts = intent.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, ["upi://pay", "upi://pay/"].contains(parts[0].lowercased()),
              !parts[1].isEmpty, !parts[1].contains("#"),
              let url = URL(string: "\(prefix)?\(parts[1])"),
              url.query == String(parts[1]),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let payees = items.filter { $0.name.lowercased() == "pa" }
        guard payees.count == 1, payees[0].name == "pa",
              let payee = payees[0].value, !payee.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !check || canOpen(url) else { return nil }
        return url
    }
}

/// One instance per attempt. iOS can reactivate before the asynchronous
/// open completion. Wait for both, and ignore duplicate notifications.
final class UPIHandoff {
    let id: String
    private var requested = false
    private var cancelled = false
    private var accepted = false
    private var paused = false
    private var returned = false
    private var delivered = false

    init(id: String) { self.id = id }

    func cancel() { cancelled = true }

    func requestOpen() -> Bool {
        guard !cancelled, !requested else { return false }
        requested = true
        return true
    }

    func pause() -> Bool {
        guard !cancelled, requested, !paused else { return false }
        paused = true
        return true
    }

    func activate() -> Bool {
        guard paused else { return false }
        returned = true
        return consumeReturn()
    }

    func opened(_ success: Bool) -> Bool {
        accepted = success
        return consumeReturn()
    }

    private func consumeReturn() -> Bool {
        guard !cancelled, accepted, returned, !delivered else { return false }
        delivered = true
        return true
    }
}
