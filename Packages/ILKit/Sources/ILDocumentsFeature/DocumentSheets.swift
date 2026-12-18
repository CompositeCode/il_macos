import ILCore
import SwiftUI

/// Alt text for an inserted image.
struct AltTextPrompt: View {
    @Binding var alt: String
    let done: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Describe this image").font(.headline)
            TextField("Alt text", text: $alt, axis: .vertical)
                .lineLimit(2...4)
                .accessibilityIdentifier("image-alt")
            Text("Alt text helps people who use screen readers.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { done(false) }.keyboardShortcut(.cancelAction)
                Button("Insert") { done(true) }.keyboardShortcut(.defaultAction).accessibilityIdentifier("image-insert")
            }
        }
        .padding()
        .frame(width: 380)
    }
}

/// The merge sheet: Keep mine / Take theirs / Merge manually (7.3).
struct MergeSheet: View {
    let conflict: DocumentEditor.Conflict
    let resolve: (DocumentEditor.Resolution) -> Void
    @State private var manual: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("This document changed elsewhere").font(.title3.bold())
            Text(conflict.message + " Choose what to keep before saving again.").foregroundStyle(.secondary)
            if let manual {
                TextEditor(text: Binding(get: { manual }, set: { self.manual = $0 }))
                    .font(.body.monospaced())
                    .frame(minHeight: 260)
                    .accessibilityIdentifier("merge-editor")
                HStack {
                    Button("Back") { self.manual = nil }
                    Spacer()
                    Button("Use This Text") { resolve(.merged(manual)) }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("merge-use")
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    column("Your version", conflict.mine)
                    column("Their version", conflict.theirs)
                }
                .frame(minHeight: 240)
                HStack {
                    Button("Merge Manually…") { manual = conflict.mergeDraft }.accessibilityIdentifier("merge-manual")
                    Spacer()
                    Button("Take Theirs") { resolve(.takeTheirs) }.accessibilityIdentifier("merge-take-theirs")
                    Button("Keep Mine") { resolve(.keepMine) }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("merge-keep-mine")
                }
            }
        }
        .padding()
        .frame(minWidth: 640, minHeight: 380)
        .interactiveDismissDisabled()
        .accessibilityIdentifier("merge-sheet")
    }

    private func column(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.headline)
            ScrollView { Text(text).font(.body.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .padding(6)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// Identifiable wrapper for presenting Send to….
struct SendSourceBox: Identifiable {
    let id = UUID()
    let source: SendSource
    /// Preselected when it came from a drop onto the document (spec 12, "Other ways in").
    var destination: SendDestination?
}
