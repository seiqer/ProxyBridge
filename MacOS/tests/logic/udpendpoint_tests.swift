// The destination of a new UDP flow (UDPFlowEndpoint.swift, macOS 15). Compiled as main.swift by run.sh.
import Foundation
import Foundation
import Network

var fails = 0
func t(_ name: String, _ ok: Bool) { if !ok { fails += 1; print("FAIL", name) } }

func hp(_ e: NWEndpoint) -> String? { UDPFlowEndpoint.hostPort(e).map { "\($0.host):\($0.port)" } }

// connected socket: the peer is known
t("ipv4", hp(.hostPort(host: "160.79.104.5", port: 443)) == "160.79.104.5:443")
t("ipv6", hp(.hostPort(host: "2001:db8::1", port: 443)) == "2001:db8::1:443")
t("ipv6 scope is dropped, rules know no interface", hp(.hostPort(host: "fe80::1%en0", port: 53)) == "fe80::1:53")
t("a host name", hp(.hostPort(host: "example.com", port: 443)) == "example.com:443")

// unconnected socket: no destination yet, the rule is matched on the app alone as before
t("wildcard ipv4", hp(.hostPort(host: "0.0.0.0", port: 443)) == nil)
t("wildcard ipv6", hp(.hostPort(host: "::", port: 443)) == nil)
t("port 0", hp(.hostPort(host: "1.2.3.4", port: 0)) == nil)
t("not a host and port", hp(.unix(path: "/tmp/x")) == nil)

// Exercise the wire reply used by the provider, including the full 16-byte
// representation of the unspecified IPv6 address.
let remote = "192.0.2.1"
func relay(_ address: [UInt8], peer: String = remote) -> Result<SOCKS5UDPRelay, SOCKS5UDPRelay.Failure> {
    SOCKS5UDPRelay.parse(Data([5, 0, 0] + address + [0x12, 0x34]), controlHost: peer)
}
func domain(_ name: String) -> [UInt8] { [3, UInt8(name.utf8.count)] + name.utf8 }
let local: [UInt8] = [1, 127, 0, 0, 1]
let v6Any: [UInt8] = [4] + [UInt8](repeating: 0, count: 16)
let v6Local = Array(v6Any.dropLast()) + [1]
let mapped: [UInt8] = [4] + [UInt8](repeating: 0, count: 10) + [255, 255, 127, 0, 0, 1]
t("remote server cannot relay to this Mac", relay(local) == .failure(.remoteLoopback))
t("other 127/8 addresses", relay([1, 127, 1, 2, 3]) == .failure(.remoteLoopback))
t("remote IPv6 loopback", relay(v6Local) == .failure(.remoteLoopback))
t("mapped IPv4 loopback", relay(mapped) == .failure(.remoteLoopback))
t("localhost domain", relay(domain("LocalHost.")) == .failure(.remoteLoopback))
t("localhost subdomain", relay(domain("relay.localhost")) == .failure(.remoteLoopback))
t("local proxy", relay(local, peer: "127.0.0.1") == .success(.init(host: "127.0.0.1", port: 0x1234)))
t("local IPv6 proxy", relay(v6Local, peer: "::1") == .success(.init(host: "::1", port: 0x1234)))
t("local proxy by name", relay(local, peer: "localhost") == .success(.init(host: "127.0.0.1", port: 0x1234)))
let samePeer = SOCKS5UDPRelay(host: remote, port: 0x1234)
t("wildcard IPv4 relay", relay([1, 0, 0, 0, 0]) == .success(samePeer))
t("wildcard IPv6 relay", relay(v6Any) == .success(samePeer))
t("textual wildcard", relay(domain("0.0.0.0")) == .success(samePeer))
t("textual IPv6 loopback", relay(domain("::1")) == .failure(.remoteLoopback))
t("different relay", relay([1, 192, 0, 2, 3]) == .success(.init(host: "192.0.2.3", port: 0x1234)))
t("relay by name", relay(domain("relay.example")) == .success(.init(host: "relay.example", port: 0x1234)))
t("zero port", SOCKS5UDPRelay.parse(Data([5, 0, 0] + local + [0, 0]), controlHost: remote) == .failure(.noPort))
t("empty domain", relay([3, 0]) == .failure(.malformed))
t("truncated domain", relay([3, 2, 97]) == .failure(.malformed))
t("invalid UTF8", relay([3, 1, 255]) == .failure(.malformed))
t("truncated IPv4", relay([1, 127]) == .failure(.malformed))
t("truncated IPv6", relay([4, 0, 1]) == .failure(.malformed))
t("unexpected address type", relay([20, 0, 1]) == .failure(.malformed))

print(fails == 0 ? "udpendpoint_tests: all passed" : "udpendpoint_tests: \(fails) failed")
exit(fails == 0 ? 0 : 1)
