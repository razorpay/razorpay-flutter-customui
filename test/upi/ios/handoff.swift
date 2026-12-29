// Run from the plugin root on macOS:
// cat ios/Classes/UPIHandoff.swift test/upi/ios/handoff.swift | swift -
import Foundation

let query = "pa=test%40upi&tr=123&tn=One%20%26%20Two&sign=a+b%2F%3D"
let intent = "upi://pay?" + query
for (name, prefix) in ["google_pay": "tez://upi/pay", "gpay": "tez://upi/pay",
                       "phonepe": "phonepe://pay", "paytm": "paytmmp://upi/pay"] {
    let app = UPIApp(name)!
    let target = app.destination(intent, check: true) { _ in true }
    precondition(target?.absoluteString == prefix + "?" + query)
    precondition(app.destination(intent, check: true) { _ in false } == nil)
    let unchecked = app.destination(intent, check: false) { _ in fatalError("unexpected availability check") }
    precondition(unchecked == target)
    for invalid in ["upi://pay?", "upi://pay", "https://pay?pa=test", "upi://mandate?pa=test",
                    "upi://pay?pa=test#other", "upi://pay?pa=%zz", "upi://pay?tr=123",
                    "upi://pay?pa", "upi://pay?pa=", "upi://pay?pa=%20",
                    "upi://pay?pa=first&pa=second", "upi://pay?pa=first&p%61=second",
                    "upi://pay?pa=first&PA=second", "upi://pay?pa=&pa=valid"] {
        precondition(app.destination(invalid, check: false) { _ in true } == nil)
    }
}
precondition(UPIApp("unknown") == nil)
precondition(UPIApp("gpay")?.shortcode == "google_pay")

let handoff = UPIHandoff(id: "local123")
precondition(!handoff.pause() && !handoff.activate())
precondition(handoff.requestOpen() && !handoff.requestOpen())
precondition(!handoff.opened(true) && !handoff.activate())
precondition(handoff.pause() && !handoff.pause())
precondition(handoff.activate() && !handoff.activate())

let early = UPIHandoff(id: "local124")
precondition(early.requestOpen() && early.pause() && !early.activate())
precondition(early.opened(true) && !early.activate())

let rejected = UPIHandoff(id: "local125")
precondition(rejected.requestOpen() && rejected.pause())
precondition(!rejected.opened(false) && !rejected.activate())

let cancelled = UPIHandoff(id: "local126")
cancelled.cancel()
precondition(!cancelled.requestOpen())

let pending = UPIHandoff(id: "local127")
precondition(pending.requestOpen() && pending.pause())
pending.cancel()
precondition(!pending.opened(true) && !pending.activate())
print("iOS UPI destination and handoff checks passed")
