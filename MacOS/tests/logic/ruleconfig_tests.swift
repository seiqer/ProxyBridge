// GUI rule model, saved dictionaries, exports, CLI profiles and the shared provider message.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("FAIL", name) } }
let original = ProxyRule(name: "AI tools", processNames: "codex", targetHosts: "*", targetPorts: "443",
                         ruleProtocol: "BOTH", action: "DEFAULT", enabled: true, includeChildren: true)
let saved = original.toDict()
let data = try! PropertyListSerialization.data(fromPropertyList: [saved], format: .binary, options: 0)
let stored = try! PropertyListSerialization.propertyList(from: data, format: nil) as! [[String: Any]]
let restored = ProxyRule(dict: stored[0])
t("save and reload", restored.includeChildren && !restored.includeLocalhost && restored.id == original.id)
let exported = try! JSONEncoder().encode([restored])
let imported = try! JSONDecoder().decode([ProxyRule].self, from: exported)[0]
t("rule export keeps flag with fresh id", imported.includeChildren && imported.id != original.id)
var legacy = saved
legacy.removeValue(forKey: "includeChildren")
legacy["includeLocalhost"] = true
t("legacy preferences", !ProxyRule(dict: legacy).includeChildren && ProxyRule(dict: legacy).includeLocalhost)
let legacyJSON = try! JSONSerialization.data(withJSONObject: legacy)
t("legacy export", !(try! JSONDecoder().decode(ProxyRule.self, from: legacyJSON)).includeChildren)
for badFlag: Any in ["true", 1, NSNull()] {
    var bad = saved
    bad["includeChildren"] = badFlag
    let invalid = try! JSONSerialization.data(withJSONObject: ["proxyRules": [bad]])
    t("malformed flag cannot silently become self-only", (try? CLIProfileLoader.parse(json: invalid)) == nil)
}
var missingAction = saved
missingAction.removeValue(forKey: "action")
t("missing action cannot silently become DIRECT", (try? CLIProfileLoader.decodeRules([missingAction])) == nil)
t("old profile without the flag is accepted", (try? CLIProfileLoader.decodeRules([legacy]))?.count == 1)

let profile = try! CLIProfileLoader.parse(json: JSONSerialization.data(withJSONObject: ["proxyRules": stored]))
let prefs: [String: Any] = ["profiles": ["sample"], "profile.sample.proxyRules": stored]
let snapshot = try! CLIProfileLoader.saved(named: "sample", read: { prefs[$0] })
for rules in [stored, profile.rules, snapshot.rules] {
    let resolved = DefaultProxy.resolve(rules, to: "test-proxy")
    let message = RuleManager.payload(for: resolved)[0]
    t("flag reaches extension message", message["includeChildren"] as? Bool == true)
    t("preserves filters", message["targetPorts"] as? String == "443" && message["ruleProtocol"] as? String == "BOTH")
    t("resolves default", message["ruleAction"] as? String == "test-proxy")
    t("missing default blocks tree", DefaultProxy.resolve(rules, to: "DIRECT")[0]["action"] as? String == "BLOCK")
}
t("legacy field sent as false", RuleManager.payload(for: [legacy])[0]["includeChildren"] as? Bool == false)
t("old providers can still apply ordinary lists", RuleManager.updateAction(for: RuleManager.payload(for: [legacy])) == "setRules")
var disabled = saved
disabled["enabled"] = false
t("disabled tree needs no inheritance", RuleManager.updateAction(for: RuleManager.payload(for: [disabled])) == "setRules")
t("old providers must reject active tree policies", RuleManager.updateAction(for: RuleManager.payload(for: [legacy, saved])) == "setTreeRules")
t("no default keeps legacy behavior", DefaultProxy.resolve([legacy], to: "DIRECT")[0]["action"] as? String == "DIRECT")
t("a deleted proxy blocks only tree rules", DefaultProxy.withoutProxy(for: saved) == "BLOCK" && DefaultProxy.withoutProxy(for: legacy) == "DIRECT")
t("an older extension cannot confirm tree rules", !RuleManager.confirmedTreeRules(["count": 1], count: 1))
t("a dropped rule is detected", !RuleManager.confirmedTreeRules(["count": 0, "supportsIncludeChildren": true], count: 1))
t("complete list confirmed", RuleManager.confirmedTreeRules(["count": 1, "supportsIncludeChildren": true], count: 1))

print(fails == 0 ? "rule config tests: ALL PASS" : "rule config tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
