import Observation
import SwiftUI

// MARK: - Saving to the library

/// "Save" or "Saved" as a glass pill under a page's title, like Follow on
/// artist pages.
struct SavePill: View {
    let isSaved: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(isSaved ? "In your library" : "Add to library", systemImage: isSaved ? "checkmark" : "plus")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(isSaved ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .contentTransition(.symbolEffect(.replace))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

// MARK: - Searching and sorting lists

/// "1 track" or "12 tracks".
func trackCount(_ count: Int) -> String { "\(count) \(count == 1 ? "track" : "tracks")" }

extension String {
    /// Contains the text, ignoring case, accents and the kind of apostrophe.
    func finds(_ query: String) -> Bool {
        replacingOccurrences(of: "\u{2019}", with: "'")
            .localizedStandardContains(query.replacingOccurrences(of: "\u{2019}", with: "'"))
    }
}

extension Track {
    /// True when the title, an artist or the album contains the text.
    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return displayTitle.finds(query) || artistNames.finds(query) || (album?.title.finds(query) ?? false)
    }
}

extension Album {
    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        return query.isEmpty || title.finds(query) || artistNames.finds(query)
    }

    /// "Album", "Single" or "EP".
    var typeName: String? { albumType.map { $0 == "EP" ? $0 : $0.capitalized } }
}

/// The order of a playlist's tracks on its page. Sorting happens on the
/// phone, since Tidal sorts only the user's collections.
enum TrackOrder: String, CaseIterable, Identifiable {
    case original, title, artist, album, duration

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: "Playlist order"
        case .title: "Title"
        case .artist: "Artist"
        case .album: "Album"
        case .duration: "Length"
        }
    }

    /// Sorts rows that keep their place in the original list.
    func sorted(_ rows: [(index: Int, track: Track)]) -> [(index: Int, track: Track)] {
        func text(_ value: String) -> String { value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        switch self {
        case .original: return rows
        case .title: return rows.sorted { text($0.track.displayTitle) < text($1.track.displayTitle) }
        case .artist: return rows.sorted { text($0.track.artistNames) < text($1.track.artistNames) }
        case .album: return rows.sorted { text($0.track.album?.title ?? "") < text($1.track.album?.title ?? "") }
        case .duration: return rows.sorted { $0.track.duration < $1.track.duration }
        }
    }
}

/// A search field and a sort menu, above the tracks of a detail page.
struct ListFilterBar<SortItems: View>: View {
    @Binding var query: String
    var prompt = "Find in tracks"
    @ViewBuilder let sortItems: SortItems

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(prompt, text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .glassEffect(.regular, in: .capsule)

            Menu {
                sortItems
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .menuGlass(in: .circle)
            .accessibilityLabel("Sort")
        }
    }
}

/// A picker of a collection's sort orders, for a sort menu.
struct SortPicker<Sort: CollectionSort>: View {
    @Binding var selection: Sort

    var body: some View {
        Picker("Sort by", selection: $selection) {
            ForEach(Sort.allCases) { Text($0.title).tag($0) }
        }
    }
}

// MARK: - Offline

/// Shown at the top of Home and Library without a connection. Opens Downloads.
struct OfflineBanner: View {
    @Environment(NetworkMonitor.self) private var network

