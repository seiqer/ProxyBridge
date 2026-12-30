// Exercise the same language preference and resources as the macOS app, without starting the proxy.
import Foundation
import SwiftUI

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("FAIL", name) } }

let en = AppLanguage.english
let zh = AppLanguage.simplifiedChinese
t("follow Chinese", AppLanguage.preferred(["zh-Hans-SG", "en"]) == zh)
t("follow English", AppLanguage.preferred(["en-GB", "zh-Hans"]) == en)
t("unavailable language", AppLanguage.preferred(["fr-FR"]) == en)
t("empty language list", AppLanguage.preferred([]) == en)
t("English override", en.locale.identifier == "en" && en.text("Include Children") == "Include Children")
t("Chinese override", zh.locale.identifier == "zh-Hans" && zh.text("Include Children") == "包含子进程")
t("fallback", zh.text("An untranslated label") == "An untranslated label")
t("window titles", zh.text("Proxy Settings") == "代理设置" && zh.text("Proxy Rules") == "代理规则")
t("localized menu", zh.text("Settings") == "设置" && zh.text("Language") == "语言")
t("localized default block", zh.text("Default (no proxy, BLOCK)").contains("阻断"))
t("localized default direct", zh.text("Default (no proxy, goes DIRECT)").contains("直连"))
t("profile names are arguments", zh.format("Rename \"%@\"...", "A %d * 测试") == "重命名“A %d * 测试”…")
t("English filter count", en.format("filters.active", 3).contains("3"))
t("Chinese filter count", zh.format("filters.active", 3).contains("3 个"))
t("two counts", [en, zh].allSatisfy {
    let message = $0.format("remove.chains", 3, 2)
    return message.contains("3") && message.contains("2")
})
t("decimal argument", zh.format("  Latency = %.0f ms", 5.0).contains("5 毫秒"))

let suite = "ProxyBridge.LanguageTests.\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
func preference() -> AppStorage<AppLanguage> {
    AppStorage(wrappedValue: .system, AppLanguage.key, store: defaults)
}
t("existing installation without language preference", preference().wrappedValue == .system)
let rule = ProxyRule(name: "中文 BLOCK", processNames: "codex", targetHosts: "*", targetPorts: "*",
                     ruleProtocol: "BOTH", action: "BLOCK", enabled: true, includeLocalhost: false, includeChildren: true)
defaults.set([rule.toDict()], forKey: "proxyRules")
for selection in [zh, en, AppLanguage.system] {
    preference().wrappedValue = selection
    t("new reader restores \(selection)", preference().wrappedValue == selection)
    let rows = defaults.array(forKey: "proxyRules") as! [[String: Any]]
    let restored = ProxyRule(dict: rows[0])
    t("display is independent of stored values", restored.name == rule.name && restored.action == "BLOCK" &&
      restored.ruleProtocol == "BOTH" && restored.includeChildren)
}
defaults.set("unknown", forKey: AppLanguage.key)
t("invalid preference falls back to system", preference().wrappedValue == .system)
defaults.removePersistentDomain(forName: suite)

print(fails == 0 ? "language_tests: all passed" : "language_tests: \(fails) failed")
exit(fails == 0 ? 0 : 1)
