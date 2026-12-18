import AppKit
import ILCore
import SwiftUI

/// One attachment in the composer: uploading, processing, ready or failed, with alt text.
public struct Attachment: Identifiable, Hashable {
    public var id = UUID()
    var mediaID: String?
    var filename: String
    var preview: NSImage?
    var isVideo: Bool
    var alt = ""
    var status = "uploading"
    var error: String?

    var isReady: Bool { status == "ready" }
}

/// Attachments: up to 8 images or 1 video, alt text each (SPECIFICATION.md 6.2).
@MainActor
@Observable
public final class AttachmentModel {
    public var items: [Attachment] = []
    public var error: String?
    let purpose: String

    public init(purpose: String = "message") { self.purpose = purpose }

    public var hasVideo: Bool { items.contains(where: \.isVideo) }
    public var allReady: Bool { items.allSatisfy(\.isReady) }
    public var mediaIDs: [String] { items.compactMap(\.mediaID) }

    public func add(urls: [URL], session: Session, imagesOnly: Bool = false) {
        for url in urls {
            let type = MediaService.contentType(for: url)
            let isVideo = type.hasPrefix("video/")
            guard type.hasPrefix("image/") || (isVideo && !imagesOnly) else { error = imagesOnly ? "Only images can be attached here." : "Only images and videos can be attached."; continue }
            if isVideo && !items.isEmpty || hasVideo { error = "A message can have 1 video, or up to 8 images."; continue }
            guard items.count < 8 else { error = "A message can have up to 8 images."; continue }
            var item = Attachment(filename: url.lastPathComponent, preview: NSImage(contentsOf: url), isVideo: isVideo)
            items.append(item)
            let id = item.id
            Task {
                do {
                    let data = try Data(contentsOf: url)
                    let mediaID = try await session.media.upload(data, filename: url.lastPathComponent, contentType: type, purpose: purpose)
                    update(id) { $0.mediaID = mediaID; $0.status = "processing" }
                    let ready = try await session.media.waitUntilReady(mediaID)
                    update(id) { $0.status = ready.isReady ? "ready" : "failed" }
                } catch {
                    item.status = "failed"
                    update(id) { $0.status = "failed"; $0.error = ILError.from(error).message }
                }
            }
        }
    }

    public func remove(_ id: UUID) { items.removeAll { $0.id == id } }

    func update(_ id: UUID, _ change: (inout Attachment) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }

    /// Saves alt text for every attachment before posting.
    public func saveAltText(session: Session) async throws {
        for item in items where !item.alt.isEmpty {
            if let id = item.mediaID { try await session.media.setAltText(id, item.alt) }
        }
    }
}

public struct AttachmentStrip: View {
    @Bindable var model: AttachmentModel

    public init(model: AttachmentModel) { self.model = model }

    public var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) {
                ForEach($model.items) { $item in
                    VStack(alignment: .leading, spacing: 4) {
                        ZStack(alignment: .topTrailing) {
                            Group {
                                if let preview = item.preview {
                                    Image(nsImage: preview).resizable().scaledToFill()
                                } else {
                                    Image(systemName: item.isVideo ? "film" : "photo").font(.largeTitle).foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 96, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay { if !item.isReady && item.status != "failed" { ProgressView().controlSize(.small) } }
                            Button { model.remove(item.id) } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Remove \(item.filename)")
                        }
                        TextField("Alt text", text: $item.alt, axis: .vertical)
                            .lineLimit(1...3)
                            .frame(width: 96)
                            .font(.caption)
                            .accessibilityIdentifier("alt-text-\(item.filename)")
                        if item.status == "failed" {
                            Text(item.error ?? "Upload failed").font(.caption2).foregroundStyle(.red)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("attachment-\(item.filename)")
                }
            }
        }
    }
}


public extension AttachmentModel {
    func clear() { items = []; error = nil }
}
