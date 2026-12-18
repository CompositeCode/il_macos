import AppKit
import ILCore
import SwiftUI
import UniformTypeIdentifiers

/// Saving exports through `NSSavePanel` (sandbox: user-selected read-write).
@MainActor
public enum ExportSaver {
    /// Asks where to save `text` and writes it. Returns `false` when cancelled.
    @discardableResult
    public static func save(text: String, suggestedName: String, type: UTType) throws -> Bool {
        guard let url = choose(suggestedName: suggestedName, type: type) else { return false }
        try Data(text.utf8).write(to: url, options: .atomic)
        return true
    }

    /// Downloads a finished job's file and saves it where the person chooses.
    @discardableResult
    public static func download(_ source: URL, suggestedName: String, type: UTType) async throws -> Bool {
        guard let destination = choose(suggestedName: suggestedName, type: type) else { return false }
        let (temporary, response) = try await URLSession.shared.download(from: source)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ILError(kind: .unexpected, message: "The download didn't finish. Try again from Settings → Data.")
        }
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.moveItem(at: temporary, to: destination)
        return true
    }

    static func choose(suggestedName: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Running and finished export/import jobs, with a Save button for ready downloads.
public struct JobStatusList: View {
    let runner: JobRunner
    @State private var error: ILError?

    public init(runner: JobRunner) { self.runner = runner }

    public var body: some View {
        if !runner.jobs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if let error { ErrorBanner(error) }
                ForEach(runner.jobs) { job in
                    HStack {
                        if job.isFinished {
                            Image(systemName: job.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(job.failed ? .orange : .green)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Text(job.title)
                        Text(job.isFinished ? (job.failed ? "Failed" : "Ready") : "Preparing…").foregroundStyle(.secondary)
                        Spacer()
                        if let url = job.downloadURL, !job.failed {
                            Button("Save…") {
                                Task {
                                    do {
                                        let type: UTType = url.pathExtension == "pdf" ? .pdf : (url.pathExtension == "zip" ? .zip : .data)
                                        if try await ExportSaver.download(url, suggestedName: "\(job.title).\(url.pathExtension)", type: type) {
                                            runner.dismiss(job.id)
                                        }
                                    } catch {
                                        self.error = ILError.from(error)
                                    }
                                }
                            }
                            .accessibilityIdentifier("job-save-\(job.id)")
                        }
                        if job.isFinished {
                            Button { runner.dismiss(job.id) } label: { Image(systemName: "xmark") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Dismiss")
                        }
                    }
                    .font(.callout)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("job-\(job.status)")
                }
            }
            .padding(8)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
