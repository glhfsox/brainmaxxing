import DigestCore
import Foundation
import Observation

enum RunControllerError: LocalizedError {
    case cliMissing(String)

    var errorDescription: String? {
        switch self {
        case let .cliMissing(path): "digest-cli is not bundled at \(path)"
        }
    }
}

/// Runs the bundled `digest-cli` as a child process and exposes its progress.
/// Progress comes from two places: the CLI's stdout/stderr lines, and the run row's counts, which the pipeline
/// updates after fetch, triage and select; the CLI itself prints only at the end.
@Observable @MainActor
final class RunController {
    private(set) var isRunning = false
    private(set) var startedAt: Date?
    /// Last non-empty output line.
    private(set) var lastLine: String?
    /// Where the run is (`runs.progress`); nil until the pipeline reports its first step.
    private(set) var progress: RunProgress?
    /// The last stage the run finished, from the run row.
    private(set) var lastStage: Stage?
    /// "fetched 431, new 398, triaged 120, selected 15", from the run row's counts: the fallback while `progress` is nil.
    private(set) var countsLine: String?
    /// Stop was asked for; the CLI is winding down.
    private(set) var isStopping = false
    private(set) var lastExitStatus: Int32?

    private var process: Process?
    private var pollTask: Task<Void, Never>?
    /// Reads the child's output to EOF; `finish` waits for it so the last line is in before the exit status is shown.
    private var readTask: Task<Void, Never>?
    /// The run row this child writes, pinned on the first match so a nightly run that starts meanwhile is not followed.
    private var runID: String?

    /// `Contents/MacOS/digest-cli`, next to the app binary.
    static var cliURL: URL? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("digest-cli")
    }

    static func arguments(categories: [String]?, force: Bool = true) -> [String] {
        var args = force ? ["run", "--force"] : ["run"]
        if let categories, !categories.isEmpty { args += ["--categories", categories.joined(separator: ",")] }
        return args
    }

    /// `environment` is merged over this process's environment for the child (the app passes `ANTHROPIC_API_KEY`).
    func start(categories: [String]?, force: Bool = true, store: Store?, environment: [String: String] = [:],
               onExit: @escaping @MainActor () async -> Void) throws {
        guard !isRunning else { return }
        guard let cli = Self.cliURL, FileManager.default.isExecutableFile(atPath: cli.path) else {
            throw RunControllerError.cliMissing(Self.cliURL?.path ?? "Contents/MacOS/digest-cli")
        }
        let process = Process()
        let arguments = Self.arguments(categories: categories, force: force)
        process.executableURL = cli
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { @MainActor in await self?.finish(status: status, onExit: onExit) }
        }
        lastLine = "Starting..."
        progress = nil
        lastStage = nil
        countsLine = nil
        runID = nil
        isStopping = false
        lastExitStatus = nil
        startedAt = Date()          // before the spawn: the child's run row cannot start earlier (see `poll`)
        try process.run()
        self.process = process
        isRunning = true

        let handle = pipe.fileHandleForReading
        readTask = Task {
            do {
                for try await line in handle.bytes.lines { self.append(line) }
            } catch {
                self.append("(output stream closed: \(error.localizedDescription))")
            }
        }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll(store: store)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Stops a running pipeline (SIGTERM). What the run already stored stays.
    func cancel() {
        guard let process else { return }
        isStopping = true
        process.terminate()
    }

    private func append(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        lastLine = trimmed
    }

    private func poll(store: Store?) async {
        guard let store else { return }
        let run: RunRecord?
        if let runID {
            run = try? await store.run(id: runID)
        } else {
            // No slack before `started`: a nightly run that began just before this child must not be pinned.
            guard let started = startedAt, let last = try? await store.lastRun(), last.startedAt >= started
            else { return }
            runID = last.id
            run = last
        }
        guard let run else { return }
        progress = run.progress
        lastStage = run.lastStage
        countsLine = Self.describe(run)
    }

    private func finish(status: Int32, onExit: @MainActor () async -> Void) async {
        await readTask?.value       // the child has exited, so EOF is near; its last lines land before the status line
        readTask = nil
        pollTask?.cancel()
        pollTask = nil
        process = nil
        isRunning = false
        isStopping = false
        lastExitStatus = status
        if status != 0 { lastLine = "digest-cli exited with status \(status)" + (lastLine.map { ": \($0)" } ?? "") }
        await onExit()
    }

    /// The one line the toolbar, the menu and the progress card show.
    var statusLine: String {
        progress?.sentence ?? countsLine ?? lastLine ?? "Starting..."
    }

    /// The short form for the sidebar's "Today" row: "Triaging 325/1,707".
    var shortStatus: String {
        guard let p = progress else { return "Running..." }
        let n = { (v: Int) in v.formatted(.number.grouping(.automatic)) }
        switch p.stage {
        case .fetch: return p.done > 0 ? "Fetching, \(n(p.done)) so far" : "Fetching..."
        case .dedup: return "Deduplicating..."
        case .triage: return "Triaging \(n(p.done))/\(n(p.total ?? p.done))"
        case .select: return "Ranking..."
        case .fulltext:
            let total = p.total ?? p.done + 1
            return "Full text \(n(min(p.done + 1, total)))/\(n(total))"
        case .digest, .chat: return "Writing the digest..."
        }
    }

    /// The four steps the progress card lists, ticked through `lastStage`, the current one from `progress`.
    var steps: [RunStep] {
        let groups: [(String, [Stage])] = [("Fetch", [.fetch, .dedup]), ("Triage", [.triage, .select]), ("Full text", [.fulltext]), ("Digest", [.digest])]
        let firstOpen = groups.firstIndex { group in lastStage.map { $0 < (group.1.last ?? .digest) } ?? true } ?? groups.count
        let reported = progress.flatMap { p in groups.firstIndex { $0.1.contains(p.stage) } } ?? firstOpen
        let current = max(firstOpen, reported)
        return groups.enumerated().map { index, group in
            RunStep(title: group.0, state: index < current ? .done : index == current ? .current : .pending)
        }
    }

    static func describe(_ run: RunRecord) -> String {
        let c = run.counts
        var parts = ["fetched \(c.fetched)", "new \(c.new)", "triaged \(c.triaged)", "selected \(c.selected)"]
        if c.fulltext > 0 { parts.append("full text \(c.fulltext)") }
        if let stage = run.lastStage { parts.insert("done: \(stage.rawValue)", at: 0) }
        return parts.joined(separator: ", ")
    }
}

struct RunStep: Identifiable, Equatable {
    enum State { case done, current, pending }
    let title: String
    let state: State
    var id: String { title }
}
