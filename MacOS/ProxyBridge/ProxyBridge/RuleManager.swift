import Foundation
import NetworkExtension

struct RuleManager {
    static let syncFailure = "Could not apply all rules. Check the profile and extension version. Include Children requires an updated system extension."
    
    static func addRule(
        session: NETunnelProviderSession,
        processNames: String,
        targetHosts: String,
        targetPorts: String,
        protocol: String,
        action: String,
        enabled: Bool = true,
        includeLocalhost: Bool = false,
        includeChildren: Bool = false,
        completion: @escaping (Bool, String, UInt32?) -> Void
    ) {
        sendMessage(
            session: session,
            action: "addRule",
            params: [
                "processNames": processNames,
                "targetHosts": targetHosts,
                "targetPorts": targetPorts,
                "ruleProtocol": `protocol`,
                "ruleAction": action,
                "enabled": enabled,
                "includeLocalhost": includeLocalhost,
                "includeChildren": includeChildren
            ]
        ) { success, result in
            if success, let result = result, result["status"] as? String == "ok" {
                let ruleId = (result["ruleId"] as? NSNumber).map { UInt32($0.intValue) }
                completion(true, "Rule added successfully", ruleId)
            } else {
                completion(false, result?["message"] as? String ?? "Unknown error", nil)
            }
        }
    }
    
    static func clearRules(
        session: NETunnelProviderSession,
        completion: @escaping (Bool, String) -> Void
    ) {
        sendMessage(session: session, action: "clearRules", params: [:]) { success, result in
            let message = success
                ? "Cleared \(result?["cleared"] as? Int ?? 0) rule(s)"
                : (result?["message"] as? String ?? "Unknown error")
            completion(success, message)
        }
    }
    
    private static func sendMessage(
        session: NETunnelProviderSession,
        action: String,
        params: [String: Any],
        completion: @escaping (Bool, [String: Any]?) -> Void
    ) {
        var message = params
        message["action"] = action
        
        guard let data = try? JSONSerialization.data(withJSONObject: message) else {
            completion(false, nil)
            return
        }
        
        do {
            try session.sendProviderMessage(data) { response in
                guard let responseData = response,
                      let result = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
                      let status = result["status"] as? String else {
                    completion(false, nil)
                    return
                }
                completion(status == "ok", result)
            }
        } catch {
            completion(false, ["status": "error", "message": error.localizedDescription])
        }
    }
    
    static func resyncRules(
        session: NETunnelProviderSession,
        completion: @escaping (Bool, Int) -> Void
    ) {
        applyRulesFromUserDefaults(session: session, completion: completion)
    }

    static func loadRulesFromUserDefaults(
        session: NETunnelProviderSession,
        completion: @escaping (Bool, Int) -> Void
    ) {
        applyRulesFromUserDefaults(session: session, completion: completion)
    }

    // the whole saved list goes to the extension in one message and replaces the
    // running list atomically, so there is no moment where rules are missing
    private static func applyRulesFromUserDefaults(
        session: NETunnelProviderSession,
        completion: @escaping (Bool, Int) -> Void
    ) {
        let rules = UserDefaults.standard.array(forKey: "proxyRules") as? [[String: Any]] ?? []
        applyRules(session: session, rules: rules, defaultAction: savedDefaultAction(), completion: completion)
    }

    // what a rule set to "Default" means for the active profile, from the saved proxies and default
    private struct SavedProxyId: Decodable { let id: String }
    static func savedDefaultAction() -> String {
        var ids: [String] = []
        if let data = UserDefaults.standard.data(forKey: "proxyConfigs"),
           let saved = try? JSONDecoder().decode([SavedProxyId].self, from: data) {
            ids = saved.map { $0.id }
        }
        return DefaultProxy.effectiveAction(defaultId: UserDefaults.standard.string(forKey: "defaultProxyId"), proxyIds: ids)
    }

