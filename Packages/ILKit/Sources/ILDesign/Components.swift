import ILCore
import SwiftUI

/// Initials avatar (remote images arrive with media support).
public struct AvatarView: View {
    let name: String
    let size: CGFloat
    let url: URL?

    /// Initials on a colour from the name, or the picture at `url` once it loads.
    public init(name: String, size: CGFloat = 32, url: URL? = nil) {
        self.name = name
        self.size = size
        self.url = url
    }

    public var body: some View {
        let initials = name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
        let placeholder = Circle()
            .fill(Color(hue: Double(name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % 360) / 360, saturation: 0.35, brightness: 0.75).gradient)
            .overlay(Text(initials.uppercased()).font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(.white))
        Group {
            if let url {
                AsyncImage(url: url) { image in image.resizable().scaledToFill() } placeholder: { placeholder }
                    .clipShape(Circle())
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Lightweight Markdown as used by messages, bios and comments.
public struct MarkdownText: View {
    let source: String

    public init(_ source: String) { self.source = source }

    public var body: some View {
        Text(Self.attributed(source)).textSelection(.enabled)
    }

    public static func attributed(_ source: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
    }
}

/// An inline, dismissible error with the server's safe-to-show message.
public struct ErrorBanner: View {
    let error: ILError
    let retry: (() -> Void)?

    public init(_ error: ILError, retry: (() -> Void)? = nil) {
        self.error = error
        self.retry = retry
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: error.kind == .offline ? "wifi.slash" : "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(error.message).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let retry { Button("Retry", action: retry) }
        }
        .padding(10)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("error-banner")
    }
}

/// Relative time with the absolute time as a tooltip.
public struct TimeLabel: View {
    let date: Date?

    public init(_ date: Date?) { self.date = date }

    public var body: some View {
        if let date {
            Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                .help(date.formatted(date: .complete, time: .shortened))
        }
    }
}

/// Empty and loading placeholders.
public struct PlaceholderView: View {
    let title: String
    let systemImage: String
    let message: String?

    public init(_ title: String, systemImage: String, message: String? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.message = message
    }

    public var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            if let message { Text(message) }
        }
    }
}

/// Runs an async action and keeps its error, so views don't repeat the same do/catch.
@MainActor
@Observable
public final class ActionState {
    public var isRunning = false
    public var error: ILError?

    public init() {}

    public func run(_ work: @MainActor () async throws -> Void) async {
        isRunning = true
        error = nil
        defer { isRunning = false }
        do {
            try await work()
        } catch {
            self.error = ILError.from(error)
        }
    }
}
