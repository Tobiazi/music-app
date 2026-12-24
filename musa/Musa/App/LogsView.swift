import SwiftUI
import UIKit

/// Settings, Logs: everything Musa noted lately, from every part of the
/// app, newest first, to copy and send when something goes wrong.
struct LogsView: View {
    /// Filled when the page appears, before its first frame. Nil until then.
    /// A starting value would be read again each time Settings redraws.
    @State private var entries: [AppLog.Entry]?
    /// The entries that the filters let through, oldest first.
    @State private var shown: [AppLog.Entry] = []
    /// `shown` as text for the share sheet, which wants it before anyone
    /// opens it. Written off the main thread, since 2000 lines take a while.
    /// Nil until it's there.
    @State private var shareText: String?
    @State private var category: AppLog.Category?
    @State private var errorsOnly = false
    @State private var copied = false
    @State private var confirmsClear = false

    /// What the shared text was made from.
    private struct TextKey: Hashable {
        let first, last: Int?
        let count: Int
        let category: AppLog.Category?
        let errorsOnly: Bool
    }

    private var textKey: TextKey {
        TextKey(first: shown.first?.id, last: shown.last?.id, count: shown.count, category: category, errorsOnly: errorsOnly)
    }

    private func show(_ latest: [AppLog.Entry]) {
        entries = latest
        shown = latest.filter { (category == nil || $0.category == category) && (!errorsOnly || $0.isError) }
    }

    private func filterChanged() {
        copied = false
        // The old filter's lines must not be shared.
        shareText = nil
        show(entries ?? [])
    }

    /// The same as `AppLog.text`, with the lines written off the main thread.
    static func text(of entries: [AppLog.Entry]) async -> String {
        // The first line has the number of entries at its end.
        let empty = AppLog.text([])
        let header = String(empty.dropLast("0 entries".count)) + "\(entries.count) entries"
        let lines = await Task.detached(priority: .userInitiated) {
            entries.map { "\n" + $0.line }.joined()
        }.value
        return header + lines
    }

    var body: some View {
        MusaList {
            Section {
                Picker("Show", selection: $category) {
                    Text("Everything").tag(AppLog.Category?.none)
                    ForEach(AppLog.Category.allCases) { Text($0.title).tag(AppLog.Category?.some($0)) }
                }
                Toggle("Errors only", isOn: $errorsOnly)
                Button {
                    UIPasteboard.general.string = AppLog.text(shown)
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy \(shown.count) entries", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(shown.isEmpty)
            } footer: {
                Text("Copy and paste them into a message to report a bug. Network entries leave out addresses' queries, where tokens can be.")
            }

            Section {
                if entries != nil, shown.isEmpty {
                    Text("Nothing here yet.").foregroundStyle(.secondary)
                }
                ForEach(shown.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            if entry.isError {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                            }
                            Text(entry.category.title).fontWeight(.semibold)
                            Spacer()
                            Text(entry.date.formatted(date: .abbreviated, time: .standard)).monospacedDigit()
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Text(entry.text)
                            .font(.footnote.monospaced())
                            .foregroundStyle(entry.isError ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .navigationTitle("Logs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ShareLink(item: shareText ?? "") { Label("Share", systemImage: "square.and.arrow.up") }
                        .disabled(shareText == nil)
                    Button("Clear logs", systemImage: "trash", role: .destructive) { confirmsClear = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("Clear all logs?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Clear logs", role: .destructive) {
                AppLog.clear()
                // Made again only when `shown` changes.
                if !shown.isEmpty { shareText = nil }
                show([])
            }
        }
        .onAppear { show(AppLog.entries) }
        .onChange(of: category) { filterChanged() }
        .onChange(of: errorsOnly) { filterChanged() }
        .task(id: textKey) {
            // Not before the entries are there.
            guard entries != nil else { return }
            let text = await Self.text(of: shown)
            // The text from before stays until then.
            if !Task.isCancelled { shareText = text }
        }
        .task {
            // New entries come in while the page is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                let latest = AppLog.entries
                if latest.last?.id != entries?.last?.id { show(latest) }
            }
        }
    }
}
