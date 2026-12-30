import Foundation

// The source has a signing identifier from the flow. A parent may have only an executable path.
struct ProcessIdentity {
    let pid: pid_t
    let name: String
    let process: ProxyRule.FlowProcess

    init(pid: pid_t, bundleId: String?, path: String?) {
        self.pid = pid
        name = path.map { ($0 as NSString).lastPathComponent } ?? bundleId ?? "unknown"
        process = ProxyRule.FlowProcess(bundleId: bundleId, processName: nil, executablePath: path)
    }
}

// Walk the live parent links, never a list of all processes or the terminal's responsible app.
// Keep process table access injectable so tests can change a link in the middle of a lookup.
struct ProcessTree {
    struct Info: Equatable {
        let pid: pid_t
        let parentPID: pid_t
        let started: UInt64
    }

    struct Result {
        var ancestors: [ProcessIdentity] = []
        var issue: String?
    }

    static let maxDepth = 32
    let info: (pid_t) -> Info?
    let identify: (Info) -> ProcessIdentity?

    func ancestors(of pid: pid_t, validateSource: () -> Bool) -> Result {
        guard pid > 1, let source = info(pid), source.pid == pid, validateSource() else {
            return Result(issue: "source unavailable or PID version changed")
        }
        var result = Result()
        var chain = [source]
        var visited: Set<pid_t> = [pid]
        var child = source
        while child.parentPID > 1 {
            guard result.ancestors.count < Self.maxDepth else {
                result.issue = "depth limit reached"
                break
            }
            guard visited.insert(child.parentPID).inserted else {
                return Result(issue: "parent cycle")
            }
            guard let parent = info(child.parentPID), parent.pid == child.parentPID,
                  parent.started <= child.started, let identity = identify(parent) else {
                // A missing link cannot establish any higher ancestors. Keep only the verified prefix.
                result.issue = "parent \(child.parentPID) unavailable or replaced"
                break
            }
            chain.append(parent)
            result.ancestors.append(identity)
            child = parent
        }

        // The PID, birth time and parent must still agree after resolving paths. A reparent or PID
        // reuse during the walk makes the snapshot inconsistent, so don't attribute it to anyone.
        for node in chain.reversed() where info(node.pid) != node {
            return Result(issue: "process exited, changed parent or was replaced")
        }
        // An exec can change the audit token's PID version without changing the birth time
        // or parent. Check it again before granting any inherited match.
        if !result.ancestors.isEmpty && !validateSource() {
            return Result(issue: "source exited or PID version changed during lookup")
        }
        return result
    }
}
