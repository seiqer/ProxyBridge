// Uses the provider's real rule loop. Only the kernel's process table is simulated.
import Foundation

typealias Provider = AppProxyProvider
typealias Info = ProcessTree.Info
var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("FAIL", name) } }

let names: [pid_t: String] = [2: "iTerm2", 3: "zsh", 4: "codex", 5: "Python", 6: "curl",
                              7: "sh", 8: "git", 9: "git-remote-https", 10: "node", 11: "curl"]
var parents: [pid_t: pid_t] = [2: 1, 3: 2, 4: 3, 5: 4, 6: 5, 7: 4, 8: 7, 9: 8, 10: 4, 11: 3]
func identity(_ pid: pid_t) -> ProcessIdentity {
    ProcessIdentity(pid: pid, bundleId: pid == 2 ? "com.example.terminal" : nil,
                    path: "/opt/tools/\(names[pid] ?? "worker")")
}

let tree = ProcessTree(info: { pid in
    parents[pid].map { Info(pid: pid, parentPID: $0, started: UInt64(pid)) }
}, identify: { identity($0.pid) })

func rule(_ pattern: String = "codex", action: String = "proxy-id", children: Bool = true,
          host: String = "*", port: String = "*", proto: RuleProtocol = .both) -> ProxyRule {
    ProxyRule(ruleId: 1, processNames: pattern, targetHosts: host, targetPorts: port,
              ruleProtocol: proto, action: action, enabled: true, includeChildren: children)
}

var walks = 0
func match(_ rules: [ProxyRule], pid: pid_t = 5, ip: String = "192.0.2.10", port: UInt16 = 443,
           proto: RuleProtocol = .tcp, domains: [String] = [], valid: Bool = true) -> Provider.RuleMatch? {
    let compiled = rules.map { ($0, ProxyRule.Matcher($0)) }
    return Provider.findMatchingRule(in: compiled, process: identity(pid).process, destination: ip,
        port: port, connectionProtocol: proto, checkIpPort: !ip.isEmpty, domains: domains) {
        walks += 1
        return tree.ancestors(of: pid, validateSource: { valid }).ancestors
    }
}