    // Shared by the GUI and command line. Only send the fields the extension uses.
    static func payload(for rules: [[String: Any]]) -> [[String: Any]] {
        rules.map { rule in
            [
                "processNames": rule["processNames"] as? String ?? "",
                "targetHosts": rule["targetHosts"] as? String ?? "",
                "targetPorts": rule["targetPorts"] as? String ?? "",
                "ruleProtocol": rule["protocol"] as? String ?? "BOTH",
                "ruleAction": rule["action"] as? String ?? DefaultProxy.withoutProxy(for: rule),
                "enabled": rule["enabled"] as? Bool ?? true,
                "includeLocalhost": rule["includeLocalhost"] as? Bool ?? false,
                "includeChildren": rule["includeChildren"] as? Bool ?? false
            ]
        }
    }

    // Include the full ordered policy in the initial start request. Never put
    // credentials or proxy endpoints in the options. Until setProxyConfigs
    // arrives a matching proxy action is handled by FlowRoute.unavailable.
    static func startupOptions(rules: [[String: Any]], defaultAction: String) throws -> [String: NSObject]? {
        let policy = payload(for: DefaultProxy.resolve(rules, to: defaultAction))
        guard updateAction(for: policy) == "setTreeRules" else { return nil }
        let data = try JSONSerialization.data(withJSONObject: policy)
        return ["initialTreeRules": data as NSData]
    }

    static func confirmedTreeRules(_ response: [String: Any]?, count: Int) -> Bool {
        response?["supportsIncludeChildren"] as? Bool == true && response?["count"] as? Int == count
    }

    // Old providers ignore unknown *fields* in setRules but reject unknown actions. Keep
    // their previous policy intact instead of silently replacing it with self-only rules.
    static func updateAction(for payload: [[String: Any]]) -> String {
        let tree = payload.contains { $0["includeChildren"] as? Bool == true && $0["enabled"] as? Bool == true }
        return tree ? "setTreeRules" : "setRules"
    }

    static func applyRules(
        session: NETunnelProviderSession,
        rules savedRules: [[String: Any]],
        defaultAction: String,
        completion: @escaping (Bool, Int) -> Void
    ) {
        let rules = DefaultProxy.resolve(savedRules, to: defaultAction)
        let payload = payload(for: rules)
        let action = updateAction(for: payload)
        let needsChildren = action == "setTreeRules"
        sendMessage(session: session, action: action, params: ["rules": payload]) { success, result in
            // An older extension ignores unknown fields. Never report a tree rule as active or
            // clear the existing rules for a non-atomic retry if it cannot confirm support.
            if success {
                let confirmed = !needsChildren || confirmedTreeRules(result, count: payload.count)
                let count = result?["count"] as? Int ?? payload.count
                DispatchQueue.main.async { completion(confirmed, count) }
                return
            }
            guard result == nil, !needsChildren else {
                DispatchQueue.main.async { completion(false, 0) }
                return
            }
            // an extension that predates setRules answers nothing, fall back to
            // clear + add one by one (leaves a short gap while it runs)
            clearRules(session: session) { cleared, _ in
                guard cleared else {
                    DispatchQueue.main.async { completion(false, 0) }
                    return
                }
                guard !rules.isEmpty else {
                    DispatchQueue.main.async { completion(true, 0) }
                    return
                }
                addRulesInOrder(session: session, rules: rules, index: 0, added: 0, completion: completion)
            }
        }
    }

    private static func addRulesInOrder(
        session: NETunnelProviderSession,
        rules: [[String: Any]],
        index: Int,
        added: Int,
        completion: @escaping (Bool, Int) -> Void
    ) {
        guard index < rules.count else {
            DispatchQueue.main.async { completion(true, added) }
            return
        }
        let rule = rules[index]
        addRule(
            session: session,
            processNames: rule["processNames"] as? String ?? "",
            targetHosts: rule["targetHosts"] as? String ?? "",
            targetPorts: rule["targetPorts"] as? String ?? "",
            protocol: rule["protocol"] as? String ?? "BOTH",
            action: rule["action"] as? String ?? "DIRECT",
            enabled: rule["enabled"] as? Bool ?? true,
            includeLocalhost: rule["includeLocalhost"] as? Bool ?? false,
            includeChildren: rule["includeChildren"] as? Bool ?? false
        ) { success, _, _ in
            addRulesInOrder(
                session: session,
                rules: rules,
                index: index + 1,
                added: added + (success ? 1 : 0),
                completion: completion
            )
        }
    }
}
