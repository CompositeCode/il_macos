import Foundation
import ILAPI
import ILCore
import OpenAPIRuntime

/// The three requests collaborative editing needs (spec 7.3 steps 1–3). A protocol so the sync
/// service is tested against the mock API and against fakes that fail on purpose.
public protocol DocumentSyncAPI: Sendable {
    /// `GET /v1/documents/{id}`: metadata, `my_role`, `schema_version`.
    func document(_ id: String) async throws -> DocumentItem
    /// `GET /v1/documents/{id}/state`: one v1 update and its watermark (`ETag`).
    func state(_ id: String) async throws -> (state: Data, watermark: Int)
    /// `POST /v1/documents/{id}/updates` (≤ 256 KB): the new and previous watermarks.
    func postUpdate(_ id: String, _ update: Data) async throws -> (watermark: Int, previous: Int)
}

/// The generated client (with the app's auth, refresh and error middlewares).
public struct LiveDocumentSyncAPI: DocumentSyncAPI {
    let client: Client
    let documents: DocumentService

    public init(client: Client, documents: DocumentService) {
        self.client = client
        self.documents = documents
    }

    public func document(_ id: String) async throws -> DocumentItem {
        try await documents.document(id)
    }

    public func state(_ id: String) async throws -> (state: Data, watermark: Int) {
        do {
            let ok = try await client.getDocumentsIdState(path: .init(id: id)).ok
            let body = try await Data(collecting: ok.body.binary, upTo: 64 * 1_048_576)
            return (body, Watermark.parse(ok.headers.eTag) ?? 0)
        } catch {
            throw ILError.from(error)
        }
    }

    public func postUpdate(_ id: String, _ update: Data) async throws -> (watermark: Int, previous: Int) {
        do {
            let ack = try await client.postDocumentsIdUpdates(path: .init(id: id), body: .binary(HTTPBody(update))).ok.body.json
            return (Int(ack.watermark) ?? 0, Int(ack.prevWatermark) ?? 0)
        } catch {
            throw ILError.from(error)
        }
    }
}

enum Watermark {
    /// `W/"123"` → 123.
    static func parse(_ etag: String?) -> Int? {
        guard let etag else { return nil }
        return Int(etag.filter(\.isNumber))
    }
}

/// lib0 encoding pieces shared by state vectors and y-protocols awareness.
enum Lib0 {
    static func writeVarUint(_ value: UInt64, to data: inout Data) {
        var v = value
        while v > 0x7F {
            data.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        data.append(UInt8(v))
    }

    static func writeVarString(_ string: String, to data: inout Data) {
        let bytes = Data(string.utf8)
        writeVarUint(UInt64(bytes.count), to: &data)
        data.append(bytes)
    }

    struct Reader {
        let data: Data
        var index: Data.Index
        init(_ data: Data) { self.data = data; index = data.startIndex }

        mutating func varUint() throws -> UInt64 {
            var result: UInt64 = 0, shift: UInt64 = 0
            while true {
                guard index < data.endIndex, shift < 64 else { throw CocoaError(.coderReadCorrupt) }
                let byte = data[index]
                index += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte < 0x80 { return result }
                shift += 7
            }
        }

        mutating func varString() throws -> String {
            let count = Int(try varUint())
            guard data.distance(from: index, to: data.endIndex) >= count else { throw CocoaError(.coderReadCorrupt) }
            let bytes = data[index..<(index + count)]
            index += count
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    /// `Y.encodeStateVector` ⇄ `[clientID: clock]`.
    static func decodeStateVector(_ data: Data) throws -> [UInt64: UInt64] {
        var reader = Reader(data)
        let count = try reader.varUint()
        var out: [UInt64: UInt64] = [:]
        for _ in 0..<count {
            let client = try reader.varUint()
            out[client] = try reader.varUint()
        }
        return out
    }

    static func encodeStateVector(_ vector: [UInt64: UInt64]) -> Data {
        var data = Data()
        writeVarUint(UInt64(vector.count), to: &data)
        for (client, clock) in vector.sorted(by: { $0.key > $1.key }) {
            writeVarUint(client, to: &data)
            writeVarUint(clock, to: &data)
        }
        return data
    }
}
