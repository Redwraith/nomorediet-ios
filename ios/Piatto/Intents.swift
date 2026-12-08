import Foundation

/// Action requested from Siri / Shortcuts / Back Tap, picked up by the page when the app opens.
enum PendingAction {
    private static let key = "pending.action"
    static func set(_ action: [String: Any]) {
        var value = action
        value["at"] = Date().timeIntervalSince1970
        UserDefaults.standard.set(value, forKey: key)
        DispatchQueue.main.async { NotificationCenter.default.post(name: .piattoPendingAction, object: nil) }
    }
    /// Returns and clears the pending action (ignored after 10 minutes).
    static func take() -> [String: Any]? {
        guard let value = UserDefaults.standard.dictionary(forKey: key) else { return nil }
        UserDefaults.standard.removeObject(forKey: key)
        let at = value["at"] as? Double ?? 0
        return Date().timeIntervalSince1970 - at < 600 ? value : nil
    }
}

extension Notification.Name {
    static let piattoPendingAction = Notification.Name("piattoPendingAction")
    static let piattoShowDebug = Notification.Name("piattoShowDebug")
}
