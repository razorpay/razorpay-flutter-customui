import Foundation

/// Read only the fields used by Flutter from the native CustomUI response.
enum UPISettingsCache {
    static func read(from defaults: UserDefaults = .standard) -> String? {
        guard let cached = defaults.dictionary(forKey: "rzp_remote_config"),
              let flags = cached["flutter_upi"] as? [String: Any] else { return nil }
        var result = ["flutter_upi": flags]
        if let analytics = cached["analytics"] as? [String: Any],
           let lumberjack = analytics["lumberjack"] as? [String: Any] {
            let fields = lumberjack.filter { ["key", "sdk_identifier", "isLumberjackEnabled"].contains($0.key) }
            result["analytics"] = ["lumberjack": fields]
        }
        guard JSONSerialization.isValidJSONObject(result),
              let data = try? JSONSerialization.data(withJSONObject: result) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
