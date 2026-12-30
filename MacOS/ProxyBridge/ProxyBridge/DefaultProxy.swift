import Foundation

// The default proxy (issue #274). A rule whose action is "DEFAULT" follows whichever proxy is the
// profile's default, so a whole rule set can move to another proxy by changing one setting.
//
// The extension never sees "DEFAULT". Just before the rules are sent, the app replaces it with the
// real proxy id or the no-proxy action, and sends the rules again when the default changes.
nonisolated enum DefaultProxy {
    // the action a rule has when it follows the default proxy
    static let action = "DEFAULT"

    // actions that are never a proxy id, so a proxy cannot be given one of these as its id
    static let reservedActions: Set<String> = ["DEFAULT", "DIRECT", "BLOCK"]

    // what "Default" means right now: the proxy marked as default when it still exists, otherwise the
    // first proxy, otherwise DIRECT (no proxy at all)
    static func effectiveAction(defaultId: String?, proxyIds: [String]) -> String {
        if let id = defaultId, proxyIds.contains(id) { return id }
        return proxyIds.first ?? "DIRECT"
    }

    // the proxy id the default stands for, nil when there is no proxy
    static func effectiveId(defaultId: String?, proxyIds: [String]) -> String? {
        let a = effectiveAction(defaultId: defaultId, proxyIds: proxyIds)
        return proxyIds.contains(a) ? a : nil
    }

    // An opted-in process tree must not silently become direct when its proxy disappears.
    // Older profiles keep their established no-default and explicit deletion behavior.
    static func withoutProxy(for rule: [String: Any]) -> String {
        (rule["includeChildren"] as? Bool) == true ? "BLOCK" : "DIRECT"
    }

    static func resolve(_ rules: [[String: Any]], to target: String) -> [[String: Any]] {
        rules.map { rule in
            guard (rule["action"] as? String) == action else { return rule }
            var copy = rule
            copy["action"] = target == "DIRECT" ? withoutProxy(for: rule) : target
            return copy
        }
    }

    static func usesDefault(_ rules: [[String: Any]]) -> Bool {
        rules.contains { ($0["action"] as? String) == action }
    }
}
