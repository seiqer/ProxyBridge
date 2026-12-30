import Foundation

// Cache immutable matching candidates only. Parent links and routing decisions never outlive a flow.
final class ProcessIdentityCache {
    enum Key: Hashable {
        case source(pid_t, version: UInt32, signingID: String)
        case ancestor(pid_t, started: UInt64, path: String)
    }

    private let lock = NSLock()
    private var entries: [Key: (identity: ProcessIdentity, expires: TimeInterval)] = [:]
    private static let limit = 256
    private static let lifetime: TimeInterval = 5

    func value(for key: Key, now: TimeInterval = ProcessInfo.processInfo.systemUptime,
               load: () -> ProcessIdentity?) -> ProcessIdentity? {
        lock.lock()
        if let hit = entries[key], hit.expires > now {
            lock.unlock()
            return hit.identity
        }
        lock.unlock()

        // Never hold the cache lock over a kernel or bundle lookup. Don't cache misses.
        guard let identity = load() else { return nil }
        lock.lock()
        if entries.count >= Self.limit { entries.removeAll(keepingCapacity: true) }
        entries[key] = (identity, now + Self.lifetime)
        lock.unlock()
        return identity
    }
}

final class ProcessResolver {
    struct Token {
        let value: audit_token_t
        let pid: pid_t

        init?(_ data: Data?) {
            guard let data, data.count == MemoryLayout<audit_token_t>.size else { return nil }
            value = data.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) }
            pid = pid_t(bitPattern: value.val.5)
            guard pid > 0 else { return nil }
        }
    }

    private let cache = ProcessIdentityCache()

    func source(_ token: Token?, signingID: String) -> ProcessIdentity {
        if let token, let identity = cache.value(for: .source(token.pid, version: token.value.val.7, signingID: signingID), load: {
            guard let path = Self.path(token.pid, token: token) else { return nil }
            return ProcessIdentity(pid: token.pid, bundleId: signingID, path: path)
        }) {
            return identity
        }
        // The signing identifier came from the flow itself and can still match a normal rule.
        return ProcessIdentity(pid: token?.pid ?? 0, bundleId: signingID, path: nil)
    }

    func ancestors(of token: Token?) -> ProcessTree.Result {
        guard let token else { return ProcessTree.Result(issue: "missing or invalid audit token") }
        // Keep diagnostics local to this flow. A permission denial on a live system extension
        // needs a different investigation from a short-lived process disappearing.
        var denial: String?
        func denied(_ api: String, _ pid: pid_t) {
            denial = "\(api) denied for PID \(pid)"
        }
        let tree = ProcessTree(info: { Self.info($0, denied: denied) },
                               identify: { self.parentIdentity($0, denied: denied) })
        var result = tree.ancestors(of: token.pid) {
            // Even a source cache hit must prove the live PID still belongs to this flow.
            Self.path(token.pid, token: token, denied: denied) != nil
        }
        if let denial { result.issue = denial }
        return result
    }

    private func parentIdentity(_ info: ProcessTree.Info, denied: (String, pid_t) -> Void) -> ProcessIdentity? {
        // A parent has no flow token. Read its path afresh in case of exec within one PID lifetime.
        guard let path = Self.path(info.pid, denied: denied) else { return nil }
        return cache.value(for: .ancestor(info.pid, started: info.started, path: path)) {
            ProcessIdentity(pid: info.pid, bundleId: Self.appIdentifier(path), path: path)
        }
    }

    // Only the app's own executable may supply its bundle identifier. Don't label an arbitrary
    // command inside the bundle as the enclosing application.
    private static func appIdentifier(_ path: String) -> String? {
        guard path.contains(".app/Contents/MacOS/") else { return nil }
        let app = URL(fileURLWithPath: path).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        guard app.pathExtension == "app", let bundle = Bundle(url: app),
              bundle.executableURL?.path == path else { return nil }
        return bundle.bundleIdentifier
    }

    private static func info(_ pid: pid_t, denied: (String, pid_t) -> Void) -> ProcessTree.Info? {
        var data = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let length = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &data, size)
        guard length == size else {
            if length <= 0 && (errno == EPERM || errno == EACCES) { denied("proc_pidinfo", pid) }
            return nil
        }
        guard data.pbi_pid == UInt32(pid), data.pbi_flags & UInt32(PROC_FLAG_INEXIT) == 0,
              data.pbi_status != SZOMB, let parent = pid_t(exactly: data.pbi_ppid) else { return nil }
        let started = data.pbi_start_tvsec * 1_000_000 + data.pbi_start_tvusec
        return ProcessTree.Info(pid: pid, parentPID: parent, started: started)
    }

    private static func path(_ pid: pid_t, token: Token? = nil,
                             denied: (String, pid_t) -> Void = { _, _ in }) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let size = UInt32(buffer.count)
        let length: Int32
        if var value = token?.value {
            length = proc_pidpath_audittoken(&value, &buffer, size)
        } else {
            length = proc_pidpath(pid, &buffer, size)
        }
        guard length > 0 else {
            if errno == EPERM || errno == EACCES {
                denied(token == nil ? "proc_pidpath" : "proc_pidpath_audittoken", pid)
            }
            return nil
        }
        return String(cString: buffer)
    }
}
