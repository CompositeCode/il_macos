import Foundation
import Observation

/// Follows export and import jobs to completion (SPECIFICATION.md 17.3 "Job runner").
///
/// It listens for the `export.ready` / `import.done` hints and polls `GET /v1/exports/{id}` (or
/// `/imports/{id}`) as a fallback, so a missed event or a realtime outage only costs a few seconds.
@MainActor
@Observable
public final class JobRunner {
    public enum Kind: Sendable { case export, `import` }

    public struct Tracked: Identifiable, Hashable, Sendable {
        public var id: String
        public var title: String
        public var kind: Kind
        public var status: String
        public var downloadURL: URL?
        public var message: String?

        public var isFinished: Bool { ["ready", "done", "failed"].contains(status) }
        public var failed: Bool { status == "failed" }
    }

    public private(set) var jobs: [Tracked] = []

    @ObservationIgnored private let session: Session
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private var hinted: [String: URL?] = [:]

    public init(session: Session, pollInterval: Duration = .seconds(3), timeout: Duration = .seconds(900)) {
        self.session = session
        self.pollInterval = pollInterval
        self.timeout = timeout
    }

    public var active: [Tracked] { jobs.filter { !$0.isFinished } }

    /// Starts a job with `start` (which returns its ID) and waits until it's ready or failed.
    /// The listener is attached first, because the hint can arrive before the `202` does.
    @discardableResult
    public func run(_ title: String, kind: Kind = .export, start: @MainActor () async throws -> String) async throws -> Tracked {
        let listener = session.hub.listen(kind == .export ? "export." : "import.") { [weak self] event in
            guard let self, let data = event.data else { return }
            let id = data["export_id"]?.stringValue ?? data["import_id"]?.stringValue ?? data["id"]?.stringValue
            if let id { self.hinted[id] = (data["url"]?.stringValue).flatMap(URL.init(string:)) }
        }
        defer { session.hub.stopListening(listener) }
        let id = try await start()
        jobs.append(Tracked(id: id, title: title, kind: kind, status: "queued"))
        return try await follow(id, kind: kind)
    }

    /// Follows a job that is already running.
    public func follow(_ id: String, kind: Kind, title: String = "Export") async throws -> Tracked {
        if !jobs.contains(where: { $0.id == id }) { jobs.append(Tracked(id: id, title: title, kind: kind, status: "queued")) }
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var nextPoll = clock.now
        var delay: Duration = .milliseconds(250)
        while clock.now < deadline {
            try Task.checkCancellation()
            if hinted[id] != nil || clock.now >= nextPoll {
                let job = try await poll(id, kind: kind)
                update(id) {
                    $0.status = job.status
                    $0.downloadURL = job.downloadURL ?? (self.hinted[id] ?? nil)
                }
                if let tracked = jobs.first(where: { $0.id == id }), tracked.isFinished {
                    hinted[id] = nil
                    if tracked.failed { throw ILError(kind: .unexpected, message: "The \(tracked.title.lowercased()) didn't finish. Try again.") }
                    return tracked
                }
                hinted[id] = nil
                nextPoll = clock.now + delay
                delay = min(delay * 2, pollInterval)
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        update(id) { $0.status = "failed"; $0.message = "Timed out" }
        throw ILError(kind: .unexpected, message: "The export is taking longer than expected. It will appear in Settings → Data when it's ready.")
    }

    public func dismiss(_ id: String) {
        jobs.removeAll { $0.id == id }
    }

    private func poll(_ id: String, kind: Kind) async throws -> DataService.Job {
        switch kind {
        case .export: try await session.data.export(id)
        case .import: try await session.data.importJob(id)
        }
    }

    private func update(_ id: String, _ change: (inout Tracked) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }
}
