import Foundation
import Network

// BND.ADDR in a UDP ASSOCIATE reply is the relay to which the client sends
// encapsulated datagrams. It is independent of the application's destination.
struct SOCKS5UDPRelay: Equatable {
    let host: String
    let port: UInt16

    enum Failure: String, Error {
        case malformed = "SOCKS5 UDP ASSOCIATE returned an invalid relay address"
        case noPort = "SOCKS5 UDP ASSOCIATE returned no relay port"
        case remoteLoopback = "Remote SOCKS5 proxy returned a loopback UDP relay. UDP blocked. Check the server's UDP relay configuration."
    }

    // Use the connected TCP peer when available, including for a proxy that
    // was configured by name. A wildcard reply means to reuse that peer.
    static func parse(_ reply: Data, controlHost: String) -> Result<Self, Failure> {
        guard reply.count >= 7, reply.starts(with: [5, 0, 0]) else { return .failure(.malformed) }
        let bytes = reply.dropFirst(4).dropLast(2)
        let port = reply.suffix(2).reduce(UInt16(0)) { ($0 << 8) | UInt16($1) }
        guard port != 0 else { return .failure(.noPort) }

        let host: String
        switch reply[reply.startIndex + 3] {
        case 1:
            guard bytes.count == 4, let ip = IPv4Address(Data(bytes)) else { return .failure(.malformed) }
            host = ip == .any ? controlHost : "\(ip)"
        case 4:
            guard bytes.count == 16, let ip = IPv6Address(Data(bytes)) else { return .failure(.malformed) }
            host = ip == .any ? controlHost : "\(ip)"
        case 3:
            guard let count = bytes.first, count > 0, bytes.count == Int(count) + 1,
                  let name = String(bytes: bytes.dropFirst(), encoding: .utf8),
                  !name.contains("\0") else { return .failure(.malformed) }
            // Some relays put a numeric address in the domain field.
            host = (IPv4Address(name) == .any || IPv6Address(name) == .any) ? controlHost : name
        default:
            return .failure(.malformed)
        }

        // A remote server's loopback is not this Mac's loopback. Never send
        // the payload to a local service or guess another relay on failure.
        if isLoopback(host) && !isLoopback(controlHost) { return .failure(.remoteLoopback) }
        return .success(Self(host: host, port: port))
    }

    private static func isLoopback(_ host: String) -> Bool {
        let name = (host.hasSuffix(".") ? String(host.dropLast()) : host).lowercased()
        return name == "localhost" || name.hasSuffix(".localhost") || ProxyRule.isLoopback(name)
    }
}
