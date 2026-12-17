import Foundation
import ILAPI

/// Sends a file to the presigned S3 POST returned by `POST /v1/media/uploads`.
public struct MediaUploader: Sendable {
    public var upload: @Sendable (_ url: URL, _ fields: [String: String], _ file: Data, _ filename: String, _ contentType: String) async throws -> Void

    public init(upload: @escaping @Sendable (URL, [String: String], Data, String, String) async throws -> Void) {
        self.upload = upload
    }

    /// Multipart POST: every field first, the file last (Building a native app guide).
    public static let urlSession = MediaUploader { url, fields, file, filename, contentType in
        let boundary = "il-\(UUID().uuidString)"
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n")
        }
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: \(contentType)\r\n\r\n")
        body.append(file)
        append("\r\n--\(boundary)--\r\n")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await URLSession.shared.upload(for: request, from: body)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ILError(kind: .unexpected, message: "The upload didn't finish. Try again.")
        }
    }
}

/// A media item as the UI shows it.
public struct MediaItem: Decodable, Identifiable, Hashable, Sendable {
    public var id: String
    public var kind: String
    public var status: String
    public var url: String?
    public var previewURL: String?
    public var altText: String?
    enum CodingKeys: String, CodingKey { case id, kind, status, url, previewURL = "preview_url", altText = "alt_text" }

    public init(_ value: some Encodable) throws { self = try Remap.decode(MediaItem.self, from: value) }

    public var isReady: Bool { status == "ready" }
    public var failed: Bool { status == "failed" || status == "quarantined" }
}

/// Upload, processing status and alt text (SPECIFICATION.md 6.2, 3.2).
public struct MediaService: Sendable {
    let client: Client
    let uploader: MediaUploader

    public init(client: Client, uploader: MediaUploader) {
        self.client = client
        self.uploader = uploader
    }

    public static func contentType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "heic": "image/heic"
        case "heif": "image/heif"
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        case "webm": "video/webm"
        case "csv": "text/csv"
        case "tsv": "text/tab-separated-values"
        case "zip": "application/zip"
        default: "application/octet-stream"
        }
    }

    /// Starts an upload and sends the file. Processing continues on the server
    /// (`pending → processing → ready`); watch `media.ready` or poll `status(_:)`.
    public func upload(_ data: Data, filename: String, contentType: String, purpose: String) async throws -> String {
        try await api {
            let kind: Operations.PostMediaUploads.Input.Body.JsonPayload.KindPayload =
                contentType.hasPrefix("video/") ? .video : (contentType.hasPrefix("image/") ? .image : .file)
            let started = try await client.postMediaUploads(body: .json(.init(
                bytes: data.count, contentType: contentType, kind: kind, purpose: .init(rawValue: purpose)
            ))).created.body.json
            guard let url = URL(string: started.upload.url) else {
                throw ILError(kind: .unexpected, message: "The upload address was invalid.")
            }
            let fieldsJSON = try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(started.upload.fields))
            let fields = fieldsJSON.compactMapValues(\.stringValue)
            try await uploader.upload(url, fields, data, filename, contentType)
            return started.mediaId
        }
    }

    public func status(_ id: String) async throws -> MediaItem {
        try await api { try MediaItem(try await client.getMediaId(path: .init(id: id)).ok.body.json) }
    }

    public func setAltText(_ id: String, _ text: String) async throws {
        try await api { _ = try await client.patchMediaId(path: .init(id: id), body: .json(.init(altText: text))).ok }
    }

    /// Polls until the media is ready or failed (for plain files, or when realtime is down).
    public func waitUntilReady(_ id: String, timeout: TimeInterval = 120) async throws -> MediaItem {
        let deadline = Date.now.addingTimeInterval(timeout)
        var delay: Duration = .milliseconds(300)
        while Date.now < deadline {
            let item = try await status(id)
            if item.isReady || item.failed { return item }
            try await Task.sleep(for: delay)
            delay = min(delay * 2, .seconds(3))
        }
        throw ILError(kind: .unexpected, message: "Processing is taking longer than expected.")
    }
}

public extension Session {
    var media: MediaService { MediaService(client: client, uploader: uploader) }
}