    var body: some View {
        if network.kind == .offline {
            NavigationLink(value: Route.downloads) {
                HStack(spacing: 12) {
                    Image(systemName: "wifi.slash")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("You're offline")
                            .font(.subheadline.weight(.semibold))
                        Text("Downloaded music still plays.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text("Downloads")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tint)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(14)
                .contentShape(RoundedRectangle(cornerRadius: 16))
                .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Selecting tracks

/// The tracks picked on one page, keyed by their place in the page's list,
/// so a track that's in a playlist twice can be picked once.
@MainActor
@Observable
final class TrackSelection {
    var context: PlayContext
    private(set) var isActive = false
    private(set) var selected: [Int: Track] = [:]
    /// Every row of the page, for "Select all".
    @ObservationIgnored var allRows: () -> [(index: Int, track: Track)] = { [] }
    /// Removes rows from the page's playlist. Set only on the user's own playlists.
    @ObservationIgnored var removeFromPlaylist: (([Int: Track]) async -> Void)?

    init(context: PlayContext) {
        self.context = context
    }

    /// The selected tracks in the page's order.
    var tracks: [Track] {
        selected.sorted { $0.key < $1.key }.map(\.value)
    }

    func begin(with index: Int? = nil, track: Track? = nil) {
        selected = [:]
        if let index, let track { selected[index] = track }
        isActive = true
    }

    func toggle(_ index: Int, _ track: Track) {
        if selected[index] == nil { selected[index] = track } else { selected[index] = nil }
    }

    func isSelected(_ index: Int) -> Bool { selected[index] != nil }

    /// True when every row of the page, or of its search, is picked.
    var hasAll: Bool {
        let rows = allRows()
        return !rows.isEmpty && rows.allSatisfy { selected[$0.index] != nil }
    }

    /// Picks every row of the page or its search, or none of them when all
    /// are picked. Rows picked in an earlier search stay.
    func selectAll() {
        let clears = hasAll
        for row in allRows() { selected[row.index] = clears ? nil : row.track }
    }

    func end() {
        isActive = false
        selected = [:]
    }
}

extension View {
    /// Lets the rows below pick tracks for `selection`, and shows its actions
    /// in the dock while picking.
    func trackSelection(_ selection: TrackSelection) -> some View {
        modifier(TrackSelectionModifier(selection: selection))
    }
}

private struct TrackSelectionModifier: ViewModifier {
    let selection: TrackSelection
    @Environment(AppNavigation.self) private var navigation

    func body(content: Content) -> some View {
        content
            .environment(selection)
            .onChange(of: selection.isActive) { _, active in
                if active {
                    navigation.activeSelection = selection
                } else if navigation.activeSelection === selection {
                    navigation.activeSelection = nil
                }
            }
            .onDisappear {
                selection.end()
                if navigation.activeSelection === selection { navigation.activeSelection = nil }
                // The closures hold the page, which holds the selection, so
                // the page would stay in memory. The page's task sets them
                // again when it shows.
                selection.allRows = { [] }
                selection.removeFromPlaylist = nil
            }
    }
}

/// The dock while tracks are picked: the count, Select all, Done, and what
/// can be done with the picked tracks.
struct SelectionBar: View {
    let selection: TrackSelection

    @Environment(MusaPlayer.self) private var player
    @Environment(AppNavigation.self) private var navigation
    @Environment(DownloadStore.self) private var downloads
    @Environment(LibraryState.self) private var library
    @State private var isWorking = false
    @State private var confirmsRemove = false

    var body: some View {
        let tracks = selection.tracks
        VStack(spacing: 10) {
            HStack {
                Button(selection.hasAll ? "Select none" : "Select all") {
                    withAnimation(.snappy) { selection.selectAll() }
                }
                Spacer()
                Text(tracks.isEmpty ? "Pick tracks" : "\(tracks.count) selected")
                    .font(.subheadline.weight(.semibold))
                    .contentTransition(.numericText())
                Spacer()
                Button("Done") { withAnimation(.snappy) { selection.end() } }
                    .fontWeight(.semibold)
            }
            .font(.subheadline)
            .padding(.horizontal, 6)

            HStack(spacing: 8) {
                action("Play next", "text.line.first.and.arrowtriangle.forward") {
                    player.playNext(tracks, context: selection.context)
                    finish("Playing \(trackCount(tracks.count)) next")
                }
                action("Queue", "text.line.last.and.arrowtriangle.forward") {
                    player.addToQueue(tracks, context: selection.context)
                    finish("Added \(trackCount(tracks.count)) to the queue")
                }
                action("Playlist", "text.badge.plus") {
                    navigation.addToPlaylist = AddToPlaylistRequest(tracks: tracks, title: trackCount(tracks.count))
                    selection.end()
                }
                action("Like", "heart") {
                    Task { await like(tracks) }
                }
                action("Download", "arrow.down.circle") {
                    downloads.download(tracks)
                    finish("Downloading \(trackCount(tracks.count))")
                }
                if selection.removeFromPlaylist != nil {
                    action("Remove", "minus.circle", role: .destructive) {
                        // Removing is final in Tidal, so more than one asks first.
                        if tracks.count > 1 { confirmsRemove = true } else { removePicked() }
                    }
                }
            }
            .disabled(tracks.isEmpty || isWorking)
        }
        .confirmationDialog("Remove \(tracks.count) tracks from the playlist?", isPresented: $confirmsRemove, titleVisibility: .visible) {
            Button("Remove \(tracks.count) tracks", role: .destructive) { removePicked() }
        }
        .padding(12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24))
    }

    private func action(_ title: String, _ systemImage: String, role: ButtonRole? = nil, run: @escaping () -> Void) -> some View {
        Button(role: role, action: run) {
            VStack(spacing: 4) {
                Image(systemName: systemImage).font(.body.weight(.semibold))
                Text(title).font(.caption2.weight(.medium)).lineLimit(1)
            }
            .foregroundStyle(role == .destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func finish(_ message: String) {
        navigation.showToast(message)
        withAnimation(.snappy) { selection.end() }
    }

    private func removePicked() {
        guard let remove = selection.removeFromPlaylist else { return }
        let picked = selection.selected
        isWorking = true
        Task {
            await remove(picked)
            isWorking = false
            selection.end()
        }
    }

    /// Likes the picked tracks that aren't liked yet.
    private func like(_ tracks: [Track]) async {
        isWorking = true
        // A track picked twice, as when it's in a playlist twice, would be
        // liked and then unliked again.
        var seen = Set<String>()
        let unliked = tracks.filter { !library.isLiked($0.id) && seen.insert($0.id).inserted }
        var failed = 0
        for track in unliked where !library.isLiked(track.id) {
            let message = await library.toggleLike(track)
            if message?.hasPrefix("Tidal didn't") ?? false { failed += 1 }
        }
        isWorking = false
        finish(failed == 0 ? "Liked \(trackCount(unliked.count))" : "Tidal didn't save \(failed) of them")
    }
}

// MARK: - Credits

extension View {
    /// Shows the credits sheet for `track`. Like the Add to playlist sheet,
    /// both the main view and Now Playing attach it.
    func creditsSheet(_ track: Binding<Track?>) -> some View {
        sheet(item: track) { track in
            CreditsView(track: track)
                .presentationDetents([.medium, .large])
                .musaTheme()
        }
    }
}

/// Who wrote, produced and played on a track, grouped by role.
struct CreditsView: View {
    let track: Track

    @Environment(TidalCatalog.self) private var catalog
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @State private var credits: [Credit] = []
    @State private var isLoading = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            MusaList {
                Section {
                    HStack(spacing: 12) {
                        ArtworkView(url: track.coverURL(width: 160), size: 52)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.displayTitle).font(.headline).lineLimit(2)
                            Text(track.artistNames).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                ForEach(groups) { group in
                    Section(group.role) {
                        ForEach(group.people) { credit in
                            if let artist = credit.artist {
                                Button {
                                    navigation.credits = nil
                                    navigation.open(.artist(artist))
                                } label: {
                                    HStack {
                                        Text(credit.name).foregroundStyle(.primary)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            } else {
                                Text(credit.name)
                            }
                        }
                    }
                }
                if let isrc = track.isrc {
                    Section("Recording") {
                        LabeledContent("ISRC", value: isrc)
                    }
                }
                if !isLoading, error == nil, credits.isEmpty {
                    Text("Tidal has no credits for this track.").foregroundStyle(.secondary)
                }
                LoadStateRow(isLoading: isLoading, error: error) {
                    Task { await load() }
                }
            }
            .navigationTitle("Credits")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await load() }
        }
    }

    private struct CreditGroup: Identifiable {
        let role: String
        let people: [Credit]
        var id: String { role }
    }

    /// Roles in the order Tidal first lists them, each person once per role.
    private var groups: [CreditGroup] {
        var order: [String] = []
        var byRole: [String: [Credit]] = [:]
        for credit in credits {
            if byRole[credit.role] == nil { order.append(credit.role) }
            if byRole[credit.role, default: []].contains(where: { $0.name == credit.name }) { continue }
            byRole[credit.role, default: []].append(credit)
        }
        return order.map { CreditGroup(role: $0, people: byRole[$0] ?? []) }
    }

    private func load() async {
        isLoading = true
        error = nil
        do {
            credits = try await catalog.credits(trackID: track.id)
        } catch {
            if !PagedLoader<Track>.isCancellation(error) { self.error = error.localizedDescription }
        }
        isLoading = false
    }
}
