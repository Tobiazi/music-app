import XCTest
@testable import Musa

/// The library's ids: each list on its own, the ids saved on the phone, and
/// one account's lists staying away from the next account.
@MainActor
final class LibraryStateTests: XCTestCase {
    /// Answers in Tidal's place, counts the reads and can hold one list back.
    @MainActor
    private final class Source: LibrarySource {
        var userID: Int?
        var liked: Set<String> = []
        var albums: Set<String> = []
        var reads: [LibraryState.Part] = []
        var fails = false
        /// How many reads fail from the start.
        var failingReads = 0
        /// Reads of these lists wait until they leave the set.
        var held: Set<LibraryState.Part> = []
        var sent: [String] = []
        var sendIsHeld = false

        init(user: Int) { userID = user }

        private func answer(_ part: LibraryState.Part) async throws {
            reads.append(part)
            let fails = fails || reads.count <= failingReads
            while held.contains(part) { try await Task.sleep(for: .milliseconds(5)) }
            if fails { throw URLError(.notConnectedToInternet) }
        }

        private func send(_ text: String) async throws {
            while sendIsHeld { try await Task.sleep(for: .milliseconds(5)) }
            if fails { throw URLError(.notConnectedToInternet) }
            sent.append(text)
        }

        func likedTrackIDs() async throws -> Set<String> {
            let before = liked
            try await answer(.liked)
            return before
        }
        func savedAlbumIDs() async throws -> Set<String> {
            try await answer(.albums)
            return albums
        }
        func savedPlaylistIDs() async throws -> Set<String> {
            try await answer(.playlists)
            return []
        }
        func allFollowedArtists() async throws -> [ArtistRef] {
            try await answer(.followed)
            return []
        }
        func ownPlaylists() async throws -> [Playlist] {
            try await answer(.ownPlaylists)
            return []
        }
        func account() async throws -> TidalAccount {
            try await answer(.account)
            return TidalAccount(username: "user \(userID ?? 0)")
        }
        func setLiked(_ liked: Bool, trackID: String) async throws { try await send("\(liked ? "like" : "unlike") \(trackID)") }
        func setFollowing(_ following: Bool, artistID: String) async throws { try await send("follow \(artistID)") }
        func setSaved(_ saved: Bool, albumID: String) async throws { try await send("album \(albumID)") }
        func setSaved(_ saved: Bool, playlistID: String) async throws { try await send("playlist \(playlistID)") }
        func createPlaylist(name: String, description: String?, isPublic: Bool) async throws -> Playlist {
            Playlist(id: name, name: name, description: description, cover: nil, numberOfItems: 0, duration: 0, playlistType: "USER")
        }
        func deletePlaylist(id: String) async throws {}
        func addTracks(_ trackIDs: [String], toPlaylist id: String) async throws {}
    }

    private func track(_ id: String) -> Track {
        Track(
            id: id, title: "Track \(id)", version: nil, artists: [], album: nil, duration: 180,
            isrc: nil, explicit: false, mediaTags: [], isStreamable: true, trackNumber: nil, volumeNumber: nil
        )
    }

