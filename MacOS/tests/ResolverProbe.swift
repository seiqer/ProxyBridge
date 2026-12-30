// A sandboxed observer of a separate Python process. The harness supplies that process's
// own audit token through stdin, in place of NEFlowMetaData.sourceAppAuditToken.
import Foundation

@main
struct ResolverProbe {
    typealias Provider = AppProxyProvider

    static func main() {
        guard CommandLine.arguments.count == 4,
              let pid = pid_t(CommandLine.arguments[1]), let expected = Int(CommandLine.arguments[2]),
              let proxyPort = Int(CommandLine.arguments[3]),
              let token = ProcessResolver.Token(FileHandle.standardInput.readData(ofLength: MemoryLayout<audit_token_t>.size)),
              token.pid == pid, NSHomeDirectory().contains("/Containers/") else {
            print("FAIL: expected a live source token and an App Sandbox container")
            exit(1)
        }
        let resolver = ProcessResolver()
        let source = resolver.source(token, signingID: "probe.source")
        let chain = resolver.ancestors(of: token)
        guard source.name.lowercased().contains("python"), !chain.ancestors.isEmpty else {
            print("FAIL: could not read source or parent", chain.issue ?? "")
            exit(1)
        }

        // Use the actual end-to-end test profile, without installing or connecting to anything.
        guard let url = Bundle.main.url(forResource: "pbtest", withExtension: "pbprofile"),
              let profile = try? CLIProfileLoader.parse(json: Data(contentsOf: url)),
              CLIProfileLoader.errors(for: profile).isEmpty else {
            print("FAIL: invalid test profile")
            exit(1)
        }
        let target = DefaultProxy.effectiveAction(defaultId: profile.defaultProxyId, proxyIds: profile.proxies.map(\.id))
        let payload = RuleManager.payload(for: DefaultProxy.resolve(profile.rules, to: target))
        guard RuleManager.updateAction(for: payload) == "setTreeRules",
              let rules = Provider.compileRules(payload, requiresTree: true) else {
            print("FAIL: could not compile tree rules")
            exit(1)
        }
        let configs = ProxyChain.messages(profile.proxies)
        var detail = ""
        for host in ["127.0.0.1", "::1"] {
            let match = Provider.findMatchingRule(in: rules, process: source.process, destination: host,
                port: 443, connectionProtocol: .tcp, checkIpPort: true, domains: []) { chain.ancestors }
            detail = Provider.matchDescription(source: source, match: match, issue: chain.issue)
            let route = Provider.FlowRoute(rule: match?.rule, proto: .tcp) { id in
                configs.first { $0["id"] as? String == id }.flatMap { Provider.StoredProxyConfig($0) }
            }
            switch route {
            case .direct where expected == 0 && match == nil:
                continue
            case .proxy(let config) where expected > 0 && chain.ancestors.count >= expected &&
                match?.ancestor?.pid == chain.ancestors[expected - 1].pid && config.port == proxyPort &&
                config.type.lowercased() == "socks5":
                if case .unavailable = Provider.FlowRoute(rule: match?.rule, proto: .tcp, lookup: { _ in nil }) {
                    continue
                }
            default:
                break
            }
            print("FAIL: \(host), expected depth \(expected) and proxy port \(proxyPort).", detail)
            exit(1)
        }

        // A new PID version must not inherit the real token's cached identity or parent.
        var stale = token.value
        stale.val.7 &+= 1
        let other = ProcessResolver.Token(withUnsafeBytes(of: stale) { Data($0) })
        guard resolver.source(other, signingID: "probe.source").name == "probe.source",
              resolver.ancestors(of: other).ancestors.isEmpty else {
            print("FAIL: stale audit token accepted")
            exit(1)
        }
        // Ask the harness to let the source exit, then try the original token with warm caches.
        print("IPv4/IPv6 depth \(expected):", detail)
        fflush(stdout)
        guard FileHandle.standardInput.readData(ofLength: 1) == Data([1]),
              resolver.ancestors(of: token).ancestors.isEmpty else {
            print("FAIL: source exit did not invalidate ancestry")
            exit(1)
        }
    }
}
