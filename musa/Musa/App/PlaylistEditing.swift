import SwiftUI

extension View {
    /// Shows the Add to playlist sheet for `request`. A view that presents a
    /// sheet can't present a second one, so both the main view and Now Playing
    /// attach this, and only the frontmost of them gets the request.
    func addToPlaylistSheet(_ request: Binding<AddToPlaylistRequest?>) -> some View {
        sheet(item: request) { request in
            AddToPlaylistView(request: request)
                .presentationDetents([.medium, .large])
                .musaTheme()
        }
    }
}

/// Picks one of the user's playlists, or makes a new one, and adds the tracks to it.
struct AddToPlaylistView: View {
    let request: AddToPlaylistRequest

    @Environment(LibraryState.self) private var library
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @State private var showsNewPlaylist = false
    @State private var newName = ""
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            MusaList {
                Section {
                    Button {
                        newName = ""
                        showsNewPlaylist = true
                    } label: {
                        Label("New playlist", systemImage: "plus")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.tint)
                    }
                }
                Section("Your playlists") {
                    ForEach(library.ownPlaylists) { playlist in
                        Button {
                            Task { await add(to: playlist) }
                        } label: {
                            PlaylistRow(playlist: playlist)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if library.ownPlaylists.isEmpty {
                        Text("You have no playlists yet.").foregroundStyle(.secondary)
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red).font(.footnote) }
                }
            }
            .disabled(isWorking)
            .overlay { if isWorking { ProgressView() } }
            .navigationTitle(request.tracks.count == 1 ? "Add to playlist" : "Add \(request.tracks.count) tracks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .alert("New playlist", isPresented: $showsNewPlaylist) {
                TextField("Name", text: $newName)
                Button("Create") {
                    Task { await createAndAdd() }
                }
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Musa makes the playlist in your Tidal account and adds \(request.title) to it.")
            }
            .task { await library.refreshPlaylists() }
        }
    }

    private func add(to playlist: Playlist) async {
        isWorking = true
        error = nil
        do {
            try await library.add(request.tracks, to: playlist)
            navigation.showToast("Added to \(playlist.name)")
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
        isWorking = false
    }

    private func createAndAdd() async {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        isWorking = true
        error = nil
        do {
            let playlist = try await library.createPlaylist(name: name, isPublic: false)
            try await library.add(request.tracks, to: playlist)
            navigation.showToast("Made \(playlist.name) and added the tracks")
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
        isWorking = false
    }
}

/// Renames a playlist and removes or reorders its tracks. Each change goes
/// to Tidal right away.
struct EditPlaylistView: View {
    let playlist: Playlist
    /// Set once a change of the tracks is sent.
    @Binding private var changedTracks: Bool

    @Environment(TidalCatalog.self) private var catalog
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var description: String
    @State private var isPublic: Bool
    /// The details as Tidal has them, as far as this page knows.
    @State private var savedName: String
    @State private var savedDescription: String
    @State private var savedIsPublic: Bool
    @State private var items: [PlaylistItem]
    /// True while the rows are the page's, not yet known to match Tidal.
    @State private var startsWithRows: Bool
    @State private var isLoading = true
    /// True once every track is in the list. Until then the last row isn't
    /// the playlist's last.
    @State private var isWhole = false
    /// The last edit sent. Edits go to Tidal in order.
    @State private var lastEdit: Task<Void, Never>?
    @State private var waitingEdits = 0
    @State private var editFailed = false
    @State private var isSaving = false
    @State private var error: String?

    /// `rows` are every track as the page under the sheet has them, when it
    /// has them all.
    init(playlist: Playlist, rows: [PlaylistItem]?, changedTracks: Binding<Bool>) {
        self.playlist = playlist
        _changedTracks = changedTracks
        _items = State(initialValue: rows ?? [])
        _startsWithRows = State(initialValue: rows != nil)
        _name = State(initialValue: playlist.name)
        _description = State(initialValue: playlist.description ?? "")
        _isPublic = State(initialValue: playlist.isPublic)
        _savedName = State(initialValue: playlist.name)
        _savedDescription = State(initialValue: playlist.description ?? "")
        _savedIsPublic = State(initialValue: playlist.isPublic)
    }

    var body: some View {
        NavigationStack {
            MusaList {
                Section {
                    TextField("Name", text: $name)
                    TextField("Description", text: $description, axis: .vertical)
                        .lineLimit(1...4)
                    Toggle("Public", isOn: $isPublic)
                } header: {
                    Text("Details")
                } footer: {
                    Text(isPublic
                        ? "Anyone can find the playlist on Tidal and see it on your profile."
                        : "Only people with the link can open the playlist.")
                }
                Section {
                    ForEach(items) { item in
                        HStack(spacing: 12) {
                            ArtworkView(url: item.track.coverURL(width: 160), size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.track.displayTitle).lineLimit(1)
                                Text(item.track.artistNames)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .onDelete { offsets in remove(at: offsets) }
                    .onMove { source, destination in move(from: source, to: destination) }
                    // Each loaded page replaces the list, so edits wait for the last one.
                    .deleteDisabled(isLoading)
                    .moveDisabled(isLoading || !isWhole)
                    if isLoading { ProgressView().frame(maxWidth: .infinity) }
                    if !isLoading, !isWhole {
                        Button("Load the tracks again") { Task { await load() } }
                    }
                } header: {
                    Text(trackCount(items.count))
                } footer: {
                    Text("Drag the handles to reorder. Swipe left or tap the red button to remove.")
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red).font(.footnote) }
                }
            }
            .environment(\.editMode, .constant(.active))
            .disabled(isSaving)
            // The page under it loads a changed playlist again once this closes.
            .interactiveDismissDisabled(waitingEdits > 0)
            .navigationTitle("Edit playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        Task {
                            await lastEdit?.value
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await saveDetails() } }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || !detailsChanged)
                }
            }
            .task { await load() }
        }
    }

    private var detailsChanged: Bool {
        name != savedName || description != savedDescription || isPublic != savedIsPublic
    }

    private func load() async {
        isLoading = true
        isWhole = false
        let showsPageRows = startsWithRows
        if startsWithRows {
            startsWithRows = false
            // An edit of an old list could move or remove the wrong track, so
            // the rows stay locked until Tidal's date says they are right.
            if let known = playlist.lastModifiedAt, let fresh = try? await catalog.playlist(id: playlist.id),
               fresh.lastModifiedAt == known {
                isWhole = true
                isLoading = false
                return
            }
        }
        var all: [PlaylistItem] = []
        var cursor: String?
        do {
            for _ in 0..<1000 {
                let page = try await catalog.playlistItems(id: playlist.id, cursor: cursor)
                all += page.items
                items = all
                guard let next = page.nextCursor else {
                    isWhole = true
                    break
                }
                cursor = next
            }
        } catch {
            self.error = error.localizedDescription
            // Rows that Tidal didn't confirm can't be edited.
            if showsPageRows, all.isEmpty { items = [] }
        }
        isLoading = false
    }

    /// The rows are read at once, before anything can change the list.
    private func remove(at offsets: IndexSet) {
        guard !isLoading else { return }
        let removed = offsets.map { items[$0] }
        items.remove(atOffsets: offsets)
        send(orSay: "Tidal didn't remove that") {
            try await catalog.removeItems(removed, fromPlaylist: playlist.id)
        }
    }

    private func move(from source: IndexSet, to destination: Int) {
        guard !isLoading, isWhole, let from = source.first else { return }
        let moved = items[from]
        items.move(fromOffsets: source, toOffset: destination)
        guard let newIndex = items.firstIndex(of: moved) else { return }
        let before = newIndex + 1 < items.count ? items[newIndex + 1] : nil
        send(orSay: "Tidal didn't move that") {
            try await catalog.moveItem(moved, before: before, inPlaylist: playlist.id)
        }
    }

    /// Sends an edit after the ones before it. When one failed, the list
    /// loads again once the last has been sent.
    private func send(orSay failure: String, _ edit: @escaping () async throws -> Void) {
        let previous = lastEdit
        changedTracks = true
        waitingEdits += 1
        lastEdit = Task {
            await previous?.value
            do {
                try await edit()
            } catch {
                self.error = "\(failure): \(error.localizedDescription)"
                editFailed = true
            }
            waitingEdits -= 1
            if waitingEdits == 0, editFailed {
                editFailed = false
                await load()
            }
        }
    }

    private func saveDetails() async {
        isSaving = true
        do {
            let sent = (name: name.trimmingCharacters(in: .whitespaces), description: description, isPublic: isPublic)
            // Only what changed: the page may not know Tidal's description yet.
            try await catalog.renamePlaylist(
                id: playlist.id, name: sent.name,
                description: sent.description != savedDescription ? sent.description : nil,
                isPublic: sent.isPublic != savedIsPublic ? sent.isPublic : nil
            )
            (name, savedName, savedDescription, savedIsPublic) = (sent.name, sent.name, sent.description, sent.isPublic)
            error = nil
        } catch {
            self.error = "Tidal didn't save the details: \(error.localizedDescription)"
        }
        isSaving = false
    }
}
