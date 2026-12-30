// Test libproc against the current test process and the shell running this suite, without networking.
import Foundation

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("FAIL", name) } }

func launch(_ url: URL, _ arguments: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = url
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

// Launch the very same leaf underneath a distinct temporary parent and as its sibling.
let executable = URL(fileURLWithPath: CommandLine.arguments[0])
let wrapper = executable.deletingLastPathComponent().appendingPathComponent("pb-test-parent")
if CommandLine.arguments.dropFirst().first == "--parent" {
    exit(try launch(URL(fileURLWithPath: CommandLine.arguments[2]), ["--inherited"]))
}

let resolver = ProcessResolver()
typealias Token = ProcessResolver.Token
var audit = audit_token_t()
var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<integer_t>.size)
let status = withUnsafeMutablePointer(to: &audit) { p in
    p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
    }
}
let token = Token(withUnsafeBytes(of: audit) { Data($0) })
t("read our own audit token", status == KERN_SUCCESS && token?.pid == getpid())
let source = resolver.source(token, signingID: "test.id")
t("live token resolves the running executable", source.name == executable.lastPathComponent)
let result = resolver.ancestors(of: token)
t("upward lookup agrees with getppid", result.ancestors.first?.pid == getppid())

if let mode = CommandLine.arguments.dropFirst().first {
    let rule = ProxyRule(ruleId: 1, processNames: wrapper.lastPathComponent, targetHosts: "*", targetPorts: "443",
                         ruleProtocol: .both, action: "test", enabled: true, includeChildren: true)
    let selected = AppProxyProvider.findMatchingRule(in: [(rule, ProxyRule.Matcher(rule))], process: source.process,
        destination: "192.0.2.10", port: 443, connectionProtocol: .tcp, checkIpPort: true, domains: []) {
        resolver.ancestors(of: token).ancestors
    }
    t("live ancestry \(mode)", mode == "--inherited" ? selected?.ancestor?.pid == getppid() : selected == nil)
    exit(fails == 0 ? 0 : 1)
}
try FileManager.default.copyItem(at: executable, to: wrapper)
t("same executable under selected parent", try launch(wrapper, ["--parent", executable.path]) == 0)
t("same executable under unrelated parent", try launch(executable, ["--sibling"]) == 0)

let cache = ProcessIdentityCache()
let key = ProcessIdentityCache.Key.source(42, version: 1, signingID: "example")
let old = ProcessIdentity(pid: 42, bundleId: nil, path: "/opt/codex")
let new = ProcessIdentity(pid: 42, bundleId: nil, path: "/opt/python")
t("a miss isn't cached", cache.value(for: key, now: 0) { nil } == nil)
t("load identity", cache.value(for: key, now: 1) { old }?.name == "codex")
t("repeated flow", cache.value(for: key, now: 2) { nil }?.name == "codex")
t("new version at same PID", cache.value(for: .source(42, version: 2, signingID: "example"), now: 2) { new }?.name == "python")
t("expired identity", cache.value(for: key, now: 7) { nil } == nil)
let parent = ProcessIdentityCache.Key.ancestor(42, started: 7, path: "/opt/codex")
_ = cache.value(for: parent, now: 10) { old }
t("changed executable", cache.value(for: .ancestor(42, started: 7, path: "/opt/python"), now: 11) { nil } == nil)
t("reused ancestor PID", cache.value(for: .ancestor(42, started: 8, path: "/opt/codex"), now: 11) { nil } == nil)
for version in 10...300 {
    _ = cache.value(for: .source(42, version: UInt32(version), signingID: "example"), now: 11) { new }
}
t("bounded identity cache", cache.value(for: parent, now: 12) { nil } == nil)

t("missing and malformed audit tokens", Token(nil) == nil && Token(Data([1])) == nil && Token(Data(count: 32)) == nil)
t("no token, no ancestors", resolver.ancestors(of: nil).ancestors.isEmpty)
t("signing id fallback", resolver.source(nil, signingID: "test.id").name == "test.id")

// Independent check in the other direction. Only the test enumerates children.
var children = [pid_t](repeating: 0, count: 512)
let bytes = Int32(children.count * MemoryLayout<pid_t>.stride)
t("shell also lists this process as a child", proc_listchildpids(getppid(), &children, bytes) > 0 && children.contains(getpid()))
audit.val.7 &+= 1
let stale = Token(withUnsafeBytes(of: audit) { Data($0) })
t("kernel rejects a stale PID version", resolver.source(stale, signingID: "test.id").name == "test.id")
t("stale PID version cannot inherit", resolver.ancestors(of: stale).ancestors.isEmpty)

print(fails == 0 ? "process resolver tests: ALL PASS" : "process resolver tests: \(fails) FAILED")
exit(fails == 0 ? 0 : 1)
