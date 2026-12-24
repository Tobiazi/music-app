import SwiftUI
import UIKit

/// Settings, Logs: everything Musa noted lately, from every part of the
/// app, newest first, to copy and send when something goes wrong.
struct LogsView: View {
    /// Filled when the page appears, before its first frame. Nil until then.
    /// A starting value would be read again each time Settings redraws.
    @State private var entries: [AppLog.Entry]?
    @State private var category: AppLog.Category?
    @State private var errorsOnly = false
    @State private var copied = false
    @State private var confirmsClear = false

    private var shown: [AppLog.Entry] {
        (entries ?? []).filter { (category == nil || $0.category == category) && (!errorsOnly || $0.isError) }
    }

    var body: some View {
        let shown = shown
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
                    ShareLink(item: AppLog.text(shown)) { Label("Share", systemImage: "square.and.arrow.up") }
                    Button("Clear logs", systemImage: "trash", role: .destructive) { confirmsClear = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("Clear all logs?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Clear logs", role: .destructive) {
                AppLog.clear()
                entries = []
            }
        }
        .onAppear { entries = AppLog.entries }
        .onChange(of: category) { copied = false }
        .onChange(of: errorsOnly) { copied = false }
        .task {
            // New entries come in while the page is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                let latest = AppLog.entries
                if latest.last?.id != entries?.last?.id { entries = latest }
            }
        }
    }
}
