import Foundation
import ILAPI

/// Progress of one AI generation (SPECIFICATION.md 17.3, AI service).
public enum AIUpdate: Sendable, Equatable {
    case started(generationID: String)
    /// Text streamed so far, in `seq` order (a preview; `done` carries the final output).
    case delta(String)
    case done(output: JSONValue)
}

/// AI features over `/v1/ai/*`, streamed by realtime with a REST fallback (D-25).
@MainActor
public struct AIService {
    let session: Session

    public init(session: Session) { self.session = session }

    public struct Status: Sendable {
        public var enabled: Bool
        public var features: [String]
        public var remainingToday: Int?
        public var reason: String?
        public var upgradeURL: URL?
    }

    public func status() async throws -> Status {
        try await api {
            let status = try await session.client.getAiStatus().ok.body.json
            return Status(
                enabled: status.enabled, features: status.features.map(\.rawValue),
                remainingToday: status.remainingToday, reason: status.reason?.rawValue,
                upgradeURL: status.upgradeUrl.flatMap(URL.init(string:))
            )
        }
    }

    /// Starts a preview and streams it. The body is one of the `AiPreview<Feature>` shapes.
    public func preview(feature: String, input: JSONValue, options: [String: JSONValue] = [:]) -> AsyncThrowingStream<AIUpdate, any Error> {
        let session = session
        return AsyncThrowingStream { continuation in
            // Listen before the request: events can arrive before the 202 response does.
            let follower = Follower(continuation: continuation)
            let listener = session.hub.listen("ai.") { follower.receive($0) }
            let task = Task { @MainActor in
                defer { session.hub.stopListening(listener) }
                do {
                    var body: [String: JSONValue] = ["feature": .string(feature), "input": input]
                    if !options.isEmpty { body["options"] = .object(options) }
                    let payload = try JSONDecoder().decode(
                        Operations.PostAiPreview.Input.Body.JsonPayload.self, from: JSONEncoder().encode(JSONValue.object(body))
                    )
                    let started = try await session.client.postAiPreview(body: .json(payload)).accepted.body.json
                    continuation.yield(.started(generationID: started.generationId))
                    follower.start(started.generationId)
                    try await Self.poll(started.generationId, in: session, follower: follower)
                } catch {
                    follower.fail(ILError.from(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Collects `ai.delta` / `ai.done` / `ai.error` for one generation, buffering until its id is known.
    @MainActor
    final class Follower {
        let continuation: AsyncThrowingStream<AIUpdate, any Error>.Continuation
        private var id: String?
        private var buffered: [RealtimeEvent] = []
        private var chunks: [Int: String] = [:]
        private(set) var finished = false

        init(continuation: AsyncThrowingStream<AIUpdate, any Error>.Continuation) { self.continuation = continuation }

        func start(_ id: String) {
            self.id = id
            let pending = buffered
            buffered = []
            pending.forEach(receive)
        }

        func receive(_ event: RealtimeEvent) {
            guard !finished else { return }
            guard let id else { buffered.append(event); return }
            guard event.data?["generation_id"]?.stringValue == id else { return }
            switch event.type {
            case "ai.delta":
                if let seq = event.data?["seq"]?.intValue, let text = event.data?["text"]?.stringValue {
                    chunks[seq] = text
                    continuation.yield(.delta(chunks.keys.sorted().compactMap { chunks[$0] }.joined()))
                }
            case "ai.done":
                finish(event.data?["output"] ?? .null)
            case "ai.error":
                fail(ILError(kind: .api(status: 422, code: event.data?["code"]?.stringValue ?? "ai_error"),
                             message: "The AI couldn't do that. Try rephrasing."))
            default: break
            }
        }

        func finish(_ output: JSONValue) {
            guard !finished else { return }
            finished = true
            continuation.yield(.done(output: output))
            continuation.finish()
        }

        func fail(_ error: ILError) {
            guard !finished else { return }
            finished = true
            continuation.finish(throwing: error)
        }
    }

    /// REST fallback (#537): poll the generation when no realtime result has arrived.
    private static func poll(_ id: String, in session: Session, follower: Follower) async throws {
        var waited: Duration = .zero
        while !follower.finished && !Task.isCancelled && waited < .seconds(90) {
            try await Task.sleep(for: .seconds(1))
            waited += .seconds(1)
            if follower.finished { return }
            if session.realtimeState == .connected && waited < .seconds(8) { continue }
            let generation = try await session.client.getAiGenerationsId(path: .init(id: id)).ok.body.json
            let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(generation))
            switch json["status"]?.stringValue {
            case "done", "applied": follower.finish(json["output"] ?? .null)
            case "failed": follower.fail(ILError(kind: .api(status: 422, code: "ai_failed"), message: "The AI couldn't do that. Try again."))
            default: continue
            }
        }
    }

    /// Applies a preview that creates something (series, documents, lists, thread drafts) and
    /// returns the `ai.applied` data (the new IDs), with a REST fallback on the generation.
    public func confirm(generationID: String, edits: JSONValue? = nil, syndicationAccountIDs: [String] = []) async throws -> JSONValue {
        var applied: JSONValue?
        let listener = session.hub.listen("ai.applied") { event in
            if event.data?["generation_id"]?.stringValue == generationID { applied = event.data }
        }
        defer { session.hub.stopListening(listener) }
        try await api {
            var body: [String: JSONValue] = ["generation_id": .string(generationID)]
            if let edits { body["edits"] = edits }
            if !syndicationAccountIDs.isEmpty {
                body["syndication"] = ["targets": .array(syndicationAccountIDs.map { ["account_id": .string($0)] })]
            }
            _ = try await session.client.postAiConfirm(body: .json(try payload(.object(body)))).accepted
        }
        for attempt in 0..<60 {
            if let applied { return applied }
            try await Task.sleep(for: .milliseconds(attempt < 10 ? 50 : 500))
            if attempt >= 10, attempt % 4 == 0 {
                let generation = try await api { try json(try await session.client.getAiGenerationsId(path: .init(id: generationID)).ok.body.json) }
                if generation["status"]?.stringValue == "applied" { return generation["applied"] ?? [:] }
            }
        }
        throw ILError(kind: .unexpected, message: "Applying the AI result is taking longer than expected.")
    }
}

public extension Session {
    var ai: AIService { AIService(session: self) }
}