let codex = rule()
let direct = rule("Python", action: "DIRECT", children: false)
let fallback = rule("*", action: "DIRECT", children: false)
let old = try! JSONDecoder().decode(ProxyRule.self, from: Data(#"{"processNames":"codex","targetHosts":"*","targetPorts":"*","ruleProtocol":"BOTH","ruleAction":"proxy-id"}"#.utf8))
t("old rules stay off", !old.includeChildren && match([old]) == nil)
t("disabled option", match([rule(children: false)]) == nil)
var disabled = codex
disabled.enabled = false
t("disabled rule", match([disabled]) == nil)
t("self still matches", match([codex], pid: 4)?.rule.action == "proxy-id" && match([codex], pid: 4)?.ancestor == nil)
t("old rule still matches self", match([old], pid: 4) != nil)
t("first specific rule wins", match([direct, codex])?.rule.action == "DIRECT")
t("no work for disabled, self, or already decided matches", walks == 0)

// Only the edge from Python changes. Identical PID, path, destination, port and protocol.
let inherited = match([codex, fallback])
t("codex -> Python", inherited?.rule.action == "proxy-id" && inherited?.ancestor?.pid == 4)
parents[5] = 3
t("zsh -> same Python", match([codex, fallback])?.rule.action == "DIRECT")
t("no stale cached route after reparenting", match([codex], pid: 6) == nil)
parents[5] = 4
for pid: pid_t in [6, 8, 9, 10] {
    t("recursive descendant \(names[pid]!)", match([codex], pid: pid)?.ancestor?.name == "codex")
}
t("same terminal, other curl", match([codex], pid: 11) == nil)
t("ancestor path glob", match([rule("/opt/*/CODEX")]) != nil)
t("wrong path, same name", match([rule("/other/codex")]) == nil)
t("bundle id when available", match([rule("com.example.terminal")])?.ancestor?.pid == 2)
t("nearest matching ancestor", match([rule("codex;Python")], pid: 6)?.ancestor?.pid == 5)
t("ancestor rule before specific child", match([codex, direct])?.rule.action == "proxy-id")
t("unfiltered wildcard stays a fallback", match([fallback, codex])?.position == 2)
t("filtered wildcard keeps its position", match([rule("*", action: "BLOCK", port: "443"), codex])?.rule.action == "BLOCK")
t("a block rule can be inherited", match([rule(action: "BLOCK")])?.rule.action == "BLOCK")
walks = 0
t("same snapshot across multiple rules", match([rule("other"), codex]) != nil && walks == 1)
walks = 0
t("host mismatch", match([rule(host: "192.0.2.20")]) == nil)
t("port mismatch", match([rule(port: "80")]) == nil)
t("protocol mismatch", match([rule(proto: .udp)]) == nil)
t("loopback excluded", match([codex], ip: "::1") == nil)
t("unknown UDP peer cannot satisfy inherited filters", match([rule(port: "53")], ip: "", port: 0, proto: .udp) == nil)
t("no work for ineligible rules", walks == 0)
var local = codex
local.includeLocalhost = true
t("loopback opt-in", match([local], ip: "::1") != nil)
t("UDP without destination, no filters", match([codex], ip: "", port: 0, proto: .udp) != nil)
t("legacy UDP app-only fallback", match([rule("Python", children: false, port: "80")], ip: "", port: 0, proto: .udp) != nil)
t("IPv6 and UDP", match([rule(host: "2001:db8:*", port: "440-445", proto: .udp)], ip: "2001:db8::2", proto: .udp) != nil)
let domainRule = rule(host: "*.example.org")
t("no DNS data", match([domainRule]) == nil)
t("DNS and IPv6", match([domainRule], ip: "2001:db8::2", domains: ["api.example.org"]) != nil)

t("wrong source PID version", match([codex], valid: false) == nil)
var validVersion = true
let execDuringWalk = ProcessTree(info: tree.info, identify: { node in
    validVersion = false
    return identity(node.pid)
})
let afterExec = execDuringWalk.ancestors(of: 5, validateSource: { validVersion })
t("source changed PID version during lookup", afterExec.ancestors.isEmpty && afterExec.issue != nil)
parents[4] = nil
t("parent exited", match([codex]) == nil)
parents[4] = 3
parents[5] = nil
t("source exited", match([codex]) == nil)
parents[5] = 4
let changed = ProcessTree(info: tree.info, identify: { node in
    if node.pid == 4 { parents[5] = 3 }
    return identity(node.pid)
})
t("parent changed during lookup", changed.ancestors(of: 5, validateSource: { true }).ancestors.isEmpty)
parents[5] = 4
var generation: UInt64 = 2
let reused = ProcessTree(info: { pid in
    pid == 4 ? Info(pid: 4, parentPID: 1, started: generation) : tree.info(pid)
}, identify: { node in generation += 1; return identity(node.pid) })
t("PID reused during lookup", reused.ancestors(of: 5, validateSource: { true }).ancestors.isEmpty)
generation = 9
t("parent newer than child", reused.ancestors(of: 5, validateSource: { true }).ancestors.isEmpty)
let cycle = ProcessTree(info: { Info(pid: $0, parentPID: $0 == 5 ? 4 : 5, started: 1) }, identify: tree.identify)
t("cycle rejected", cycle.ancestors(of: 5, validateSource: { true }).ancestors.isEmpty)
let deep = ProcessTree(info: { Info(pid: $0, parentPID: $0 + 1, started: 1) }, identify: tree.identify)
let limited = deep.ancestors(of: 5, validateSource: { true })
t("bounded walk", limited.ancestors.count == ProcessTree.maxDepth && limited.issue != nil)
let denied = ProcessTree(info: tree.info, identify: { _ in nil })
t("unknown identity stops the walk", denied.ancestors(of: 5, validateSource: { true }).ancestors.isEmpty)

let message = RuleManager.payload(for: [["processNames": "codex", "protocol": "BOTH", "action": "proxy-id",
                                         "targetHosts": "*", "targetPorts": "443", "includeChildren": true]])[0]
let wire = try! JSONSerialization.data(withJSONObject: message)
let received = try! JSONDecoder().decode(ProxyRule.self, from: wire)
t("provider understands rule message", match([received])?.ancestor?.pid == 4 && match([received], port: 80) == nil)
let requiresTree = RuleManager.updateAction(for: [message]) == "setTreeRules"
let compiled = Provider.compileRules([message], requiresTree: requiresTree)
t("tree update reached provider", requiresTree && compiled?.first?.rule.includeChildren == true)
let malformed = ["processNames": "incomplete"]
t("no partial tree update", Provider.compileRules([message, malformed], requiresTree: true) == nil)
var stripped = message
stripped.removeValue(forKey: "includeChildren")
t("missing tree flag rejected", Provider.compileRules([stripped], requiresTree: true) == nil)
t("legacy list still tolerates skipped entries", Provider.compileRules([stripped, malformed], requiresTree: false)?.count == 1)
// A new tunnel can receive connections before the GUI has a chance to send
// its first provider message. The startup snapshot preserves full rule order.
let startTree: [String: Any] = ["processNames": "codex", "includeChildren": true,
                                "protocol": "BOTH", "action": "DEFAULT", "password": "not-an-option"]
let exception: [String: Any] = ["processNames": "Python", "action": "DIRECT"]
let startup = try! RuleManager.startupOptions(rules: [exception, startTree], defaultAction: "socks")!
let startData = startup["initialTreeRules"] as! Data
t("startup has no credentials", !String(decoding: startData, as: UTF8.self).contains("not-an-option"))
let initial = try! Provider.startupRules(startup)
t("exception precedes tree at startup", match(initial.map { $0.rule })?.rule.action == "DIRECT")
let initialTree = match(initial.map { $0.rule }, pid: 6)
t("tree active before first provider message", initialTree?.rule.action == "socks" && initialTree?.ancestor?.pid == 4)
t("legacy needs no startup options", try! RuleManager.startupOptions(rules: [exception], defaultAction: "DIRECT") == nil)
t("legacy start accepted", try! Provider.startupRules(nil).isEmpty)
t("damaged startup rejected", (try? Provider.startupRules(["initialTreeRules": Data([0])])) == nil)
t("empty tree rejected", (try? Provider.startupRules(["initialTreeRules": Data("[]".utf8)])) == nil)
t("missing action blocks tree", RuleManager.payload(for: [["includeChildren": true]])[0]["ruleAction"] as? String == "BLOCK")
t("missing action remains direct for old rules", RuleManager.payload(for: [[:]])[0]["ruleAction"] as? String == "DIRECT")
let trace = Provider.matchDescription(source: identity(5), match: inherited, issue: nil)
t("debug shows actual process, ancestor, rule and action", ["source=Python[5]", "ancestor=codex[4]", "rule=#1", "action=proxy-id"].allSatisfy(trace.contains))
let unavailable = Provider.matchDescription(source: identity(5), match: nil, issue: "source unavailable")
t("debug explains unknown ancestry", unavailable.contains("source unavailable") && unavailable.contains("no rule, direct"))

// Exercise the same admission decision used by the TCP and UDP handlers. Only .direct releases a flow.
typealias Config = Provider.StoredProxyConfig
func config(_ type: String) -> Config {
    Config(type: type, host: "proxy.example", port: 1080, username: nil, password: nil, sendDomain: false)
}
func route(_ rule: ProxyRule?, _ proto: RuleProtocol, _ proxy: Config?) -> Provider.FlowRoute {
    Provider.FlowRoute(rule: rule, proto: proto) { _ in proxy }
}
for proto: RuleProtocol in [.tcp, .udp] {
    if case .unavailable = route(initialTree?.rule, proto, nil) {} else { t("startup blocks until configs arrive \(proto)", false) }
    if case .unavailable = route(inherited?.rule, proto, nil) {} else { t("missing proxy \(proto)", false) }
    if case .direct = route(nil, proto, nil) {} else { t("unmatched \(proto)", false) }
    if case .direct = route(direct, proto, nil) {} else { t("explicit direct \(proto)", false) }
    if case .block = route(rule(action: "BLOCK"), proto, nil) {} else { t("explicit block \(proto)", false) }
    if case .proxy = route(received, proto, config("socks5")) {} else { t("SOCKS5 \(proto)", false) }
}
for type in ["http", "chain"] {
    if case .unavailable = route(received, .udp, config(type)) {} else { t("no UDP bypass for \(type)", false) }
    if case .proxy = route(received, .tcp, config(type)) {} else { t("TCP still supported for \(type)", false) }
}
t("invalid proxy config rejected", Config(["proxyType": "socks5", "proxyHost": "proxy.example", "proxyPort": 0]) == nil)

print(fails == 0 ? "process tree tests: ALL PASS" : "process tree tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
