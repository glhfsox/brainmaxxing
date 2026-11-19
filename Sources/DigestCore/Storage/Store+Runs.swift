import Foundation
import GRDB

/// Runs whose process is gone, and one run at a time across processes (`runs.pid`, migration v9; `runs.claimed_at`, v11).
extension Store {
    /// `claimed_at`: when the row's pid was written (start or reopen). `started_at` is not that time for a reopened run.
    static func registerRunClaimMigration(_ m: inout DatabaseMigrator) {
        m.registerMigration("v11") { db in try db.execute(sql: "ALTER TABLE runs ADD COLUMN claimed_at DATETIME") }
    }

    /// Closes `running` rows whose process is gone (see the static variant); the app calls it before showing a run as in flight.
    public func closeAbandonedRuns() async throws {
        try await pool.write { try Store.closeAbandonedRuns($0) }
    }

    /// `running` rows whose process is gone (killed, crashed) become failed, so nothing shows them in progress forever; pre-v9 rows
    /// have no pid. A pid held by a process that started after the row claimed it was reused: the run's own process is gone.
    static func closeAbandonedRuns(_ db: Database) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT id, pid, started_at, claimed_at FROM runs WHERE status = ?",
                                    arguments: [RunStatus.running.rawValue])
        for row in rows {
            if let pid: Int32 = row["pid"], kill(pid, 0) == 0 || errno == EPERM {
                let claimed: Date? = row["claimed_at"] ?? row["started_at"]  // pre-v11 rows: started_at
                guard let claimed, let holderStart = processStart(pid), holderStart > claimed else { continue }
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

    /// Inside the transaction that marks a run `running`: closes abandoned runs, then throws `PipelineError.alreadyRunning` if a
    /// run of another live process is still in flight (the app's "Run now" during a launchd run). This process's own rows don't
    /// count. One write transaction, so two starters cannot both pass.
    static func claimRunSlot(_ db: Database) throws {
        try closeAbandonedRuns(db)
        if let other = try String.fetchOne(db, sql: "SELECT id FROM runs WHERE status = ? AND pid IS NOT NULL AND pid != ? LIMIT 1",
                                           arguments: [RunStatus.running.rawValue, getpid()]) {
            throw PipelineError.alreadyRunning(runID: other)
        }
    }
}
