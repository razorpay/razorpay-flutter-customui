import Foundation

let suite = "upi-test-" + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
let key = "rzp_remote_config"
precondition(UPISettingsCache.read(from: defaults) == nil)
defaults.set("invalid", forKey: key)
precondition(UPISettingsCache.read(from: defaults) == nil)
defaults.set(["flutter_upi": ["enabled": true], "other": 1,
              "analytics": ["lumberjack": ["sdk_identifier": "example", "other": 1]]] as [String: Any], forKey: key)
let raw = UPISettingsCache.read(from: defaults)!
let result = try! JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any]
precondition((result["flutter_upi"] as? [String: Bool])?["enabled"] == true)
precondition(raw.contains("example") && !raw.contains("other"))
precondition(defaults.dictionary(forKey: key)?["other"] as? Int == 1)
defaults.set(["flutter_upi": ["enabled": false]], forKey: key)
precondition(UPISettingsCache.read(from: defaults)!.contains("false"))
print("iOS CustomUI settings cache checks passed")