    /// Waits up to five seconds for something that another task does.
    private func settle(_ message: String = "", _ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done(), message)
    }

    /// A made-up user per test, so the ids saved on the phone don't meet.
    private let user = Int.random(in: 1_000_000_000...2_000_000_000)

    override func tearDown() async throws {
        DiskCache.remove(key: LibraryState.savedIDsKey(user))
    }

    // MARK: - Loading

    func testASlowListDoesNotHoldBackTheOthers() async throws {
        let source = Source(user: user)
        source.liked = ["a"]
        source.albums = ["b"]
        source.held = [.followed]
        let library = LibraryState(catalog: source)
        let refresh = Task { await library.refresh() }
        try await settle { library.knowsLikedTracks && library.knowsSavedAlbums && library.knowsOwnPlaylists }
        XCTAssertFalse(library.knowsFollowedArtists)
        XCTAssertTrue(library.isLiked("a"))
        XCTAssertTrue(library.isSaved(albumID: "b"))
        XCTAssertNotNil(library.displayName)
        source.held = []
        await refresh.value
        XCTAssertTrue(library.knowsFollowedArtists)
    }

    /// The launch and the opening app both ask.
    func testTheLaunchAndTheOpeningAppShareOneRefresh() async throws {
        let source = Source(user: user)
        source.held = [.liked]
        let library = LibraryState(catalog: source)
        let launch = Task { await library.refresh() }
        try await settle { source.reads.count == LibraryState.Part.allCases.count }
        let opened = Task { await library.refreshIfStale() }
        try await Task.sleep(for: .milliseconds(50))
        source.held = []
        await launch.value
        await opened.value
        XCTAssertEqual(source.reads.count, LibraryState.Part.allCases.count)
        await library.refreshIfStale()
        XCTAssertEqual(source.reads.count, LibraryState.Part.allCases.count, "just loaded")
    }

    /// iOS can cut the requests of a launch short. The opening app asks again.
    func testAFailedRefreshRunsAgain() async throws {
        let source = Source(user: user)
        source.held = [.liked]
        // Every read of the launch, and none after it.
        source.failingReads = LibraryState.Part.allCases.count
        let library = LibraryState(catalog: source)
        let launch = Task { await library.refresh() }
        try await settle { source.reads.count == LibraryState.Part.allCases.count }
        let opened = Task { await library.refreshIfStale() }
        try await Task.sleep(for: .milliseconds(50))
        source.held = []
        await launch.value
        await opened.value
        XCTAssertTrue(library.knowsLikedTracks)
    }

    func testPullingOnePageWaitsForItsOwnList() async throws {
        let source = Source(user: user)
        source.held = [.liked]
        source.albums = ["b"]
        let library = LibraryState(catalog: source)
        await library.refresh(waitingFor: [.albums])
        XCTAssertTrue(library.knowsSavedAlbums)
        XCTAssertFalse(library.knowsLikedTracks)
        source.held = []
        try await settle { library.knowsLikedTracks }
    }

    // MARK: - Additions

    func testAdditionsCountOnlyWhatIsNew() async {
        let source = Source(user: user)
        source.liked = ["a", "b"]
        let library = LibraryState(catalog: source)
        await library.refresh()
        XCTAssertNil(library.additions[.like], "the first ids are no addition")
        source.liked = ["a"]
        await library.refresh()
        XCTAssertNil(library.additions[.like], "one less")
        // As many as before, with another one among them.
        source.liked = ["c"]
        await library.refresh()
        XCTAssertEqual(library.additions[.like], 1)
    }

    /// The open list loads again for it, so Tidal has to have it by then.
    func testALikeCountsOnceTidalHasIt() async throws {
        let source = Source(user: user)
        source.sendIsHeld = true
        let library = LibraryState(catalog: source)
        let like = Task { await library.toggleLike(track("a")) }
        try await settle { library.isLiked("a") }
        XCTAssertNil(library.additions[.like])
        source.sendIsHeld = false
        _ = await like.value
        XCTAssertEqual(source.sent, ["like a"])
        XCTAssertEqual(library.additions[.like], 1)
        await library.toggleLike(track("a"))
        XCTAssertEqual(library.additions[.like], 1, "an unlike adds nothing")
    }

    func testARefusedLikeCountsNothing() async {
        let source = Source(user: user)
        source.fails = true
        let library = LibraryState(catalog: source)
        await library.toggleLike(track("a"))
        XCTAssertFalse(library.isLiked("a"))
        XCTAssertNil(library.additions[.like])
    }

    // MARK: - The ids on the phone

    func testSavedIDsShowBeforeTidalAnswers() async throws {
        let saved = LibraryState.SavedIDs(liked: ["a", "b"], albums: ["c"], playlists: ["d"], followed: ["e"])
        DiskCache.save(saved, key: LibraryState.savedIDsKey(user))
        let source = Source(user: user)
        source.held = Set(LibraryState.Part.allCases)
        source.liked = ["b"]
        let library = LibraryState(catalog: source)
        // Unliked before the saved ids are read: they don't undo it.
        await library.toggleLike(track("a"))
        await library.toggleLike(track("a"))
        let refresh = Task { await library.refresh() }
        try await settle { library.isLiked("b") }
        XCTAssertFalse(library.isLiked("a"))
        XCTAssertTrue(library.isSaved(albumID: "c") && library.isSaved(playlistID: "d") && library.isFollowing("e"))
        XCTAssertFalse(library.knowsLikedTracks, "lists mustn't hide rows because of old ids")
        XCTAssertNil(library.additions[.album])
        source.held = []
        await refresh.value
        XCTAssertTrue(library.knowsLikedTracks)
        XCTAssertFalse(library.isSaved(albumID: "c"), "Tidal's own list counts")
        // The next launch starts with what Tidal sent.
        let key = LibraryState.savedIDsKey(user)
        try await settle { DiskCache.load(LibraryState.SavedIDs.self, key: key)?.albums == [] }
        XCTAssertEqual(DiskCache.load(LibraryState.SavedIDs.self, key: key)?.liked, ["b"])
    }

    // MARK: - Another account

    func testAnAnswerForTheAccountBeforeIsDropped() async throws {
        let source = Source(user: user)
        source.held = [.liked]
        source.liked = ["first"]
        source.albums = ["first"]
        let library = LibraryState(catalog: source)
        let refresh = Task { await library.refresh() }
        try await settle { library.knowsSavedAlbums }
        library.forget()
        source.userID = user + 1
        XCTAssertFalse(library.isSaved(albumID: "first"))
        XCTAssertNil(library.displayName)
        source.held = []
        await refresh.value
        XCTAssertTrue(library.likedIDs.isEmpty)
        XCTAssertFalse(library.knowsLikedTracks)
        source.liked = ["second"]
        await library.refreshIfStale()
        XCTAssertEqual(library.likedIDs, ["second"])
        DiskCache.remove(key: LibraryState.savedIDsKey(user + 1))
    }

    /// Two quick taps, a logout and another login while the first is sent.
    func testAWaitingLikeIsNotSentForTheNextAccount() async throws {
        let source = Source(user: user)
        source.sendIsHeld = true
        let library = LibraryState(catalog: source)
        let first = Task { await library.toggleLike(track("a")) }
        try await settle { library.isLiked("a") }
        let second = Task { await library.toggleLike(track("a")) }
        try await settle { !library.isLiked("a") }
        library.forget()
        source.userID = user + 1
        source.sendIsHeld = false
        _ = await (first.value, second.value)
        XCTAssertEqual(source.sent, ["like a"])
        XCTAssertTrue(library.likedIDs.isEmpty)
        XCTAssertNil(library.additions[.like])
    }

    /// Restores the noted account, since the test host uses the same defaults.
    private func withNotedAccount(_ id: Int?, _ body: () async throws -> Void) async rethrows {
        let defaults = UserDefaults.standard
        let before = defaults.object(forKey: AccountData.userKey), seen = defaults.object(forKey: "updates.seen")
        defer {
            defaults.set(before, forKey: AccountData.userKey)
            defaults.set(seen, forKey: "updates.seen")
        }
        defaults.removeObject(forKey: AccountData.userKey)
        if let id { defaults.set(id, forKey: AccountData.userKey) }
        try await body()
    }

    func testSavedPagesStayForTheSameAccountAndGoForAnother() async {
        let key = "test-\(user)"
        await withNotedAccount(nil) {
            // Saved by a version that didn't note the account.
            DiskCache.save(["a"], key: key)
            AccountData.remember(user)
            AccountData.loggedIn(user)
            XCTAssertEqual(DiskCache.load([String].self, key: key), ["a"], "logged in again after Tidal ended the login")
            let library = LibraryState(catalog: Source(user: user))
            await library.refresh()
            AccountData.loggedIn(user + 1)
            XCTAssertNil(DiskCache.load([String].self, key: key))
            XCTAssertFalse(library.knowsLikedTracks)
            // A second launch with the new account changes nothing.
            DiskCache.save(["b"], key: key)
            AccountData.remember(user + 1)
            AccountData.loggedIn(user + 1)
            XCTAssertEqual(DiskCache.load([String].self, key: key), ["b"])
            DiskCache.remove(key: key)
        }
    }

    /// Nobody was logged in when Musa was updated, so nobody knows whose
    /// pages they are.
    func testPagesOfAnUnknownAccountGo() async {
        let key = "test-\(user)"
        await withNotedAccount(nil) {
            DiskCache.save(["a"], key: key)
            AccountData.loggedIn(user)
            XCTAssertNil(DiskCache.load([String].self, key: key))
        }
    }

    func testPagesOfTheAccountBeforeClose() async {
        await withNotedAccount(user) {
            let navigation = AppNavigation()
            navigation.tab = .library
            navigation.open(.favoriteAlbums)
            AccountData.loggedIn(user)
            XCTAssertEqual(navigation.libraryPath, [.favoriteAlbums])
            AccountData.loggedIn(user + 1)
            XCTAssertTrue(navigation.libraryPath.isEmpty)
        }
    }

    func testBrowseOfTheAccountBeforeLeaves() async {
        let sections = [BrowseModule(id: "a", title: "Playlists we love", layout: "GRID", items: [], nextCursor: nil)]
        await withNotedAccount(user) {
            DiskCache.save(sections, key: "browse")
            let browse = BrowseStore(early: BrowseStore.startLoading())
            XCTAssertEqual(browse.modules, sections)
            AccountData.loggedIn(user)
            XCTAssertEqual(browse.modules, sections, "the same account logged in again")
            AccountData.loggedIn(user + 1)
            XCTAssertTrue(browse.modules.isEmpty)
            XCTAssertTrue(BrowseStore().modules.isEmpty)
        }
    }
}
