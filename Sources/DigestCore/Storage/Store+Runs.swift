import Foundation
import GRDB

/// Runs whose process is gone (`runs.pid`, migration v9).
extension Store {
    /// Closes `running` rows whose process is gone (see the static variant).
    public func closeAbandonedRuns() async throws {
        try await pool.write { try Store.closeAbandonedRuns($0) }
    }

    /// `running` rows whose process is gone (killed, crashed) become failed, so nothing shows them in progress forever; pre-v9 rows
    /// have no pid. A pid held by a process that started after the run did was reused: the run's own process is gone.
    static func closeAbandonedRuns(_ db: Database) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT id, pid, started_at FROM runs WHERE status = ?",
                                    arguments: [RunStatus.running.rawValue])
        for row in rows {
            if let pid: Int32 = row["pid"], kill(pid, 0) == 0 || errno == EPERM {
                let started: Date? = row["started_at"]
                guard let started, let holderStart = processStart(pid), holderStart > started else { continue }
            }
            try db.execute(sql: "UPDATE runs SET status = ?, partial = 1, error_summary = ? WHERE id = ?", arguments: [
                RunStatus.failed.rawValue, "the run's process ended before the run finished (killed or crashed)", row["id"] as String?])
        }
    }

    /// When the process now holding `pid` started (`kinfo_proc.kp_proc.p_starttime`); nil when the lookup fails.
    static func processStart(_ pid: Int32) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
    }
}
